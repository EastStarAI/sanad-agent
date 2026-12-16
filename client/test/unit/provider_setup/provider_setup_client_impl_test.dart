import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client_impl.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../mocks/mock_socket_service.dart';

class _NoopConnectSocket extends FakeSanadSocketService {
  _NoopConnectSocket({super.hardwareId});

  @override
  Future<void> connect() async {}
}

void main() {
  late FakeSanadSocketService local;
  late FakeSanadSocketService cloud;
  late DeviceConnectionCoordinator coordinator;
  late ProviderSetupClientImpl client;

  setUp(() {
    local = FakeSanadSocketService()..setConnected(true);
    cloud = FakeSanadSocketService()..setConnected(true);
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloud,
      localSocketService: local,
      currentDeviceId: 'this-hardware',
    );
    client = ProviderSetupClientImpl(
      connectionCoordinator: coordinator,
      commandClient: DeviceCommandClient(connectionCoordinator: coordinator),
    );
  });

  tearDown(() {
    coordinator.dispose();
    local.dispose();
    cloud.dispose();
  });

  group('ProviderSetupClientImpl.modelSnapshot coalescing (Task 124 D4)', () {
    List<Map<String, dynamic>> snapshotCommands() =>
        local.capturedCommands.where((entry) => entry['command'] == 'model.snapshot').toList();

    void answer(Map<String, dynamic> command, String instanceId) {
      final requestId = (command['payload'] as Map)['request_id'] as String;
      local.debugEmitEvent({
        'device_id': 'this-hardware',
        'event': 'model.snapshot_result',
        'request_id': requestId,
        'payload': {
          'request_id': requestId,
          'instances': [
            {'id': instanceId, 'display_name': instanceId, 'models': <Object>[]},
          ],
          'recent': <Object>[],
        },
      });
    }

    test('concurrent snapshots for one device share a single request', () async {
      final first = client.modelSnapshot();
      final second = client.modelSnapshot();
      await pumpEventQueue();

      expect(snapshotCommands(), hasLength(1));
      answer(snapshotCommands().single, 'inst-1');
      final results = await Future.wait([first, second]);
      expect(results.map((snapshot) => snapshot.instances.single.id), ['inst-1', 'inst-1']);

      // A later call after completion issues a fresh request.
      final third = client.modelSnapshot();
      await pumpEventQueue();
      expect(snapshotCommands(), hasLength(2));
      answer(snapshotCommands().last, 'inst-2');
      expect((await third).instances.single.id, 'inst-2');
    });

    test('an agent-less load publishes under the resolved current device id', () async {
      final publications = <ModelSnapshotPublication>[];
      final sub = client.modelSnapshots.listen(publications.add);
      final load = client.modelSnapshot();
      await pumpEventQueue();
      answer(snapshotCommands().single, 'inst-1');
      await load;
      await pumpEventQueue();

      expect(publications.single.deviceId, 'this-hardware');
      expect(publications.single.isCurrentDevice, isTrue);
      await sub.cancel();
    });

    test('alias-equivalent local and cloud device rows share one wire snapshot', () async {
      final mergedLocal = DeviceConfig(
        id: 'this-hardware',
        name: 'Local',
        hardwareId: 'this-hardware',
        metadata: {'cloud_device_id': 'cloud-owner-1'},
        isOnline: true,
      );
      final cloudRow = DeviceConfig(
        id: 'cloud-owner-1',
        name: 'Cloud',
        hardwareId: 'this-hardware',
        isOnline: true,
      );

      final first = client.modelSnapshot(agent: mergedLocal);
      final second = client.modelSnapshot(agent: cloudRow);
      await pumpEventQueue();

      expect(snapshotCommands(), hasLength(1));
      answer(snapshotCommands().single, 'inst-shared');
      final results = await Future.wait([first, second]);
      expect(results.map((snapshot) => snapshot.instances.single.id), ['inst-shared', 'inst-shared']);

      final other = DeviceConfig(
        id: 'other-1',
        name: 'Other',
        hardwareId: 'other-hardware',
        isOnline: true,
      );
      final third = client.modelSnapshot(agent: other);
      await pumpEventQueue();
      final cloudCommands = cloud.capturedCommands.where((entry) => entry['command'] == 'model.snapshot').toList();
      expect(snapshotCommands(), hasLength(1));
      expect(cloudCommands, hasLength(1));
      final requestId = (cloudCommands.single['payload'] as Map)['request_id'] as String;
      cloud.debugEmitEvent({
        'device_id': 'other-1',
        'event': 'model.snapshot_result',
        'request_id': requestId,
        'payload': {
          'request_id': requestId,
          'instances': [
            {'id': 'inst-other', 'display_name': 'inst-other', 'models': <Object>[]},
          ],
          'recent': <Object>[],
        },
      });
      expect((await third).instances.single.id, 'inst-other');
    });

    test('no-local fallback and a valid cloud inventory row do not join different wire targets', () async {
      AppPlatform.overrideIsDesktop = true;
      addTearDown(() => AppPlatform.overrideIsDesktop = null);
      final localDown = _NoopConnectSocket(hardwareId: 'this-hardware');
      final cloudReady = FakeSanadSocketService(hardwareId: 'this-hardware')..setConnected(true);
      final coord = DeviceConnectionCoordinator(
        cloudSocketService: cloudReady,
        localSocketService: localDown,
        currentDeviceId: 'this-hardware',
      );
      final c = ProviderSetupClientImpl(
        connectionCoordinator: coord,
        commandClient: DeviceCommandClient(connectionCoordinator: coord),
      );
      addTearDown(() {
        coord.dispose();
        localDown.dispose();
        cloudReady.dispose();
      });
      List<Map<String, dynamic>> cloudSnapshots() => cloudReady.capturedCommands
          .where((entry) => entry['command'] == 'model.snapshot')
          .toList();
      void answer(FakeSanadSocketService socket, Map<String, dynamic> command, String instanceId) {
        final requestId = (command['payload'] as Map)['request_id'] as String;
        socket.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'model.snapshot_result',
          'request_id': requestId,
          'payload': {
            'request_id': requestId,
            'instances': [
              {'id': instanceId, 'display_name': instanceId, 'models': <Object>[]},
            ],
            'recent': <Object>[],
          },
        });
      }

      final synthetic = c.modelSnapshot();
      await pumpEventQueue();
      expect(cloudSnapshots(), hasLength(1));
      expect(cloudSnapshots().single['device_id'], 'this-hardware');

      final cloudRow = DeviceConfig(
        id: 'cloud-owner-1',
        name: 'Cloud',
        hardwareId: 'this-hardware',
        isOnline: true,
      );
      final cloudRequest = c.modelSnapshot(agent: cloudRow);
      await pumpEventQueue();
      answer(cloudReady, cloudSnapshots().first, 'inst-synthetic');
      expect((await synthetic).instances.single.id, 'inst-synthetic');
      final cloudOutcome = cloudRequest.then<String>(
        (snapshot) => snapshot.instances.single.id,
        onError: (Object error) => 'error:$error',
      );
      await pumpEventQueue();

      expect(
        cloudSnapshots(),
        hasLength(2),
        reason: 'hardware-addressed fallback and backend-addressed cloud row are different wire flights',
      );
      expect(cloudSnapshots().last['device_id'], 'cloud-owner-1');
      answer(cloudReady, cloudSnapshots().last, 'inst-cloud');
      expect(await cloudOutcome, 'inst-cloud');
    });

    test('local takeover does not join an unanswered cloud snapshot flight', () async {
      AppPlatform.overrideIsDesktop = true;
      addTearDown(() => AppPlatform.overrideIsDesktop = null);
      final localDown = _NoopConnectSocket(hardwareId: 'this-hardware');
      final cloudReady = FakeSanadSocketService(hardwareId: 'this-hardware')..setConnected(true);
      final coord = DeviceConnectionCoordinator(
        cloudSocketService: cloudReady,
        localSocketService: localDown,
        currentDeviceId: 'this-hardware',
      );
      final c = ProviderSetupClientImpl(
        connectionCoordinator: coord,
        commandClient: DeviceCommandClient(connectionCoordinator: coord),
      );
      addTearDown(() {
        coord.dispose();
        localDown.dispose();
        cloudReady.dispose();
      });
      List<Map<String, dynamic>> snapshotsOn(FakeSanadSocketService socket) => socket.capturedCommands
          .where((entry) => entry['command'] == 'model.snapshot')
          .toList();
      void answer(FakeSanadSocketService socket, Map<String, dynamic> command, String instanceId) {
        final requestId = (command['payload'] as Map)['request_id'] as String;
        socket.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'model.snapshot_result',
          'request_id': requestId,
          'payload': {
            'request_id': requestId,
            'instances': [
              {'id': instanceId, 'display_name': instanceId, 'models': <Object>[]},
            ],
            'recent': <Object>[],
          },
        });
      }

      final mergedLocal = DeviceConfig(
        id: 'this-hardware',
        name: 'Local',
        hardwareId: 'this-hardware',
        metadata: {'cloud_device_id': 'cloud-owner-1'},
        isOnline: true,
      );
      final publications = <ModelSnapshotPublication>[];
      final sub = c.modelSnapshots.listen(publications.add);
      addTearDown(sub.cancel);
      final cloudFlight = c.modelSnapshot(agent: mergedLocal);
      await pumpEventQueue();
      expect(snapshotsOn(cloudReady), hasLength(1));
      expect(snapshotsOn(cloudReady).single['device_id'], 'cloud-owner-1');

      localDown.setConnected(true);
      final localFlight = c.modelSnapshot(agent: mergedLocal);
      await pumpEventQueue();
      Object? cloudError;
      final cloudOutcome = cloudFlight.then<String>(
        (snapshot) => snapshot.instances.single.id,
        onError: (Object error) {
          cloudError = error;
          return 'error:$error';
        },
      );
      answer(cloudReady, snapshotsOn(cloudReady).single, 'inst-cloud');
      expect(await cloudOutcome, startsWith('error:'));
      expect(cloudError, isA<StateError>());
      expect(
        publications,
        isEmpty,
        reason: 'a retired cloud completion must not publish as current after local takeover',
      );

      final localOutcome = localFlight.then<String>(
        (snapshot) => snapshot.instances.single.id,
        onError: (Object error) => 'error:$error',
      );
      await pumpEventQueue();

      expect(
        snapshotsOn(localDown),
        hasLength(1),
        reason: 'local takeover must issue a fresh local flight instead of joining the cloud request',
      );
      expect(snapshotsOn(localDown).single['device_id'], 'this-hardware');
      answer(localDown, snapshotsOn(localDown).single, 'inst-local');
      expect(await localOutcome, 'inst-local');
      await pumpEventQueue();
      expect(publications, hasLength(1));
      expect(publications.single.deviceId, 'cloud-owner-1');
      expect(publications.single.isCurrentDevice, isTrue);
    });

    test('same-scope cloud reconnect retires a pre-reconnect snapshot flight', () async {
      final remote = DeviceConfig(
        id: 'cloud-owner-1',
        name: 'Cloud',
        hardwareId: 'remote-hardware',
        isOnline: true,
      );
      List<Map<String, dynamic>> cloudSnapshots() => cloud.capturedCommands
          .where((entry) => entry['command'] == 'model.snapshot')
          .toList();
      void answer(Map<String, dynamic> command, String instanceId) {
        final requestId = (command['payload'] as Map)['request_id'] as String;
        cloud.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'model.snapshot_result',
          'request_id': requestId,
          'payload': {
            'request_id': requestId,
            'instances': [
              {'id': instanceId, 'display_name': instanceId, 'models': <Object>[]},
            ],
            'recent': <Object>[],
          },
        });
      }

      final publications = <ModelSnapshotPublication>[];
      final sub = client.modelSnapshots.listen(publications.add);
      addTearDown(sub.cancel);

      final oldFlight = client.modelSnapshot(agent: remote);
      Object? oldError;
      final oldOutcome = oldFlight.then<String>(
        (snapshot) => snapshot.instances.single.id,
        onError: (Object error) {
          oldError = error;
          return 'error';
        },
      );
      await pumpEventQueue();
      expect(cloudSnapshots(), hasLength(1));
      final oldCommand = cloudSnapshots().single;

      // A same-scope cloud reconnect advances the transport generation while
      // the pre-reconnect request remains unanswered.
      cloud.setConnected(false);
      await pumpEventQueue();
      cloud.setConnected(true);
      await pumpEventQueue();

      final freshFlight = client.modelSnapshot(agent: remote);
      await pumpEventQueue();
      expect(
        cloudSnapshots(),
        hasLength(2),
        reason: 'the post-reconnect call must open a new flight instead of joining the old one',
      );
      final freshCommand = cloudSnapshots().last;
      answer(freshCommand, 'inst-fresh');
      expect((await freshFlight).instances.single.id, 'inst-fresh');

      answer(oldCommand, 'inst-stale');
      expect(await oldOutcome, 'error');
      expect(oldError, isA<StateError>());
      await pumpEventQueue();

      expect(publications, hasLength(1));
      expect(publications.single.snapshot.instances.single.id, 'inst-fresh');
    });
  });

  group('ProviderSetupClientImpl.modelUpdates', () {
    test('projects local socket model.cache_updated events into ModelCacheUpdateEvent', () async {
      final events = <ModelCacheUpdateEvent>[];
      final sub = client.modelUpdates.listen(events.add);

      local.debugEmitEvent({
        'device_id': 'this-hardware',
        'event': 'model.cache_updated',
        'payload': {
          'provider_instance_id': 'provider-1',
          'status': 'updated',
          'models': [
            {'id': 'o3'},
          ],
        },
      });

      await pumpEventQueue();

      expect(events.length, 1);
      expect(events.first.providerInstanceId, 'provider-1');
      expect(events.first.status, 'updated');
      expect(events.first.isUpdated, isTrue);
      expect(events.first.deviceId, 'this-hardware');

      await sub.cancel();
    });

    test('projects cloud socket model.cache_updated events', () async {
      final events = <ModelCacheUpdateEvent>[];
      final sub = client.modelUpdates.listen(events.add);

      cloud.debugEmitEvent({
        'device_id': 'remote-hardware',
        'event': 'model.cache_updated',
        'payload': {
          'provider_instance_id': 'provider-2',
          'status': 'failed',
          'error': 'Remote failure',
        },
      });

      await pumpEventQueue();

      expect(events.length, 1);
      expect(events.first.providerInstanceId, 'provider-2');
      expect(events.first.status, 'failed');
      expect(events.first.isFailed, isTrue);

      await sub.cancel();
    });

    test('ignores unrelated socket events', () async {
      final events = <ModelCacheUpdateEvent>[];
      final sub = client.modelUpdates.listen(events.add);

      local.debugEmitEvent({
        'event': 'capabilities_changed',
        'payload': {'caps': {}},
      });
      local.debugEmitEvent({
        'event': 'session.updated',
        'payload': {'session_id': 's1'},
      });

      await pumpEventQueue();

      expect(events, isEmpty);

      await sub.cancel();
    });

    test('supports multiple concurrent listeners on modelUpdates', () async {
      final events1 = <ModelCacheUpdateEvent>[];
      final events2 = <ModelCacheUpdateEvent>[];
      final sub1 = client.modelUpdates.listen(events1.add);
      final sub2 = client.modelUpdates.listen(events2.add);

      local.debugEmitEvent({
        'device_id': 'this-hardware',
        'event': 'model.cache_updated',
        'payload': {
          'provider_instance_id': 'provider-1',
          'status': 'updated',
        },
      });

      await pumpEventQueue();

      expect(events1.length, 1);
      expect(events2.length, 1);
      expect(events1.first.providerInstanceId, 'provider-1');
      expect(events2.first.providerInstanceId, 'provider-1');

      await sub1.cancel();
      await sub2.cancel();
    });

    test('supports cancel and resubscribe without leaking or duplicating events', () async {
      final events1 = <ModelCacheUpdateEvent>[];
      final sub1 = client.modelUpdates.listen(events1.add);

      local.debugEmitEvent({
        'device_id': 'this-hardware',
        'event': 'model.cache_updated',
        'payload': {
          'provider_instance_id': 'provider-1',
          'status': 'updated',
        },
      });
      await pumpEventQueue();
      expect(events1.length, 1);

      await sub1.cancel();

      // Emit while no listeners
      local.debugEmitEvent({
        'device_id': 'this-hardware',
        'event': 'model.cache_updated',
        'payload': {
          'provider_instance_id': 'provider-1',
          'status': 'updated',
        },
      });
      await pumpEventQueue();

      // Resubscribe with fresh listener
      final events2 = <ModelCacheUpdateEvent>[];
      final sub2 = client.modelUpdates.listen(events2.add);

      local.debugEmitEvent({
        'device_id': 'this-hardware',
        'event': 'model.cache_updated',
        'payload': {
          'provider_instance_id': 'provider-1',
          'status': 'updated',
        },
      });
      await pumpEventQueue();

      expect(events2.length, 1);
      expect(events1.length, 1); // unmutated after cancel

      await sub2.cancel();
    });

    test('rejects unscoped cloud socket events without fabricating local identity', () async {
      final events = <ModelCacheUpdateEvent>[];
      final sub = client.modelUpdates.listen(events.add);

      cloud.debugEmitEvent({
        'event': 'model.cache_updated',
        'payload': {
          'provider_instance_id': 'provider-1',
          'status': 'updated',
        },
      });

      await pumpEventQueue();

      expect(events, isEmpty);

      await sub.cancel();
    });

    test('derives local attribution from coordinator currentDeviceId when local event omits device identity', () async {
      final events = <ModelCacheUpdateEvent>[];
      final sub = client.modelUpdates.listen(events.add);

      local.debugEmitEvent({
        'event': 'model.cache_updated',
        'payload': {
          'provider_instance_id': 'provider-1',
          'status': 'updated',
        },
      });

      await pumpEventQueue();

      expect(events.length, 1);
      expect(events.first.deviceId, 'this-hardware');

      await sub.cancel();
    });

    test('rejects malformed provider ID or unknown status before admission', () async {
      final events = <ModelCacheUpdateEvent>[];
      final sub = client.modelUpdates.listen(events.add);

      local.debugEmitEvent({
        'device_id': 'this-hardware',
        'event': 'model.cache_updated',
        'payload': {
          'provider_instance_id': '',
          'status': 'updated',
        },
      });
      local.debugEmitEvent({
        'device_id': 'this-hardware',
        'event': 'model.cache_updated',
        'payload': {
          'provider_instance_id': 'provider-1',
          'status': 'in_progress',
        },
      });

      await pumpEventQueue();

      expect(events, isEmpty);

      await sub.cancel();
    });
  });
}
