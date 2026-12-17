import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input_panel.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client_impl.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../helpers/fake_conversation_repository.dart';
import '../helpers/fake_device_preferences_repository.dart';
import '../helpers/fake_device_repository.dart';
import '../helpers/fake_socket.dart';
import '../helpers/pump_app.dart';
import '../mocks/mock_socket_service.dart';

/// Issue #416 red-first cold New Conversation timeline (C1).
///
/// Mounts the real composer stack with no session, route, or cache. The
/// agentless catalog path addresses the current local device (wire binding A)
/// and makes its empty snapshot authoritative in the local logical slot. The
/// local transport then drops, readiness seeds the provider/model pair, and an
/// active agent with the same canonical logical key now resolves to the cloud
/// wire binding B. C1 is confirmed when the owner reuses A for B: no B
/// `model.snapshot` request is issued and the settled composer shows only the
/// model id plus `Not reported` instead of the provider display name and
/// thinking level.
const seededProviderId = '11111111-1111-4111-8111-111111111111';

const _capabilitiesPayload = <String, dynamic>{
  'supports_workspaces': true,
  'workspace_required': false,
  'supports_workspace_selection': true,
  'thinking_mode_source': 'model',
  'thinking_mode_scope': 'session',
  'supports_thinking_mode_change': true,
};

final _snapshotA = <String, dynamic>{
  'instances': <Object>[],
  'recent': <Object>[],
};

final _snapshotB = <String, dynamic>{
  'instances': [
    {
      'id': seededProviderId,
      'display_name': 'Seed Provider',
      'status': 'ready',
      'is_default': true,
      'cache_status': 'fetched',
      'models': [
        {
          'id': 'model-b',
          'thinking_control': {
            'status': 'supported',
            'kind': 'effort',
            'default_option_id': 'high',
            'options': [
              {'id': 'low', 'label': 'Low'},
              {'id': 'high', 'label': 'High'},
            ],
          },
        },
      ],
    },
  ],
  'recent': <Object>[],
};

void main() {
  late FakeSanadSocketService local;
  late FakeSanadSocketService cloud;
  late DeviceConnectionCoordinator coordinator;
  late ProviderSetupClientImpl client;
  late ProviderUsageCubit usageCubit;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late FakeSanadSocketService cubitSocket;
  late TestDeviceCubit agentCubit;
  late FakeConversationRepository conversationRepository;
  late ConversationCacheRepository cacheRepository;
  late SessionCubit sessionCubit;
  late SessionMessagesCubit messagesCubit;
  late ConversationInputCubit inputCubit;
  late DeviceCapabilitiesStore capabilitiesStore;
  late FakeDevicePreferencesRepository preferencesRepository;
  late List<String> trace;
  late Set<String> answeredRequestIds;

  // Same canonical logical key (`this-hardware`): the device row is the local
  // inventory row with no cloud alias metadata. A was read while the local
  // transport was connected; B resolves over the cloud transport after the
  // local transport drops, so A and B have different wire bindings.
  final bindingB = DeviceConfig(
    id: 'this-hardware',
    name: 'Computer',
    hardwareId: 'this-hardware',
    isOnline: true,
  );

  List<Map<String, dynamic>> commandsOn(FakeSanadSocketService socket, String command) =>
      socket.capturedCommands.where((entry) => entry['command'] == command).toList();

  void record(String line) => trace.add(line);

  /// Answers every not-yet-answered device command on [socket] with neutral
  /// results. A `model.snapshot` on the cloud transport is answered with the
  /// seeded B snapshot only when [answerCloudSnapshotWithB] is true; otherwise
  /// it stays unanswered so the trace shows whether one was requested at all.
  void answerPending(
    FakeSanadSocketService socket, {
    required String socketName,
    required Map<String, dynamic> snapshotPayload,
    bool answerList = true,
    bool answerSupport = true,
  }) {
    for (final command in socket.capturedCommands) {
      final payload = command['payload'] as Map?;
      final requestId = payload?['request_id'] as String?;
      if (requestId == null) continue;
      final answerKey = '$socketName:$requestId';
      if (answeredRequestIds.contains(answerKey)) continue;
      final name = command['command'] as String?;
      if (name == 'model.snapshot') {
        answeredRequestIds.add(answerKey);
        record('answer model.snapshot on $socketName device_id=${command['device_id']} '
            'request_id=$requestId');
        socket.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'model.snapshot_result',
          'request_id': requestId,
          'payload': {'request_id': requestId, ...snapshotPayload},
        });
      } else if (name == 'provider.instances.list' && answerList) {
        answeredRequestIds.add(answerKey);
        record('answer provider.instances.list (empty) on $socketName device_id=${command['device_id']}');
        socket.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'provider.instances.result',
          'request_id': requestId,
          'payload': {'request_id': requestId, 'instances': <Object>[]},
        });
      } else if (name == 'provider.usage.support' && answerSupport) {
        answeredRequestIds.add(answerKey);
        socket.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'provider.usage.support_result',
          'request_id': requestId,
          'payload': {
            'request_id': requestId,
            'support': {seededProviderId: false},
          },
        });
      }
    }
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() done, {
    int ticks = 80,
    Duration step = const Duration(milliseconds: 25),
  }) async {
    for (var i = 0; i < ticks && !done(); i++) {
      await tester.pump(step);
    }
  }

  setUp(() {
    trace = <String>[];
    answeredRequestIds = <String>{};
    local = FakeSanadSocketService(hardwareId: 'this-hardware')..setConnected(true);
    local.autoCapabilitiesPayload = _capabilitiesPayload;
    cloud = FakeSanadSocketService(hardwareId: 'this-hardware')..setConnected(true);
    cloud.autoCapabilitiesPayload = _capabilitiesPayload;
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloud,
      localSocketService: local,
      currentDeviceId: 'this-hardware',
    );
    client = ProviderSetupClientImpl(connectionCoordinator: coordinator);
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    cubitSocket = FakeSanadSocketService(hardwareId: 'this-hardware')..setConnected(true);
    cubitSocket.autoCapabilitiesPayload = _capabilitiesPayload;
    agentCubit = TestDeviceCubit(
      socketService: cubitSocket,
      agentRepository: agentRepository,
      agentClientRegistry: agentClientRegistry,
    );
    conversationRepository = FakeConversationRepository();
    cacheRepository = ConversationCacheRepository(
      cache: ConversationCacheStore(),
      transport: conversationRepository,
    );
    preferencesRepository = FakeDevicePreferencesRepository();
    agentRepository.seedAgents([bindingB], activeAgentId: bindingB.id);
    capabilitiesStore = DeviceCapabilitiesStore(coordinator);
  });

  testWidgets('cold New Conversation timeline proves C1 and resolves on B', (tester) async {
    AppPlatform.overrideIsDesktop = true;
    addTearDown(() => AppPlatform.overrideIsDesktop = null);
    addTearDown(() {
      coordinator.dispose();
      local.dispose();
      cloud.dispose();
      cubitSocket.dispose();
      conversationRepository.dispose();
      agentRepository.dispose();
    });

    usageCubit = ProviderUsageCubit(client: client, localDeviceId: 'this-hardware');
    getIt.registerSingleton<ProviderUsageCubit>(usageCubit);

    sessionCubit = SessionCubit(
      agentCubit: agentCubit,
      socketService: cubitSocket,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
    );
    messagesCubit = SessionMessagesCubit(
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      conversationRepository: conversationRepository,
      conversationCacheRepository: cacheRepository,
      preferencesRepository: preferencesRepository,
      capabilitiesStore: capabilitiesStore,
    );
    inputCubit = ConversationInputCubit(messagesCubit: messagesCubit);

    // 1. Cold agentless catalog read while the local transport is connected:
    //    it addresses the local device (wire binding A) and its neutral empty
    //    snapshot becomes authoritative in the local logical slot.
    var agentlessDone = false;
    unawaited(usageCubit.ensureProviderDisplayNames(agent: null).whenComplete(() => agentlessDone = true));
    await pumpUntil(tester, () {
      answerPending(local, socketName: 'local', snapshotPayload: _snapshotA);
      return agentlessDone;
    });
    expect(agentlessDone, isTrue, reason: 'cold agentless catalog must settle');
    final localSnapshots = commandsOn(local, 'model.snapshot');
    expect(localSnapshots, hasLength(1));
    expect(localSnapshots.single['device_id'], 'this-hardware');
    final entryA = usageCubit.state.modelSnapshotStateFor('this-hardware');
    expect(entryA?.isAuthoritative, isTrue);
    expect(entryA?.snapshot?.instances, isEmpty);
    record('COLD A: local model.snapshot device_id=${localSnapshots.single['device_id']} '
        'accepted authoritative empty snapshot in logical slot this-hardware');

    // 2. Local transport drops: the same canonical logical key now resolves to
    //    the cloud wire binding for the active agent.
    local.setConnected(false);
    await tester.pump();
    await tester.pump();
    record('local transport disconnected; cloudReady=${cloud.isConnected}');

    // 3. Readiness-seeded pair + active agent B, and capabilities from cloud.
    var capsDone = false;
    unawaited(capabilitiesStore.ensureFreshForAgent(bindingB, force: true).whenComplete(() => capsDone = true));
    await pumpUntil(tester, () {
      final caps = capabilitiesStore.getForAgent(bindingB.id);
      return capsDone && caps.usesModelThinkingControls;
    });
    expect(capabilitiesStore.getForAgent(bindingB.id).usesModelThinkingControls, isTrue);

    agentCubit.emitState(DeviceActive(activeAgent: bindingB, agents: [bindingB]));
    await tester.pump();
    inputCubit.initializeProviderSelection(providerId: seededProviderId, model: 'model-b');
    await tester.pump();
    expect(inputCubit.state.nextMessageProviderId, seededProviderId);
    expect(inputCubit.state.nextMessageModel, 'model-b');

    // 4. Mount the cold composer with no session, no route, and empty cache.
    await pumpTestApp(
      tester,
      agentCubit: agentCubit,
      sessionCubit: sessionCubit,
      sessionMessagesCubit: messagesCubit,
      conversationInputCubit: inputCubit,
      capabilities: capabilitiesStore,
      conversationCacheRepository: cacheRepository,
      child: ConversationInputPanel(
        onSendMessage: (_, {intent = MessageDeliveryIntent.auto, sendStamp}) {},
      ),
    );
    await tester.pump(const Duration(milliseconds: 25));

    // 5. Let the cold composer run to a settled state. Only a cloud
    //    model.snapshot gets the seeded B payload; list fallback stays neutral
    //    (empty) on both transports. A cloud snapshot is answered only when the
    //    composer actually requested one from B.
    var cloudSnapshotAnswered = false;
    for (var i = 0; i < 24; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      answerPending(local, socketName: 'local', snapshotPayload: _snapshotA);
      if (commandsOn(cloud, 'model.snapshot').isNotEmpty) {
        answerPending(cloud, socketName: 'cloud', snapshotPayload: _snapshotB);
        cloudSnapshotAnswered = true;
      } else {
        answerPending(cloud, socketName: 'cloud', snapshotPayload: _snapshotB);
      }
    }
    // Let any queued microtasks/short timers settle.
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    record('cloud snapshot answered=$cloudSnapshotAnswered');

    // Record the trace for the assertion failure / PR evidence.
    final cloudSnapshots = commandsOn(cloud, 'model.snapshot');
    final localSnapshotsAll = commandsOn(local, 'model.snapshot');
    record('AFTER MOUNT: local model.snapshot count=${localSnapshotsAll.length}, '
        'cloud model.snapshot count=${cloudSnapshots.length}');
    record('cloud model.snapshot device_ids=${cloudSnapshots.map((c) => c['device_id']).toList()}');
    record('logical key A=${entryA?.isAuthoritative == true ? 'this-hardware' : '?'} '
        'logical key B=${bindingB.canonicalDeviceKey}');
    record('A wire binding: local scope protocol=this-hardware; '
        'B wire binding: cloud scope protocol=${bindingB.accountDeviceId ?? bindingB.id}');
    record('provider UUID rendered=${find.text(seededProviderId).evaluate().isNotEmpty}');
    record('model-only label present=${find.text('model-b').evaluate().isNotEmpty}');
    record('provider label present=${find.textContaining('Seed Provider').evaluate().isNotEmpty}');
    record('Not reported present=${find.textContaining('Not reported').evaluate().isNotEmpty}');
    record('High present=${find.text('High').evaluate().isNotEmpty}');
    record('list fallback commands local=${commandsOn(local, 'provider.instances.list').length} '
        'cloud=${commandsOn(cloud, 'provider.instances.list').length}');
    final finalEntry = usageCubit.state.modelSnapshotStateFor(bindingB.canonicalDeviceKey);
    record('owner B entry authoritative=${finalEntry?.isAuthoritative} '
        'instances=${finalEntry?.snapshot?.instances.map((i) => i.id).toList()}');
    record('displayNames=${usageCubit.state.displayNamesFor(bindingB.canonicalDeviceKey)}');
    final traceText = trace.join('\n');

    // Pre-resolution / settled assertions. The seeded UUID is never rendered
    // literally; the provider name and thinking level must resolve from B.
    expect(find.text(seededProviderId), findsNothing, reason: traceText);
    expect(
      cloudSnapshots,
      hasLength(1),
      reason: 'C1: a catalog snapshot A under the local wire binding must not '
          'be reused for B on the cloud wire binding; one B model.snapshot must '
          'address the cloud binding.\n$traceText',
    );
    expect(
      cloudSnapshots.single['device_id'],
      'this-hardware',
      reason: traceText,
    );
    expect(find.textContaining('Seed Provider'), findsWidgets, reason: traceText);
    expect(find.text('High'), findsOneWidget, reason: traceText);
  });

  tearDown(() async {
    if (getIt.isRegistered<ProviderUsageCubit>()) {
      await getIt.unregister<ProviderUsageCubit>();
    }
    if (usageCubit.isClosed == false) await usageCubit.close();
    if (inputCubit.isClosed == false) await inputCubit.close();
    if (messagesCubit.isClosed == false) await messagesCubit.close();
    if (sessionCubit.isClosed == false) await sessionCubit.close();
    if (agentCubit.isClosed == false) await agentCubit.close();
    capabilitiesStore.dispose();
  });
}
