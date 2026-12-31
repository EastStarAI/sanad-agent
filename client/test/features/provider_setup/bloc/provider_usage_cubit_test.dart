import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/thinking_control.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client_impl.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../../mocks/mock_socket_service.dart';

const _localDeviceId = 'hardware-1';

class _NoopConnectSocket extends FakeSanadSocketService {
  _NoopConnectSocket({super.hardwareId});

  @override
  Future<void> connect() async {}
}

/// Fake [ProviderSetupClient] that records calls and returns scripted usage
/// results. Used to exercise the freshness / staleness / disposal logic of
/// [ProviderUsageCubit] without touching the socket.
class _FakeUsageClient implements ProviderSetupClient {
  _FakeUsageClient();

  /// Per-instance scripted results keyed by provider_instance_id.
  /// Defaults to `available` if no entry exists.
  Map<String, ProviderUsageResultDto> usageResults = {};

  /// Per-instance scripted support answers (default: no entry =? we return a
  /// generic "all supported" map from [usageSupport] below).
  Map<String, bool> supportMap = {};

  /// Recorded call log: (command, instanceId).
  final List<(String, String)> calls = [];

  /// Toggleable latency for the `usageGet` call. Tests use this to surface
  /// pending responses.
  Future<void> Function()? usageGetLatency;
  Future<void> Function(String instanceId)? usageGetLatencyFor;
  Future<void> Function()? usageSupportLatency;
  Future<void> Function(DeviceConfig? agent)? usageSupportLatencyFor;
  Future<void> Function()? usageResetLatency;
  Future<void> Function()? modelSnapshotLatency;
  final List<(String, String, String?)> resetCalls = [];

  /// Credit id carried by each reset call, in call order.
  final List<String?> requestedCreditIds = [];
  ProviderUsageResetResultDto? resetResult;

  /// `model.snapshot` call count and scripted instance list (97h catalog).
  int modelSnapshotCalls = 0;
  int _snapshotStartSequence = 0;
  @override
  int get modelSnapshotStartSequence => _snapshotStartSequence;
  String bindingKey = 'binding-1';
  Completer<void>? firstBindingGate;
  int bindingLookupCalls = 0;
  @override
  Future<String> modelSnapshotBindingKey({DeviceConfig? agent}) async {
    bindingLookupCalls += 1;
    final resolved = bindingKey;
    if (bindingLookupCalls == 1 && firstBindingGate != null) {
      await firstBindingGate!.future;
    }
    return resolved;
  }

  final modelUpdatesController = StreamController<ModelCacheUpdateEvent>.broadcast();
  final modelSnapshotsController = StreamController<ModelSnapshotPublication>.broadcast();
  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => modelUpdatesController.stream;
  @override
  Stream<ModelSnapshotPublication> get modelSnapshots => modelSnapshotsController.stream;
  Future<void> Function()? listInstancesLatency;
  int listInstancesCalls = 0;
  List<ProviderInstanceDto> scriptedListInstances = const [];
  bool captureSnapshotAtStart = false;
  bool failModelSnapshot = false;
  List<ModelCacheInstanceDto> scriptedInstances = const [
    ModelCacheInstanceDto(
      id: 'a',
      displayName: 'Provider A',
      status: 'ready',
      isDefault: true,
      cacheStatus: 'fetched',
      models: [],
    ),
  ];

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    calls.add(('get', providerInstanceId));
    await usageGetLatencyFor?.call(providerInstanceId);
    await usageGetLatency?.call();
    return usageResults[providerInstanceId] ??
        ProviderUsageResultDto(
          status: 'available',
          providerInstanceId: providerInstanceId,
          snapshot: ProviderUsageSnapshotDto(
            providerInstanceId: providerInstanceId,
            providerTemplateId: 'openai-codex',
            source: 'test',
            fetchedAt: DateTime.now().toUtc(),
            windows: [
              ProviderUsageWindowDto(
                type: 'weekly',
                label: 'Weekly',
                usedPercent: 42.0,
              ),
            ],
            availableResets: 0,
          ),
        );
  }

  @override
  Future<ProviderUsageResetResultDto> usageReset({
    required String providerInstanceId,
    required String idempotencyKey,
    String? confirmationToken,
    String? creditId,
    DeviceConfig? agent,
  }) async {
    resetCalls.add((providerInstanceId, idempotencyKey, confirmationToken));
    requestedCreditIds.add(creditId);
    await usageResetLatency?.call();
    return resetResult ??
        ProviderUsageResetResultDto(
          status: 'reset',
          providerInstanceId: providerInstanceId,
          message: 'Usage limits were reset successfully.',
        );
  }

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async {
    calls.add(('support', providerInstanceIds.join(',')));
    await usageSupportLatencyFor?.call(agent);
    await usageSupportLatency?.call();
    final map = <String, bool>{};
    for (final id in providerInstanceIds) {
      map[id] = supportMap[id] ?? true;
    }
    return ProviderUsageSupportDto(support: map);
  }

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    modelSnapshotCalls += 1;
    _snapshotStartSequence += 1;
    final startInstances = scriptedInstances;
    await modelSnapshotLatency?.call();
    if (failModelSnapshot) {
      throw StateError('snapshot unavailable');
    }
    return ModelCacheSnapshotDto(
      instances: captureSnapshotAtStart ? startInstances : scriptedInstances,
      recent: const [],
    );
  }

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) async {
    listInstancesCalls += 1;
    await listInstancesLatency?.call();
    return scriptedListInstances;
  }

  // ── Unused commands for the usage contract ─────────────────────────────
  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

const _localAgent = null;
DeviceConfig? get _local => _localAgent;

ModelCacheSnapshotDto _snapshotWithModel(
  String modelId, {
  String displayName = 'Provider A',
}) => ModelCacheSnapshotDto(
  instances: [
    ModelCacheInstanceDto(
      id: 'a',
      displayName: displayName,
      status: 'ready',
      isDefault: true,
      cacheStatus: 'fetched',
      models: [
        ModelCacheModelDto(
          id: modelId,
          thinkingControl: ThinkingControlDescriptorDto(
            status: ThinkingCapabilityStatus.supported,
            kind: ThinkingControlKind.effort,
            defaultOptionId: modelId,
            options: [ThinkingControlOptionDto(id: modelId, label: modelId)],
          ),
        ),
      ],
    ),
  ],
  recent: const [],
);

Future<void> _flushMicrotasks() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test(
    'onInstancesLoaded hides unsupported instances and fetches supported ones',
    () async {
      final client = _FakeUsageClient()..supportMap = {'a': true, 'b': false};
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      await cubit.onInstancesLoaded(
        agent: _local,
        instanceIds: const ['a', 'b'],
      );

      // 'a' is supported and got a snapshot; fresh phase with one window row.
      final a = cubit.state.entry(_localDeviceId, 'a');
      expect(a, isNotNull);
      expect(a!.phase, ProviderUsagePhase.fresh);
      expect(a.result!.status, 'available');
      expect(a.result!.snapshot!.windows, hasLength(1));

      // 'b' is unsupported → hidden, no fetch request was sent for it.
      final b = cubit.state.entry(_localDeviceId, 'b');
      expect(b, isNotNull);
      expect(b!.phase, ProviderUsagePhase.hidden);
      expect(b.result!.status, 'unsupported');

      final getCalls = client.calls.where((c) => c.$1 == 'get').toList();
      expect(
        getCalls.map((c) => c.$2).toList(),
        ['a'],
        reason: 'unsupported instance must not be fetched',
      );
    },
  );

  test(
    'freshness policy: returning within the window does not refetch',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
      final fetchCountAfterFirstLoad = client.calls.where((c) => c.$1 == 'get').length;

      // Re-issue with the same instance — within the minute it should NOT
      // re-fetch because the snapshot is still fresh.
      await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
      final fetchCountAfterSecondLoad = client.calls.where((c) => c.$1 == 'get').length;

      expect(
        fetchCountAfterSecondLoad,
        fetchCountAfterFirstLoad,
        reason:
            'stale-while-revalidate must not issue a second fetch within '
            'the freshness window',
      );
    },
  );

  test('refresh forces a fetch even within the freshness window', () async {
    final client = _FakeUsageClient();
    final cubit = ProviderUsageCubit(
      client: client,
      localDeviceId: _localDeviceId,
      freshness: const Duration(minutes: 1),
    );
    addTearDown(cubit.close);

    await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
    final countBefore = client.calls.where((c) => c.$1 == 'get').length;

    await cubit.refresh(instanceId: 'a', agent: _local);
    final countAfter = client.calls.where((c) => c.$1 == 'get').length;
    expect(countAfter, countBefore + 1);
  });

  test(
    'double-submit: refresh while one is already in flight is a no-op',
    () async {
      final client = _FakeUsageClient();
      final completer = Completer<void>();
      client.usageGetLatency = () => completer.future;

      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      // Start an initial call but hold it; subsequent refreshes on instance 'a'
      // must not produce a second `usageGet` on the wire.
      final first = cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
      // Allow the event loop to start the request and set the loading phase.
      await Future<void>.delayed(Duration.zero);

      await cubit.refresh(instanceId: 'a', agent: _local);
      final inflightCount = client.calls.where((c) => c.$1 == 'get' && c.$2 == 'a').length;
      expect(inflightCount, 1, reason: 'only one in-flight fetch per instance');

      completer.complete();
      await first;
    },
  );

  test(
    'failed fetch records needsAttention without throwing; section can Retry',
    () async {
      final client = _FakeUsageClient()
        ..usageResults = {
          'a': const ProviderUsageResultDto(
            status: 'unavailable',
            message: 'endpoint down',
            providerInstanceId: 'a',
          ),
        };
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
      final a = cubit.state.entry(_localDeviceId, 'a')!;
      expect(a.phase, ProviderUsagePhase.needsAttention);
      expect(a.result!.status, 'unavailable');

      // Retry should re-issue and (once solved) transition back to fresh.
      client.usageResults = {
        'a': ProviderUsageResultDto(
          status: 'available',
          providerInstanceId: 'a',
          snapshot: ProviderUsageSnapshotDto(
            providerInstanceId: 'a',
            providerTemplateId: 'openai-codex',
            source: 'test',
            fetchedAt: DateTime.now().toUtc(),
            windows: const [
              ProviderUsageWindowDto(type: 'monthly', label: 'Monthly'),
            ],
          ),
        ),
      };
      await cubit.refresh(instanceId: 'a', agent: _local);
      final updated = cubit.state.entry(_localDeviceId, 'a')!;
      expect(updated.phase, ProviderUsagePhase.fresh);
    },
  );

  test(
    'device switch clears prior entries so a snapshot cannot leak across '
    'devices',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      const localDevice = _localDeviceId;
      final remoteAgent = DeviceConfig(
        id: 'remote-1',
        name: 'Remote',
        isOnline: true,
      );

      await cubit.onInstancesLoaded(
        agent: _local,
        instanceIds: const ['a'],
      );

      // Local snapshot must not survive a device switch that clears local state
      // before issuing new requests.
      cubit.clearDevice(_local);
      expect(
        cubit.state.entries[localDevice] == null || cubit.state.entries[localDevice]!['a'] == null,
        true,
        reason: 'local snapshot must be discarded on clearDevice',
      );

      // Loading on a different device must not produce a local entry nor
      // inherit the local snapshot.
      await cubit.onInstancesLoaded(
        agent: remoteAgent,
        instanceIds: const ['a'],
      );
      expect(
        cubit.state.entry(localDevice, 'a'),
        isNull,
        reason: 'entries must be keyed by deviceId',
      );
      final remote = cubit.state.entry('remote-1', 'a');
      expect(remote, isNotNull);
      expect(remote!.phase, ProviderUsagePhase.fresh);
    },
  );

  test(
    'two consumers of the same in-flight usage load share one request; later '
    'complete loads re-enter without re-fetching while fresh',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      // Hold the wire response open so a second consumer can join the first.
      final gate = Completer<void>();
      client.usageGetLatency = () => gate.future;
      client.usageResults = {
        'a': ProviderUsageResultDto(
          status: 'available',
          providerInstanceId: 'a',
          snapshot: ProviderUsageSnapshotDto(
            providerInstanceId: 'a',
            providerTemplateId: 'openai-codex',
            source: 'shared',
            fetchedAt: DateTime.now().toUtc(),
            windows: const [],
          ),
        ),
      };

      // Two independent consumers request the same (device, instance) at the
      // same time. 97h requires exactly one in-flight Agent request.
      final consumerA = cubit.ensureInstanceUsage(agent: _local, instanceId: 'a');
      final consumerB = cubit.ensureInstanceUsage(agent: _local, instanceId: 'a');
      await Future<void>.delayed(Duration.zero);

      final getCalls = client.calls.where((c) => c.$1 == 'get').toList();
      expect(getCalls, hasLength(1), reason: 'one shared usage.get for two consumers');

      gate.complete();
      await Future.wait([consumerA, consumerB]);
      expect(
        cubit.state.entry(_localDeviceId, 'a')!.result!.snapshot!.source,
        'shared',
      );

      // A later re-entry (e.g. a rebuild/remount of the consuming widget)
      // with the same logical resource must not issue another fetch while the
      // snapshot is still fresh.
      client.usageGetLatency = null;
      await cubit.ensureInstanceUsage(agent: _local, instanceId: 'a');
      final getCallsAfter = client.calls.where((c) => c.$1 == 'get').toList();
      expect(getCallsAfter, hasLength(1), reason: 'no re-fetch while fresh');
    },
  );

  test(
    'loads for different devices or queries run independently, never share '
    'or leak across scopes',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      final remoteAgent = DeviceConfig(
        id: 'remote-1',
        name: 'Remote',
        isOnline: true,
      );

      // The same instance id on two devices is two distinct logical queries:
      // both must resolve and stay isolated in their own device entries.
      await cubit.ensureInstanceUsage(agent: _local, instanceId: 'a');
      await cubit.ensureInstanceUsage(agent: remoteAgent, instanceId: 'a');

      final getCalls = client.calls.where((c) => c.$1 == 'get').toList();
      expect(getCalls, hasLength(2), reason: 'per-device usage.get, no sharing');
      expect(cubit.state.entry(_localDeviceId, 'a'), isNotNull);
      expect(cubit.state.entry('remote-1', 'a'), isNotNull);

      // A different query for the same device resolves separately too.
      await cubit.ensureInstanceUsage(agent: _local, instanceId: 'b');
      final getCallsAfterB = client.calls.where((c) => c.$1 == 'get').toList();
      expect(getCallsAfterB, hasLength(3));
      expect(cubit.state.entry(_localDeviceId, 'b'), isNotNull);

      // Device-switch invalidation drops the previous device's catalog so the
      // new scope never reuses or inherits the old display names.
      await cubit.ensureProviderDisplayNames(agent: _local);
      expect(cubit.state.displayNamesFor(_localDeviceId), isNotEmpty);
      cubit.clearDevice(_local);
      expect(cubit.state.displayNamesFor(_localDeviceId), isEmpty);
    },
  );

  test(
    'one accepted snapshot future and publication update names and thinking together with one request',
    () async {
      final client = _FakeUsageClient()..scriptedInstances = _snapshotWithModel('model-1').instances;
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      expect(client.modelSnapshotCalls, 1);
      expect(cubit.state.displayNamesFor(_localDeviceId), {'a': 'Provider A'});
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id,
        'model-1',
      );

      client.modelSnapshotsController.add(
        ModelSnapshotPublication(
          deviceId: null,
          snapshot: _snapshotWithModel('model-2', displayName: 'Provider A Updated'),
        ),
      );
      await _flushMicrotasks();

      expect(client.modelSnapshotCalls, 1, reason: 'the publication is not a new request');
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {'a': 'Provider A Updated'},
        reason: 'the accepted publication projects display names from the same owner entry',
      );
      final published = cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single;
      expect(published?.displayName, 'Provider A Updated');
      expect(
        published?.models.single.thinkingControl?.defaultOptionId,
        'model-2',
        reason: 'the same accepted publication updates thinking options and names together',
      );
    },
  );

  test(
    'thinking-only ensure never requests the list fallback while catalog ensure does once',
    () async {
      final client = _FakeUsageClient()
        ..scriptedInstances = const []
        ..scriptedListInstances = const [
          ProviderInstanceDto(
            id: 'a',
            templateId: 't',
            displayName: 'Fallback Name',
            protocol: 'http',
            authMethod: 'api_key',
            status: 'ready',
            isDefault: true,
            configRevision: 1,
            credentialRevision: 1,
          ),
        ];
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      expect(client.modelSnapshotCalls, 1);
      expect(client.listInstancesCalls, 0, reason: 'thinking-only ensure has no list fallback');
      expect(cubit.state.displayNamesFor(_localDeviceId), isEmpty);

      await cubit.ensureProviderDisplayNames(agent: _local);
      expect(client.modelSnapshotCalls, 1, reason: 'the accepted empty snapshot is reused');
      expect(client.listInstancesCalls, 1);
      expect(cubit.state.displayNamesFor(_localDeviceId), {'a': 'Fallback Name'});
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances,
        isEmpty,
        reason: 'the owner snapshot stays the accepted empty snapshot',
      );

      await cubit.ensureProviderDisplayNames(agent: _local);
      await cubit.ensureProviderDisplayNames(agent: _local);
      expect(client.listInstancesCalls, 1, reason: 'resolved names are reused without a request');
    },
  );

  test(
    'catalog model.snapshot load is shared and not re-issued per rebuild/remount',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      // Two consumers ask for the catalog concurrently: one request.
      final a = cubit.ensureProviderDisplayNames(agent: _local);
      final b = cubit.ensureProviderDisplayNames(agent: _local);
      await Future.wait([a, b]);
      expect(client.modelSnapshotCalls, 1, reason: 'one shared model.snapshot');

      // Twenty simulated rebuild/remount re-entries: zero additional calls.
      for (var i = 0; i < 20; i++) {
        await cubit.ensureProviderDisplayNames(agent: _local);
      }
      expect(
        client.modelSnapshotCalls,
        1,
        reason: 'no catalog re-fetch on rebuild/remount of same device',
      );
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        containsPair('a', 'Provider A'),
      );

      // A different device resolves its own catalog separately.
      final remoteAgent = DeviceConfig(id: 'remote-1', name: 'Remote', isOnline: true);
      await cubit.ensureProviderDisplayNames(agent: remoteAgent);
      expect(client.modelSnapshotCalls, 2, reason: 'per-device catalog request');
    },
  );

  test(
    'display names and thinking share one canonical entry across cloud alias and merged local row',
    () async {
      final client = _FakeUsageClient()..failModelSnapshot = true;
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      final cloudAlias = DeviceConfig(
        id: 'cloud-owner-1',
        name: 'This device',
        hardwareId: _localDeviceId,
        isOnline: true,
      );
      final mergedLocal = DeviceConfig(
        id: _localDeviceId,
        name: 'This device',
        hardwareId: _localDeviceId,
        metadata: {'cloud_device_id': 'cloud-owner-1'},
        isOnline: true,
      );
      client.scriptedInstances = _snapshotWithModel('model-1').instances;

      await cubit.ensureProviderDisplayNames(agent: cloudAlias);
      expect(client.modelSnapshotCalls, 1);
      expect(cubit.state.displayNamesFor('cloud-owner-1'), isEmpty);
      expect(cubit.state.hasModelSnapshotError('cloud-owner-1'), isTrue);

      client.failModelSnapshot = false;
      await cubit.ensureModelSnapshot(
        agent: mergedLocal,
        providerId: 'a',
        modelId: 'model-1',
      );
      expect(
        client.modelSnapshotCalls,
        1,
        reason: 'the merged local alias shares the failed canonical entry until forced/invalidated',
      );

      await cubit.ensureModelSnapshot(
        agent: mergedLocal,
        providerId: 'a',
        modelId: 'model-1',
        force: true,
      );
      expect(client.modelSnapshotCalls, 2);
      final canonicalKey = mergedLocal.canonicalDeviceKey;
      expect(canonicalKey, 'cloud-owner-1');
      expect(cubit.state.displayNamesFor(canonicalKey), containsPair('a', 'Provider A'));
      expect(
        cubit.state.modelSnapshotFor(canonicalKey)?.instances.single.models.single.id,
        'model-1',
      );
      expect(
        cubit.state.modelSnapshots.containsKey(_localDeviceId),
        isFalse,
        reason: 'the merged local row shares the canonical cloud key instead of a separate row entry',
      );
    },
  );

  test(
    'a cloud catalog load and a local takeover request separate wire snapshots',
    () async {
      AppPlatform.overrideIsDesktop = true;
      addTearDown(() => AppPlatform.overrideIsDesktop = null);
      final local = _NoopConnectSocket(hardwareId: _localDeviceId)..setConnected(false);
      final cloud = FakeSanadSocketService(hardwareId: _localDeviceId)..setConnected(true);
      final coordinator = DeviceConnectionCoordinator(
        cloudSocketService: cloud,
        localSocketService: local,
        currentDeviceId: _localDeviceId,
      );
      addTearDown(() {
        coordinator.dispose();
        local.dispose();
        cloud.dispose();
      });
      final impl = ProviderSetupClientImpl(
        connectionCoordinator: coordinator,
        commandClient: DeviceCommandClient(connectionCoordinator: coordinator),
      );
      final cubit = ProviderUsageCubit(
        client: impl,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      List<Map<String, dynamic>> snapshotsOn(FakeSanadSocketService socket) =>
          socket.capturedCommands.where((entry) => entry['command'] == 'model.snapshot').toList();
      void answer(FakeSanadSocketService socket, Map<String, dynamic> command, String displayName) {
        final requestId = (command['payload'] as Map)['request_id'] as String;
        socket.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'model.snapshot_result',
          'request_id': requestId,
          'payload': {
            'request_id': requestId,
            'instances': [
              {
                'id': 'a',
                'display_name': displayName,
                'status': 'ready',
                'is_default': true,
                'cache_status': 'fetched',
                'models': <Object>[],
              },
            ],
            'recent': <Object>[],
          },
        });
      }

      final cloudRow = DeviceConfig(
        id: 'cloud-owner-1',
        name: 'Cloud',
        hardwareId: _localDeviceId,
        isOnline: true,
      );
      final mergedLocal = DeviceConfig(
        id: _localDeviceId,
        name: 'Local',
        hardwareId: _localDeviceId,
        metadata: {'cloud_device_id': 'cloud-owner-1'},
        isOnline: true,
      );

      final cloudLoad = cubit.ensureProviderDisplayNames(agent: cloudRow);
      await pumpEventQueue();
      expect(snapshotsOn(cloud), hasLength(1));
      expect(snapshotsOn(cloud).single['device_id'], 'cloud-owner-1');

      local.setConnected(true);
      final localLoad = cubit.ensureProviderDisplayNames(agent: mergedLocal);
      await pumpEventQueue();
      expect(
        snapshotsOn(local),
        hasLength(1),
        reason: 'the row-id cubit must reach the wire owner and start a local snapshot',
      );
      expect(snapshotsOn(local).single['device_id'], _localDeviceId);

      answer(cloud, snapshotsOn(cloud).single, 'Cloud Name');
      await cloudLoad;
      answer(local, snapshotsOn(local).single, 'Local Name');
      await localLoad;
      await pumpEventQueue();

      expect(
        cubit.state.displayNamesFor('cloud-owner-1'),
        containsPair('a', 'Local Name'),
        reason: 'the retired cloud completion shares the canonical owner entry updated by local takeover',
      );
      expect(cubit.state.displayNamesFor(mergedLocal.canonicalDeviceKey), containsPair('a', 'Local Name'));
      expect(cubit.state.displayNamesFor(_localDeviceId), isEmpty);
    },
  );

  test(
    'distinct account devices that report the same hardware id keep separate catalogs',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      final accountA = DeviceConfig(
        id: 'account-device-a',
        name: 'Account A',
        hardwareId: 'shared-hardware',
        isOnline: true,
      );
      final accountB = DeviceConfig(
        id: 'account-device-b',
        name: 'Account B',
        hardwareId: 'shared-hardware',
        isOnline: true,
      );

      client.scriptedInstances = _snapshotWithModel('model-a').instances;
      await cubit.ensureProviderDisplayNames(agent: accountA);
      client.scriptedInstances = _snapshotWithModel('model-b', displayName: 'Provider B').instances;
      await cubit.ensureProviderDisplayNames(agent: accountB);

      expect(
        client.modelSnapshotCalls,
        2,
        reason: 'sharing a hardware id without a proven inventory alias is not one device',
      );
      expect(
        cubit.state.displayNamesFor('account-device-a'),
        containsPair('a', 'Provider A'),
        reason: 'the second account device must not overwrite the first entry',
      );
      expect(
        cubit.state.displayNamesFor('account-device-b'),
        containsPair('a', 'Provider B'),
      );
    },
  );

  test(
    'regression: creating custom provider updates display names after invalidation without restart',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      // Initial load: contains 'a' -> 'Provider A'
      await cubit.ensureProviderDisplayNames(agent: _local);
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {'a': 'Provider A'},
      );
      expect(client.modelSnapshotCalls, 1);

      // User adds custom provider 'b' ('OpenAi Compatible')
      client.scriptedInstances = [
        const ModelCacheInstanceDto(
          id: 'a',
          displayName: 'Provider A',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [],
        ),
        const ModelCacheInstanceDto(
          id: 'b',
          displayName: 'OpenAi Compatible',
          status: 'ready',
          isDefault: false,
          cacheStatus: 'fetched',
          models: [],
        ),
      ];

      // Mutation invalidates the catalog
      cubit.invalidateProviderDisplayNames(agent: _local);

      // Composer consumer re-ensures display names
      await cubit.ensureProviderDisplayNames(agent: _local);

      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {
          'a': 'Provider A',
          'b': 'OpenAi Compatible',
        },
      );
      expect(client.modelSnapshotCalls, 2);
    },
  );

  test(
    'provider mutation updates names through the owner without extra requests and retires thinking authority',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      expect(cubit.state.displayNamesFor(_localDeviceId), {'a': 'Provider A'});
      expect(client.modelSnapshotCalls, 1);
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNotNull);
      expect(cubit.state.displayNamesFor(_localDeviceId), {'a': 'Provider A'});
      expect(cubit.state.modelSnapshots[_localDeviceId]?.displayNames, {'a': 'Provider A'});

      // Setup mutates and renames/adds providers authoritatively.
      cubit.updateProviderDisplayNames(
        agent: _local,
        displayNames: {
          'a': 'Provider A Renamed',
          'b': 'Anthropic Compatible',
        },
      );
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {
          'a': 'Provider A Renamed',
          'b': 'Anthropic Compatible',
        },
      );
      expect(
        client.modelSnapshotCalls + client.listInstancesCalls,
        1,
        reason: 'authoritative names come from the setup snapshot without a request',
      );
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNull);
      expect(cubit.state.displayNamesFor(_localDeviceId), isNotEmpty);
      expect(cubit.state.modelSnapshots[_localDeviceId]?.snapshotRevision, 0);

      await cubit.ensureProviderDisplayNames(agent: _local);
      expect(client.modelSnapshotCalls, 1, reason: 'catalog ensure reuses the authoritative setup projection');
      expect(client.listInstancesCalls, 0);
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {
          'a': 'Provider A Renamed',
          'b': 'Anthropic Compatible',
        },
      );
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNull);

      await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      expect(client.modelSnapshotCalls, 2, reason: 'thinking ensure re-fetches once after snapshot authority retired');
      expect(client.listInstancesCalls, 0);
      expect(cubit.state.displayNamesFor(_localDeviceId), {'a': 'Provider A'});
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNotNull);
    },
  );

  test(
    'following ensure after mutation would issue one snapshot if requested, but names stay request-free until invalidated',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      await cubit.ensureProviderDisplayNames(agent: _local);
      expect(client.modelSnapshotCalls, 1);

      cubit.updateProviderDisplayNames(
        agent: _local,
        displayNames: const {'a': 'Provider A Renamed'},
      );
      expect(cubit.state.displayNamesFor(_localDeviceId), {'a': 'Provider A Renamed'});
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNull);

      cubit.invalidateProviderDisplayNames(agent: _local);
      await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      expect(client.modelSnapshotCalls, 2);
      expect(cubit.state.displayNamesFor(_localDeviceId), {'a': 'Provider A'});
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNotNull);
    },
  );

  test(
    'regression: onInstanceRemoved invalidates names and snapshot through owner, next accepted snapshot reflects remaining instances',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      expect(cubit.state.displayNamesFor(_localDeviceId), {'a': 'Provider A'});

      cubit.onInstanceRemoved(agent: _local, instanceId: 'a');
      expect(cubit.state.displayNamesFor(_localDeviceId), isEmpty);
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNull);

      client.scriptedInstances = const [
        ModelCacheInstanceDto(
          id: 'remaining',
          displayName: 'Remaining Provider',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [],
        ),
      ];
      await cubit.ensureProviderDisplayNames(agent: _local);
      expect(client.modelSnapshotCalls, 2);
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {'remaining': 'Remaining Provider'},
      );
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.id,
        'remaining',
      );
    },
  );

  test(
    'regression: pending pre-mutation catalog fetch cannot reinstall stale names',
    () async {
      final pending = Completer<void>();
      final client = _FakeUsageClient()..modelSnapshotLatency = () => pending.future;
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      // Start pre-mutation load (scripted instances has 'a': 'Provider A')
      final preMutationLoad = cubit.ensureProviderDisplayNames(agent: _local);
      await Future<void>.delayed(Duration.zero);

      // While pre-mutation load is in flight, user updates provider to 'a': 'Authoritative New'
      cubit.updateProviderDisplayNames(
        agent: _local,
        displayNames: {'a': 'Authoritative New'},
      );
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {'a': 'Authoritative New'},
      );

      // Now pre-mutation load finishes with older data ('Provider A')
      pending.complete();
      await preMutationLoad;

      // Authoritative new name must NOT have been overwritten by stale pre-mutation result
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {'a': 'Authoritative New'},
      );
    },
  );

  test(
    'regression: invalidating one device preserves other devices display names and query isolation',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      final remoteAgent = DeviceConfig(id: 'remote-1', name: 'Remote', isOnline: true);

      await cubit.ensureProviderDisplayNames(agent: _local);
      await cubit.ensureProviderDisplayNames(agent: remoteAgent);
      expect(client.modelSnapshotCalls, 2);

      // Invalidate only local device
      cubit.invalidateProviderDisplayNames(agent: _local);

      // Remote agent catalog remains valid and is not re-fetched
      await cubit.ensureProviderDisplayNames(agent: remoteAgent);
      expect(client.modelSnapshotCalls, 2);

      // Local agent catalog re-fetches
      await cubit.ensureProviderDisplayNames(agent: _local);
      expect(client.modelSnapshotCalls, 3);
    },
  );

  test(
    'regression: in-flight catalog request started before clearDevice cannot repopulate stale names (ABA race)',
    () async {
      final pending = Completer<void>();
      final client = _FakeUsageClient()..modelSnapshotLatency = () => pending.future;
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      // Start in-flight catalog load at initial revision (scripted instances has 'a': 'Provider A')
      final oldLoad = cubit.ensureProviderDisplayNames(agent: _local);
      await Future<void>.delayed(Duration.zero);

      // Device switch / clear occurs while request is in flight
      cubit.clearDevice(_local);
      expect(cubit.state.displayNamesFor(_localDeviceId), isEmpty);

      // Optionally, device rejoins or setup publishes new names
      cubit.updateProviderDisplayNames(
        agent: _local,
        displayNames: {'b': 'New Provider'},
      );
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {'b': 'New Provider'},
      );

      // Late pre-clear snapshot resolves with stale data ('a': 'Provider A')
      pending.complete();
      await oldLoad;

      // Monotonic generation must reject old snapshot; new names must be preserved
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {'b': 'New Provider'},
      );
    },
  );

  test(
    'regression: in-flight catalog request started before clearDevice does not reappear on cleared device',
    () async {
      final pending = Completer<void>();
      final client = _FakeUsageClient()..modelSnapshotLatency = () => pending.future;
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      // Start in-flight catalog load at initial revision
      final oldLoad = cubit.ensureProviderDisplayNames(agent: _local);
      await Future<void>.delayed(Duration.zero);

      // Clear device drops state and must tombstone/advance generation
      cubit.clearDevice(_local);
      expect(cubit.state.displayNamesFor(_localDeviceId), isEmpty);

      // Late pre-clear snapshot resolves
      pending.complete();
      await oldLoad;

      // Stale catalog must not reappear on cleared device
      expect(cubit.state.displayNamesFor(_localDeviceId), isEmpty);
    },
  );

  test(
    'regression: authoritative empty snapshot neutralizes pending catalog fetch and prevents stale reinstatement',
    () async {
      final pending = Completer<void>();
      final client = _FakeUsageClient()..modelSnapshotLatency = () => pending.future;
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      // Start in-flight catalog load (which will return {'a': 'Provider A'})
      final load = cubit.ensureProviderDisplayNames(agent: _local);
      await Future<void>.delayed(Duration.zero);

      // Authoritative removal of all instances occurs; setup flow publishes empty display names
      cubit.updateProviderDisplayNames(
        agent: _local,
        displayNames: const {},
      );
      expect(cubit.state.displayNamesFor(_localDeviceId), isEmpty);

      // Resolve the pending fetch
      pending.complete();
      await load;

      // Stale catalog must NOT be reinstated
      expect(cubit.state.displayNamesFor(_localDeviceId), isEmpty);
    },
  );

  test(
    'regression: quiescent identical names update with no pending fetch is a strict no-op',
    () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      cubit.updateProviderDisplayNames(
        agent: _local,
        displayNames: {'a': 'Provider A'},
      );
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {'a': 'Provider A'},
      );

      final emitted = <ProviderUsageState>[];
      final subscription = cubit.stream.listen(emitted.add);
      addTearDown(subscription.cancel);

      // Identical update with no fetch in flight must emit zero events
      cubit.updateProviderDisplayNames(
        agent: _local,
        displayNames: {'a': 'Provider A'},
      );
      await Future<void>.delayed(Duration.zero);

      expect(emitted, isEmpty);
    },
  );

  test(
    'regression: catalog invalidation and name updates do not cancel unrelated in-flight usage/support fetches',
    () async {
      final pending = Completer<void>();
      final client = _FakeUsageClient()..usageSupportLatency = () => pending.future;
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      // Start in-flight support/usage fetch for instance 'a'
      final load = cubit.onInstancesLoaded(
        agent: _local,
        instanceIds: const ['a'],
      );
      await Future<void>.delayed(Duration.zero);

      // During the in-flight support fetch, catalog is authoritatively updated and invalidated
      cubit.updateProviderDisplayNames(
        agent: _local,
        displayNames: {'a': 'Provider A Updated'},
      );
      cubit.invalidateProviderDisplayNames(agent: _local);

      // Complete the pending support fetch
      pending.complete();
      await load;

      // Unrelated support answer must NOT be dropped by catalog revision bump
      expect(
        cubit.state.support.supports(_localDeviceId, 'a'),
        isTrue,
        reason: 'support answer must remain valid despite catalog revision changes',
      );
      expect(
        cubit.state.entry(_localDeviceId, 'a'),
        isNotNull,
        reason: 'usage entry must not be dropped by catalog revision changes',
      );
    },
  );

  test(
    'after one minute keeps the stale snapshot visible while revalidating',
    () async {
      var now = DateTime.utc(2026, 7, 19, 12);
      final client = _FakeUsageClient()
        ..usageResults = {
          'a': ProviderUsageResultDto(
            status: 'available',
            providerInstanceId: 'a',
            snapshot: ProviderUsageSnapshotDto(
              providerInstanceId: 'a',
              providerTemplateId: 'openai-codex',
              source: 'initial',
              fetchedAt: now,
              windows: const [
                ProviderUsageWindowDto(
                  type: 'weekly',
                  label: 'Weekly',
                  usedPercent: 40,
                ),
              ],
            ),
          ),
        };
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
        now: () => now,
      );
      addTearDown(cubit.close);

      await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
      expect(
        cubit.state.entry(_localDeviceId, 'a')!.fetchedAt,
        now,
        reason: 'freshness must use the daemon snapshot fetched_at',
      );

      now = now.add(const Duration(minutes: 1, seconds: 1));
      final pending = Completer<void>();
      client.usageGetLatency = () => pending.future;
      client.usageResults['a'] = ProviderUsageResultDto(
        status: 'available',
        providerInstanceId: 'a',
        snapshot: ProviderUsageSnapshotDto(
          providerInstanceId: 'a',
          providerTemplateId: 'openai-codex',
          source: 'refreshed',
          fetchedAt: now,
          windows: const [
            ProviderUsageWindowDto(
              type: 'weekly',
              label: 'Weekly',
              usedPercent: 10,
            ),
          ],
        ),
      );

      final refresh = cubit.onInstancesLoaded(
        agent: _local,
        instanceIds: const ['a'],
      );
      await Future<void>.delayed(Duration.zero);
      final whilePending = cubit.state.entry(_localDeviceId, 'a')!;
      expect(whilePending.phase, ProviderUsagePhase.staleRefreshing);
      expect(whilePending.result!.snapshot!.source, 'initial');
      expect(whilePending.backgroundRefreshing, isTrue);

      pending.complete();
      await refresh;
      final refreshed = cubit.state.entry(_localDeviceId, 'a')!;
      expect(refreshed.phase, ProviderUsagePhase.fresh);
      expect(refreshed.result!.snapshot!.source, 'refreshed');
    },
  );

  test('failed stale refresh preserves the prior snapshot with Retry state', () async {
    var now = DateTime.utc(2026, 7, 19, 12);
    final initial = ProviderUsageResultDto(
      status: 'available',
      providerInstanceId: 'a',
      snapshot: ProviderUsageSnapshotDto(
        providerInstanceId: 'a',
        providerTemplateId: 'openai-codex',
        source: 'initial',
        fetchedAt: now,
        windows: const [
          ProviderUsageWindowDto(type: 'weekly', label: 'Weekly'),
        ],
      ),
    );
    final client = _FakeUsageClient()..usageResults = {'a': initial};
    final cubit = ProviderUsageCubit(
      client: client,
      localDeviceId: _localDeviceId,
      freshness: const Duration(minutes: 1),
      now: () => now,
    );
    addTearDown(cubit.close);

    await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
    now = now.add(const Duration(minutes: 2));
    client.usageResults['a'] = const ProviderUsageResultDto(
      status: 'unavailable',
      providerInstanceId: 'a',
      message: 'Temporarily unavailable.',
    );

    await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
    final entry = cubit.state.entry(_localDeviceId, 'a')!;
    expect(entry.phase, ProviderUsagePhase.needsAttention);
    expect(entry.result!.snapshot!.source, 'initial');
    expect(entry.attentionResult!.status, 'unavailable');
  });

  test('late response cannot restore a removed instance', () async {
    final pending = Completer<void>();
    final client = _FakeUsageClient()..usageGetLatency = () => pending.future;
    final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
    addTearDown(cubit.close);

    final load = cubit.onInstancesLoaded(
      agent: _local,
      instanceIds: const ['a'],
    );
    await Future<void>.delayed(Duration.zero);
    cubit.onInstanceRemoved(agent: _local, instanceId: 'a');
    pending.complete();
    await load;

    expect(cubit.state.entry(_localDeviceId, 'a'), isNull);
  });

  test('late support response is ignored after the device scope is cleared', () async {
    final pending = Completer<void>();
    final client = _FakeUsageClient()..usageSupportLatency = () => pending.future;
    final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
    addTearDown(cubit.close);

    final load = cubit.onInstancesLoaded(
      agent: _local,
      instanceIds: const ['a'],
    );
    await Future<void>.delayed(Duration.zero);
    cubit.clearDevice(_local);
    pending.complete();
    await load;

    expect(cubit.state.entry(_localDeviceId, 'a'), isNull);
  });

  ProviderUsageResultDto availableUsed(String id, double usedPercent) => ProviderUsageResultDto(
    status: 'available',
    providerInstanceId: id,
    snapshot: ProviderUsageSnapshotDto(
      providerInstanceId: id,
      providerTemplateId: 'openai-codex',
      source: 'test',
      fetchedAt: DateTime.now().toUtc(),
      windows: [
        ProviderUsageWindowDto(
          type: 'weekly',
          label: 'Weekly',
          usedPercent: usedPercent,
        ),
      ],
      availableResets: 0,
    ),
  );

  double remainingOf(ProviderUsageCubit cubit, String deviceId, String id) =>
      cubit.state.entry(deviceId, id)!.result!.snapshot!.windows.first.remainingPercent ??
      100 - cubit.state.entry(deviceId, id)!.result!.snapshot!.windows.first.usedPercent!;

  test(
    'late support for device A does not erase device B numbers already loaded',
    () async {
      final deviceA = DeviceConfig(id: 'dev-a', name: 'A');
      final deviceB = DeviceConfig(id: 'dev-b', name: 'B');
      final gateA = Completer<void>();
      final client = _FakeUsageClient()
        ..supportMap = {'a': true, 'b': true}
        ..usageResults = {
          'a': availableUsed('a', 89),
          'b': availableUsed('b', 12),
        }
        ..usageSupportLatencyFor = (agent) async {
          if (agent?.id == 'dev-a') await gateA.future;
        };
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
      );
      addTearDown(cubit.close);

      final loadA = cubit.onInstancesLoaded(
        agent: deviceA,
        instanceIds: const ['a'],
      );
      await Future<void>.delayed(Duration.zero);
      await cubit.onInstancesLoaded(agent: deviceB, instanceIds: const ['b']);
      expect(remainingOf(cubit, 'dev-b', 'b'), 88);

      gateA.complete();
      await loadA;

      expect(
        remainingOf(cubit, 'dev-b', 'b'),
        88,
        reason: 'A late support answer must not rebase B away',
      );
      expect(remainingOf(cubit, 'dev-a', 'a'), 11);
    },
  );

  test(
    'late support for device A does not strand a pending device B get',
    () async {
      final deviceA = DeviceConfig(id: 'dev-a', name: 'A');
      final deviceB = DeviceConfig(id: 'dev-b', name: 'B');
      final gateA = Completer<void>();
      final gateB = Completer<void>();
      final client = _FakeUsageClient()
        ..supportMap = {'a': true, 'b': true}
        ..usageResults = {
          'a': availableUsed('a', 89),
          'b': availableUsed('b', 12),
        }
        ..usageSupportLatencyFor = (agent) async {
          if (agent?.id == 'dev-a') await gateA.future;
        }
        ..usageGetLatencyFor = (id) async {
          if (id == 'b') await gateB.future;
        };
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
      );
      addTearDown(cubit.close);

      final loadA = cubit.onInstancesLoaded(
        agent: deviceA,
        instanceIds: const ['a'],
      );
      await Future<void>.delayed(Duration.zero);
      final loadB = cubit.onInstancesLoaded(
        agent: deviceB,
        instanceIds: const ['b'],
      );
      await Future<void>.delayed(Duration.zero);

      gateA.complete();
      await loadA;
      gateB.complete();
      await loadB;

      expect(
        remainingOf(cubit, 'dev-b', 'b'),
        88,
        reason: 'B pending get must still land after A support completes',
      );
      expect(remainingOf(cubit, 'dev-a', 'a'), 11);
    },
  );

  test(
    'invalidating one instance after relink retires its cached snapshot, '
    'attention and in-flight pre-relink answer',
    () async {
      final client = _FakeUsageClient()
        ..supportMap = {'a': true}
        ..usageResults = {'a': availableUsed('a', 79)};
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
      );
      addTearDown(cubit.close);

      await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
      expect(remainingOf(cubit, _localDeviceId, 'a'), 21);

      // The provider session expires: a forced refresh answers auth_required
      // and the cached snapshot is retained with separate attention.
      final pending = Completer<void>();
      client.usageResults['a'] = const ProviderUsageResultDto(
        status: 'auth_required',
        providerInstanceId: 'a',
      );
      client.usageGetLatencyFor = (id) async {
        if (id == 'a') await pending.future;
      };
      final refreshing = cubit.refresh(instanceId: 'a', agent: _local);
      await Future<void>.delayed(Duration.zero);

      // Relink is confirmed while that answer is still on its way.
      cubit.invalidateInstance(agent: _local, instanceId: 'a');
      expect(cubit.state.entry(_localDeviceId, 'a'), isNull);

      pending.complete();
      await refreshing;
      expect(
        cubit.state.entry(_localDeviceId, 'a'),
        isNull,
        reason: 'pre-relink answer must not repopulate the invalidated row',
      );

      client.usageResults['a'] = availableUsed('a', 34);
      await cubit.ensureInstanceUsage(agent: _local, instanceId: 'a');
      final entry = cubit.state.entry(_localDeviceId, 'a')!;
      expect(entry.phase, ProviderUsagePhase.fresh);
      expect(entry.attentionResult, isNull);
      expect(remainingOf(cubit, _localDeviceId, 'a'), 66);
    },
  );

  test('a failed row is not silently retried by a later non-forced load', () async {
    final client = _FakeUsageClient()
      ..supportMap = {'a': true}
      ..usageResults = {
        'a': const ProviderUsageResultDto(
          status: 'failed',
          providerInstanceId: 'a',
          message: 'Usage information could not be loaded. Please try again.',
        ),
      };
    final cubit = ProviderUsageCubit(
      client: client,
      localDeviceId: _localDeviceId,
    );
    addTearDown(cubit.close);

    await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
    int gets() => client.calls.where((c) => c.$1 == 'get').length;
    expect(gets(), 1);
    expect(
      cubit.state.entry(_localDeviceId, 'a')!.phase,
      ProviderUsagePhase.needsAttention,
    );

    await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
    expect(gets(), 1, reason: 're-entry must not silently retry the failed row');

    await cubit.refresh(instanceId: 'a', agent: _local);
    expect(gets(), 2, reason: 'explicit refresh retries only this row');
  });

  test('removed instance is dropped from state', () async {
    final client = _FakeUsageClient();
    final cubit = ProviderUsageCubit(
      client: client,
      localDeviceId: _localDeviceId,
      freshness: const Duration(minutes: 1),
    );
    addTearDown(cubit.close);

    await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
    expect(
      cubit.state.entry(_localDeviceId, 'a'),
      isNotNull,
    );

    cubit.onInstanceRemoved(agent: _local, instanceId: 'a');
    expect(
      cubit.state.entry(_localDeviceId, 'a'),
      isNull,
      reason: 'removal must drop the corresponding entry',
    );
  });

  test('reset replaces usage only with the authoritative refreshed snapshot', () async {
    final refreshedAt = DateTime.utc(2026, 7, 19, 14);
    final client = _FakeUsageClient();
    final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
    addTearDown(cubit.close);
    await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);
    client.resetResult = ProviderUsageResetResultDto(
      status: 'reset',
      providerInstanceId: 'a',
      message: 'Usage limits were reset successfully.',
      availableResets: 0,
      snapshot: ProviderUsageSnapshotDto(
        providerInstanceId: 'a',
        providerTemplateId: 'openai-codex',
        source: 'reset-refresh',
        fetchedAt: refreshedAt,
        windows: const [
          ProviderUsageWindowDto(
            type: 'weekly',
            label: 'Weekly',
            usedPercent: 0,
            remainingPercent: 100,
          ),
        ],
        availableResets: 0,
      ),
    );

    final result = await cubit.reset(instanceId: 'a', agent: _local);

    expect(result.status, 'reset');
    final entry = cubit.state.entry(_localDeviceId, 'a')!;
    expect(entry.result!.snapshot!.source, 'reset-refresh');
    expect(entry.result!.snapshot!.availableResets, 0);
    expect(entry.fetchedAt, refreshedAt);
    expect(entry.resetInProgress, isFalse);
  });

  test('reset double-submit sends one command and preserves confirmation token', () async {
    final pending = Completer<void>();
    final client = _FakeUsageClient();
    client.usageResetLatency = () => pending.future;
    client.resetResult = const ProviderUsageResetResultDto(
      status: 'confirmation_required',
      providerInstanceId: 'a',
      message: 'Resetting now may waste this credit.',
      confirmationToken: 'confirm-a',
    );
    final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
    addTearDown(cubit.close);
    await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);

    final first = cubit.reset(instanceId: 'a', agent: _local);
    await Future<void>.delayed(Duration.zero);
    final duplicate = await cubit.reset(instanceId: 'a', agent: _local);
    expect(duplicate.status, 'failed');
    expect(client.resetCalls, hasLength(1));
    pending.complete();
    final confirmation = await first;
    expect(confirmation.confirmationToken, 'confirm-a');

    client.usageResetLatency = null;
    client.resetResult = const ProviderUsageResetResultDto(
      status: 'reset',
      providerInstanceId: 'a',
      message: 'Done.',
    );
    await cubit.reset(
      instanceId: 'a',
      agent: _local,
      confirmationToken: confirmation.confirmationToken,
    );
    expect(client.resetCalls.last.$1, 'a');
    expect(client.resetCalls.last.$2, client.resetCalls.first.$2);
    expect(client.resetCalls.last.$3, 'confirm-a');
  });

  test('reset forwards the pressed credit id and keeps it across confirmation', () async {
    final client = _FakeUsageClient();
    client.resetResult = const ProviderUsageResetResultDto(
      status: 'confirmation_required',
      providerInstanceId: 'a',
      message: 'Resetting now may waste this credit.',
      confirmationToken: 'confirm-a',
    );
    final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
    addTearDown(cubit.close);
    await cubit.onInstancesLoaded(agent: _local, instanceIds: const ['a']);

    final confirmation = await cubit.reset(
      instanceId: 'a',
      agent: _local,
      creditId: 'credit-second',
    );
    expect(confirmation.confirmationToken, 'confirm-a');

    client.resetResult = const ProviderUsageResetResultDto(
      status: 'reset',
      providerInstanceId: 'a',
      message: 'Done.',
    );
    await cubit.reset(
      instanceId: 'a',
      agent: _local,
      confirmationToken: confirmation.confirmationToken,
      creditId: 'credit-second',
    );

    expect(client.requestedCreditIds, ['credit-second', 'credit-second']);
  });

  group('owner model snapshot admission (#544)', () {
    test('fresh same-target mounts and remounts reuse one snapshot', () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
      );
      addTearDown(cubit.close);

      final first = await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      final second = await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );

      expect(first, isNotNull);
      expect(identical(second, first), isTrue);
      expect(client.modelSnapshotCalls, 1);
      expect(cubit.state.modelSnapshots[_localDeviceId]?.isAuthoritative, isTrue);
      expect(cubit.state.modelSnapshots[_localDeviceId]?.snapshotRevision, 1);
    });

    test('concurrent same-target mounts share one in-flight request', () async {
      final pending = Completer<void>();
      final client = _FakeUsageClient()..modelSnapshotLatency = () => pending.future;
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      final a = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      final b = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      await _flushMicrotasks();
      expect(client.modelSnapshotCalls, 1);
      expect(cubit.state.isModelSnapshotLoading(_localDeviceId), isTrue);

      pending.complete();
      final results = await Future.wait([a, b]);
      expect(results, everyElement(isNotNull));
      expect(identical(results[0], results[1]), isTrue);
      expect(client.modelSnapshotCalls, 1);
      expect(cubit.state.isModelSnapshotLoading(_localDeviceId), isFalse);
    });

    test('a changed route target supersedes the older in-flight result', () async {
      final gates = <Completer<void>>[];
      final client = _FakeUsageClient()
        ..modelSnapshotLatency = () async {
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
        };
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      final oldRoute = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-old',
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.modelSnapshotCalls, 1);

      client.scriptedInstances = const [
        ModelCacheInstanceDto(
          id: 'a',
          displayName: 'Provider A',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'model-new')],
        ),
      ];
      final newRoute = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-new',
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.modelSnapshotCalls, 2);

      gates[1].complete();
      final accepted = await newRoute;
      expect(accepted, isNotNull);
      expect(cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id, 'model-new');

      gates[0].complete();
      expect(await oldRoute, isNull, reason: 'the superseded target result is discarded');
      expect(cubit.state.modelSnapshots[_localDeviceId]?.snapshotRevision, 1);
    });

    test('expired freshness fetches again while failure retries require force', () async {
      var now = DateTime(2026, 1, 1, 12);
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(
        client: client,
        localDeviceId: _localDeviceId,
        freshness: const Duration(minutes: 1),
        now: () => now,
      );
      addTearDown(cubit.close);

      await cubit.ensureModelSnapshot(agent: _local, providerId: 'a', modelId: 'm');
      now = now.add(const Duration(minutes: 2));
      await cubit.ensureModelSnapshot(agent: _local, providerId: 'a', modelId: 'm');
      expect(client.modelSnapshotCalls, 2, reason: 'stale snapshot refetches');

      client.failModelSnapshot = true;
      now = now.add(const Duration(minutes: 2));
      expect(await cubit.ensureModelSnapshot(agent: _local, providerId: 'a', modelId: 'm'), isNull);
      expect(client.modelSnapshotCalls, 3);
      expect(cubit.state.hasModelSnapshotError(_localDeviceId), isTrue);

      final suppressed = await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'm',
      );
      expect(suppressed, isNull);
      expect(client.modelSnapshotCalls, 3, reason: 'lifecycle does not retry a recorded failure');

      client.failModelSnapshot = false;
      final forced = await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'm',
        force: true,
      );
      expect(forced, isNotNull);
      expect(client.modelSnapshotCalls, 4);
      expect(cubit.state.hasModelSnapshotError(_localDeviceId), isFalse);
    });

    test('invalidation and clearDevice allow a fresh same-target fetch', () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      await cubit.ensureModelSnapshot(agent: _local, providerId: 'a', modelId: 'm');
      cubit.invalidateProviderDisplayNames(agent: _local);
      await cubit.ensureModelSnapshot(agent: _local, providerId: 'a', modelId: 'm');
      expect(client.modelSnapshotCalls, 2);
      expect(cubit.state.displayNamesFor(_localDeviceId), {'a': 'Provider A'});

      cubit.clearDevice(_local);
      expect(cubit.state.displayNamesFor(_localDeviceId), isEmpty);
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNull);
      await cubit.ensureModelSnapshot(agent: _local, providerId: 'a', modelId: 'm');
      expect(client.modelSnapshotCalls, 3);
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNotNull);
    });
  });

  group('snapshot ordering and owner lifecycle (#544 review)', () {
    test('late publication from an invalidated request cannot repopulate state', () async {
      final pending = Completer<void>();
      final client = _FakeUsageClient()..modelSnapshotLatency = () => pending.future;
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      final ensure = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'old-model',
      );
      await _flushMicrotasks();
      expect(client.modelSnapshotCalls, 1);

      cubit.clearDevice(_local);
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNull);

      client.modelSnapshotsController.add(
        ModelSnapshotPublication(
          deviceId: null,
          snapshot: _snapshotWithModel('old-model'),
        ),
      );
      pending.complete();
      await ensure;
      await _flushMicrotasks();

      expect(
        cubit.state.modelSnapshotFor(_localDeviceId),
        isNull,
        reason: 'late publication/future from retired generation must be rejected',
      );
      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        isEmpty,
        reason: 'late publication/future must not repopulate names on a cleared device',
      );
    });

    test('older delivery cannot roll back a newer accepted publication', () async {
      final pending = Completer<void>();
      final client = _FakeUsageClient()
        ..scriptedInstances = _snapshotWithModel('old-model').instances
        ..modelSnapshotLatency = () => pending.future;
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      final ensure = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'old-model',
      );
      await _flushMicrotasks();
      final newer = _snapshotWithModel('new-model');
      client.modelSnapshotsController.add(
        ModelSnapshotPublication(deviceId: null, snapshot: newer),
      );
      await _flushMicrotasks();
      expect(identical(cubit.state.modelSnapshotFor(_localDeviceId), newer), isTrue);

      pending.complete();
      await ensure;
      await _flushMicrotasks();
      expect(
        identical(cubit.state.modelSnapshotFor(_localDeviceId), newer),
        isTrue,
        reason: 'older future success cannot overwrite accepted authority',
      );

      final failurePending = Completer<void>();
      final failureClient = _FakeUsageClient()
        ..failModelSnapshot = true
        ..modelSnapshotLatency = () => failurePending.future;
      final failureCubit = ProviderUsageCubit(
        client: failureClient,
        localDeviceId: _localDeviceId,
      );
      addTearDown(failureCubit.close);
      final olderFailure = failureCubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'old-model',
      );
      await _flushMicrotasks();
      failureClient.modelSnapshotsController.add(
        ModelSnapshotPublication(deviceId: null, snapshot: newer),
      );
      await _flushMicrotasks();
      failurePending.complete();
      await olderFailure;
      await _flushMicrotasks();
      expect(identical(failureCubit.state.modelSnapshotFor(_localDeviceId), newer), isTrue);
      expect(failureCubit.state.hasModelSnapshotError(_localDeviceId), isFalse);
    });

    test('slow empty-snapshot list fallback cannot publish stale names after update', () async {
      final first = Completer<void>();
      final listGate = Completer<void>();
      final client = _FakeUsageClient()
        ..scriptedInstances = const []
        ..scriptedListInstances = const [
          ProviderInstanceDto(
            id: 'a',
            templateId: 't',
            displayName: 'Stale Name',
            protocol: 'http',
            authMethod: 'api_key',
            status: 'ready',
            isDefault: true,
            configRevision: 1,
            credentialRevision: 1,
          ),
        ];
      client.modelSnapshotLatency = () => first.future;
      client.listInstancesLatency = () => listGate.future;
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      final namesLoad = cubit.ensureProviderDisplayNames(agent: _local);
      await _flushMicrotasks();
      first.complete();
      await _flushMicrotasks();
      client.modelUpdatesController.add(
        const ModelCacheUpdateEvent(
          providerInstanceId: 'a',
          status: 'updated',
          deviceId: null,
        ),
      );
      await _flushMicrotasks();
      listGate.complete();
      await namesLoad;
      await _flushMicrotasks();

      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        isEmpty,
        reason: 'stale fallback names must not be derived after capability update',
      );
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNull);
    });

    test('a new binding never joins the retired binding flight', () async {
      final gates = <Completer<void>>[];
      final client = _FakeUsageClient()
        ..captureSnapshotAtStart = true
        ..scriptedInstances = _snapshotWithModel('old-model').instances
        ..modelSnapshotLatency = () async {
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
        };
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      final oldBinding = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'old-model',
      );
      await _flushMicrotasks();
      expect(client.modelSnapshotCalls, 1);

      client.bindingKey = 'binding-2';
      client.scriptedInstances = _snapshotWithModel('new-model').instances;
      final newBinding = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'old-model',
      );
      await _flushMicrotasks();
      expect(
        client.modelSnapshotCalls,
        2,
        reason: 'new resolved binding must issue its own request',
      );

      for (final gate in gates) {
        if (!gate.isCompleted) gate.complete();
      }
      final results = await Future.wait([oldBinding, newBinding]);
      expect(results[1], isNotNull);
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id,
        'new-model',
      );
    });

    test('same binding same target concurrent mounts still share one request', () async {
      final gate = Completer<void>();
      final client = _FakeUsageClient()
        ..scriptedInstances = _snapshotWithModel('model-1').instances
        ..modelSnapshotLatency = () => gate.future;
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      final a = cubit.ensureModelSnapshot(agent: _local, providerId: 'a', modelId: 'model-1');
      final b = cubit.ensureModelSnapshot(agent: _local, providerId: 'a', modelId: 'model-1');
      await _flushMicrotasks();
      expect(client.modelSnapshotCalls, 1);
      gate.complete();
      final results = await Future.wait([a, b]);
      expect(results, everyElement(isNotNull));
      expect(client.modelSnapshotCalls, 1);
    });

    test('owner observes updated events with no selector mounted', () async {
      final client = _FakeUsageClient()..scriptedInstances = _snapshotWithModel('old-model').instances;
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);
      await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'old-model',
      );
      expect(client.modelSnapshotCalls, 1);

      client.scriptedInstances = _snapshotWithModel('new-model').instances;
      client.modelUpdatesController.add(
        const ModelCacheUpdateEvent(
          providerInstanceId: 'a',
          status: 'updated',
          deviceId: null,
        ),
      );
      await _flushMicrotasks();

      expect(client.modelSnapshotCalls, 2);
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id,
        'new-model',
      );
    });

    test('forced refresh does not join an outstanding stale flight', () async {
      final gates = <Completer<void>>[];
      final client = _FakeUsageClient()
        ..captureSnapshotAtStart = true
        ..scriptedInstances = _snapshotWithModel('old-model').instances
        ..modelSnapshotLatency = () async {
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
        };
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      final first = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'old-model',
      );
      await _flushMicrotasks();
      client.scriptedInstances = _snapshotWithModel('new-model').instances;
      final forced = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'old-model',
        force: true,
      );
      await _flushMicrotasks();
      gates[0].complete();
      await _flushMicrotasks();

      expect(
        client.modelSnapshotCalls,
        2,
        reason: 'forced refresh must queue a follow-up read after the stale flight',
      );
      if (gates.length > 1) gates[1].complete();
      await Future.wait([first, forced]);
      await _flushMicrotasks();
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id,
        'new-model',
      );
    });

    test('capability update during an in-flight read cannot be satisfied by it', () async {
      final gates = <Completer<void>>[];
      final client = _FakeUsageClient()
        ..captureSnapshotAtStart = true
        ..scriptedInstances = _snapshotWithModel('old-model').instances
        ..modelSnapshotLatency = () async {
          final gate = Completer<void>();
          gates.add(gate);
          await gate.future;
        };
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      final pending = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'old-model',
      );
      await _flushMicrotasks();
      expect(client.modelSnapshotCalls, 1);

      client.scriptedInstances = _snapshotWithModel('new-model').instances;
      client.modelUpdatesController.add(
        const ModelCacheUpdateEvent(
          providerInstanceId: 'a',
          status: 'updated',
          deviceId: null,
        ),
      );
      await _flushMicrotasks();
      gates[0].complete();
      await pending;
      await _flushMicrotasks();

      expect(client.modelSnapshotCalls, 2);
      if (gates.length > 1) gates[1].complete();
      await _flushMicrotasks();
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id,
        'new-model',
      );
    });

    test('closed owner returns early instead of emitting or requesting', () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      await cubit.close();

      final result = await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'm',
      );
      expect(result, isNull);
      expect(client.modelSnapshotCalls, 0);
    });
  });

  group('review round 2 blockers (#544)', () {
    test('cold empty snapshot with valid list fallback publishes names', () async {
      final client = _FakeUsageClient()
        ..scriptedInstances = const []
        ..scriptedListInstances = const [
          ProviderInstanceDto(
            id: 'a',
            templateId: 't',
            displayName: 'Fallback Name',
            protocol: 'http',
            authMethod: 'api_key',
            status: 'ready',
            isDefault: true,
            configRevision: 1,
            credentialRevision: 1,
          ),
        ];
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      await cubit.ensureProviderDisplayNames(agent: _local);

      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {'a': 'Fallback Name'},
        reason: 'initial binding resolution must not discard a valid fallback',
      );
    });

    test('newer accepted publication while list fallback is pending discards stale names', () async {
      final client = _FakeUsageClient();
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'seed',
      );
      cubit.invalidateProviderDisplayNames(agent: _local);
      final listGate = Completer<void>();
      client
        ..scriptedInstances = const []
        ..scriptedListInstances = const [
          ProviderInstanceDto(
            id: 'a',
            templateId: 't',
            displayName: 'Fallback Name',
            protocol: 'http',
            authMethod: 'api_key',
            status: 'ready',
            isDefault: true,
            configRevision: 1,
            credentialRevision: 1,
          ),
        ]
        ..listInstancesLatency = (() => listGate.future);

      final load = cubit.ensureProviderDisplayNames(agent: _local);
      await _flushMicrotasks();
      expect(client.listInstancesLatency, isNotNull);
      client.modelSnapshotsController.add(
        ModelSnapshotPublication(
          deviceId: null,
          snapshot: _snapshotWithModel('new-model', displayName: 'New Name'),
          transportKey: client.bindingKey,
          startSequence: client.modelSnapshotStartSequence + 1,
        ),
      );
      await _flushMicrotasks();
      listGate.complete();
      await load;
      await _flushMicrotasks();

      expect(
        cubit.state.displayNamesFor(_localDeviceId),
        {'a': 'New Name'},
        reason: 'newer accepted authority must discard the pending list fallback names',
      );
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNotNull);
    });

    test('delayed binding lookup does not join a new-binding same-target caller', () async {
      final bindingGate = Completer<void>();
      final client = _FakeUsageClient()
        ..bindingKey = 'binding-old'
        ..firstBindingGate = bindingGate
        ..captureSnapshotAtStart = true
        ..scriptedInstances = _snapshotWithModel('old-model').instances;
      addTearDown(() {
        if (!bindingGate.isCompleted) bindingGate.complete();
      });
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      final delayed = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      await _flushMicrotasks();
      expect(client.modelSnapshotCalls, 0);

      client
        ..bindingKey = 'binding-new'
        ..scriptedInstances = _snapshotWithModel('new-model').instances;
      final freshFuture = cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-1',
      );
      await _flushMicrotasks();
      expect(client.modelSnapshotCalls, 1, reason: 'new binding resolves independently');
      bindingGate.complete();
      final fresh = await freshFuture;
      expect(await delayed, isNull);
      expect(
        fresh?.instances.single.models.single.id,
        'new-model',
        reason: 'new-binding caller must not wait on the old unresolved admission',
      );
      expect(client.modelSnapshotCalls, 1);
    });

    test('real transport joined pre-cutoff target response is rejected and followed up', () async {
      AppPlatform.overrideIsDesktop = true;
      addTearDown(() => AppPlatform.overrideIsDesktop = null);
      final local = _NoopConnectSocket(hardwareId: _localDeviceId)..setConnected(false);
      final cloud = FakeSanadSocketService(hardwareId: _localDeviceId)..setConnected(true);
      final coordinator = DeviceConnectionCoordinator(
        cloudSocketService: cloud,
        localSocketService: local,
        currentDeviceId: _localDeviceId,
      );
      addTearDown(() {
        coordinator.dispose();
        local.dispose();
        cloud.dispose();
      });
      final impl = ProviderSetupClientImpl(
        connectionCoordinator: coordinator,
        commandClient: DeviceCommandClient(connectionCoordinator: coordinator),
      );
      final cubit = ProviderUsageCubit(client: impl, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);
      final agent = DeviceConfig(
        id: _localDeviceId,
        name: 'Local',
        hardwareId: _localDeviceId,
        isOnline: true,
      );

      List<Map<String, dynamic>> snapshotsOn(FakeSanadSocketService socket) =>
          socket.capturedCommands.where((entry) => entry['command'] == 'model.snapshot').toList();
      void answer(FakeSanadSocketService socket, Map<String, dynamic> command, String modelId) {
        final requestId = (command['payload'] as Map)['request_id'] as String;
        socket.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'model.snapshot_result',
          'request_id': requestId,
          'payload': {
            'request_id': requestId,
            'instances': [
              {
                'id': 'a',
                'display_name': 'Provider A',
                'status': 'ready',
                'is_default': true,
                'cache_status': 'fetched',
                'models': [
                  {'id': modelId},
                ],
              },
            ],
            'recent': <Object>[],
          },
        });
      }

      final first = cubit.ensureModelSnapshot(
        agent: agent,
        providerId: 'a',
        modelId: 'old-model',
      );
      await pumpEventQueue();
      expect(snapshotsOn(cloud), hasLength(1));

      final second = cubit.ensureModelSnapshot(
        agent: agent,
        providerId: 'a',
        modelId: 'new-model',
      );
      await pumpEventQueue();
      expect(
        snapshotsOn(cloud),
        hasLength(1),
        reason: '#593 joins B to A same-binding wire flight',
      );

      answer(cloud, snapshotsOn(cloud).single, 'stale-model');
      await pumpEventQueue();
      expect(
        snapshotsOn(cloud),
        hasLength(2),
        reason: 'joined pre-cutoff target result must retire and queue a post-cutoff follow-up',
      );
      answer(cloud, snapshotsOn(cloud)[1], 'fresh-model');
      await Future.wait([first, second]);
      await pumpEventQueue();
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id,
        'fresh-model',
      );
    });

    test('real transport joined pre-update external flight is rejected and followed up', () async {
      AppPlatform.overrideIsDesktop = true;
      addTearDown(() => AppPlatform.overrideIsDesktop = null);
      final local = _NoopConnectSocket(hardwareId: _localDeviceId)..setConnected(false);
      final cloud = FakeSanadSocketService(hardwareId: _localDeviceId)..setConnected(true);
      final coordinator = DeviceConnectionCoordinator(
        cloudSocketService: cloud,
        localSocketService: local,
        currentDeviceId: _localDeviceId,
      );
      addTearDown(() {
        coordinator.dispose();
        local.dispose();
        cloud.dispose();
      });
      final impl = ProviderSetupClientImpl(
        connectionCoordinator: coordinator,
        commandClient: DeviceCommandClient(connectionCoordinator: coordinator),
      );
      final cubit = ProviderUsageCubit(client: impl, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);
      final agent = DeviceConfig(
        id: _localDeviceId,
        name: 'Local',
        hardwareId: _localDeviceId,
        isOnline: true,
      );
      List<Map<String, dynamic>> snapshotsOn(FakeSanadSocketService socket) =>
          socket.capturedCommands.where((entry) => entry['command'] == 'model.snapshot').toList();
      void answer(FakeSanadSocketService socket, Map<String, dynamic> command, String modelId) {
        final requestId = (command['payload'] as Map)['request_id'] as String;
        socket.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'model.snapshot_result',
          'request_id': requestId,
          'payload': {
            'request_id': requestId,
            'instances': [
              {
                'id': 'a',
                'display_name': 'Provider A',
                'status': 'ready',
                'is_default': true,
                'cache_status': 'fetched',
                'models': [
                  {'id': modelId},
                ],
              },
            ],
            'recent': <Object>[],
          },
        });
      }

      final initial = cubit.ensureModelSnapshot(
        agent: agent,
        providerId: 'a',
        modelId: 'model-old',
      );
      await pumpEventQueue();
      expect(snapshotsOn(cloud), hasLength(1));
      answer(cloud, snapshotsOn(cloud).single, 'initial-model');
      await initial;
      await pumpEventQueue();
      expect(cubit.state.modelSnapshotFor(_localDeviceId), isNotNull);

      final external = impl.modelSnapshot(agent: agent);
      await pumpEventQueue();
      expect(snapshotsOn(cloud), hasLength(2));
      cloud.debugEmitEvent({
        'event': 'model.cache_updated',
        'device_id': _localDeviceId,
        'payload': {
          'provider_instance_id': 'a',
          'status': 'updated',
        },
      });
      await pumpEventQueue();
      expect(
        snapshotsOn(cloud),
        hasLength(2),
        reason: 'owner force join of external same-binding flight issues no extra command yet',
      );
      answer(cloud, snapshotsOn(cloud)[1], 'external-stale-model');
      await external;
      await pumpEventQueue();
      expect(
        snapshotsOn(cloud),
        hasLength(3),
        reason: 'external pre-update joined result must retire and queue one follow-up',
      );
      answer(cloud, snapshotsOn(cloud)[2], 'external-fresh-model');
      await pumpEventQueue();
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id,
        'external-fresh-model',
      );
    });

    test('real local transport attributes update without an agent row', () async {
      AppPlatform.overrideIsDesktop = true;
      addTearDown(() => AppPlatform.overrideIsDesktop = null);
      final local = _NoopConnectSocket(hardwareId: _localDeviceId)..setConnected(true);
      final cloud = FakeSanadSocketService(hardwareId: _localDeviceId)..setConnected(false);
      final coordinator = DeviceConnectionCoordinator(
        cloudSocketService: cloud,
        localSocketService: local,
        currentDeviceId: _localDeviceId,
      );
      addTearDown(() {
        coordinator.dispose();
        local.dispose();
        cloud.dispose();
      });
      final impl = ProviderSetupClientImpl(
        connectionCoordinator: coordinator,
        commandClient: DeviceCommandClient(connectionCoordinator: coordinator),
      );
      final cubit = ProviderUsageCubit(client: impl, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);
      List<Map<String, dynamic>> snapshotsOn(FakeSanadSocketService socket) =>
          socket.capturedCommands.where((entry) => entry['command'] == 'model.snapshot').toList();
      void answer(FakeSanadSocketService socket, Map<String, dynamic> command, String modelId) {
        final requestId = (command['payload'] as Map)['request_id'] as String;
        socket.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'model.snapshot_result',
          'request_id': requestId,
          'payload': {
            'request_id': requestId,
            'instances': [
              {
                'id': 'a',
                'display_name': 'Provider A',
                'status': 'ready',
                'is_default': true,
                'cache_status': 'fetched',
                'models': [
                  {'id': modelId},
                ],
              },
            ],
            'recent': <Object>[],
          },
        });
      }

      final initial = cubit.ensureModelSnapshot(
        agent: null,
        providerId: 'a',
        modelId: 'model-old',
      );
      await pumpEventQueue();
      expect(snapshotsOn(local), hasLength(1));
      answer(local, snapshotsOn(local).single, 'initial-model');
      await initial;
      await pumpEventQueue();
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id,
        'initial-model',
      );

      local.debugEmitEvent({
        'event': 'model.cache_updated',
        'hardware_id': _localDeviceId,
        'payload': {
          'provider_instance_id': 'a',
          'status': 'updated',
        },
      });
      await pumpEventQueue();
      expect(
        snapshotsOn(local),
        hasLength(2),
        reason: 'real local update identity must trigger the capability refresh',
      );
      answer(local, snapshotsOn(local)[1], 'fresh-model');
      await pumpEventQueue();
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id,
        'fresh-model',
      );
    });
  });

  group('review round 3 catalog-first target registration (#544)', () {
    test('catalog-first fresh hit registers target so next model change revalidates', () async {
      final client = _FakeUsageClient()..scriptedInstances = _snapshotWithModel('model-a').instances;
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      await cubit.ensureProviderDisplayNames(agent: _local);
      expect(client.modelSnapshotCalls, 1);

      client.scriptedInstances = _snapshotWithModel('model-b').instances;
      final first = await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-a',
      );
      expect(first, isNotNull);
      expect(client.modelSnapshotCalls, 1, reason: 'fresh catalog snapshot is reused without a request');

      final second = await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-b',
      );
      expect(client.modelSnapshotCalls, 2, reason: 'changing model after a cached admission revalidates');
      expect(second?.instances.single.models.single.id, 'model-b');
    });

    test('matching updated after a cached admission refreshes the admitted route', () async {
      final client = _FakeUsageClient()..scriptedInstances = _snapshotWithModel('model-a').instances;
      final cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
      addTearDown(cubit.close);

      await cubit.ensureProviderDisplayNames(agent: _local);
      final admitted = await cubit.ensureModelSnapshot(
        agent: _local,
        providerId: 'a',
        modelId: 'model-a',
      );
      expect(admitted, isNotNull);
      expect(client.modelSnapshotCalls, 1);

      client.scriptedInstances = _snapshotWithModel('refreshed-model').instances;
      client.modelUpdatesController.add(
        const ModelCacheUpdateEvent(
          providerInstanceId: 'a',
          status: 'updated',
          deviceId: null,
        ),
      );
      await _flushMicrotasks();

      expect(client.modelSnapshotCalls, 2, reason: 'updated must refresh the route registered by the cached hit');
      expect(
        cubit.state.modelSnapshotFor(_localDeviceId)?.instances.single.models.single.id,
        'refreshed-model',
      );
    });
  });
}
