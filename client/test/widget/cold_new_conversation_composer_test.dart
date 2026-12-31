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
import 'package:sanad_client/features/devices/domain/models/capability.dart';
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
/// wire binding B. C1 was confirmed by the red run when the owner reused A for
/// B: no B `model.snapshot` request was issued and the settled composer showed
/// only the model id plus `Not reported`. Green is one B snapshot and both
/// projections (provider display name + thinking level) without a session
/// visit.
const seededProviderId = '11111111-1111-4111-8111-111111111111';

const _capabilitiesPayload = <String, dynamic>{
  'supports_workspaces': true,
  'workspace_required': false,
  'supports_workspace_selection': true,
  'thinking_mode_source': 'model',
  'thinking_mode_scope': 'message',
  'supports_thinking_mode_change': true,
};

final _snapshotA = <String, dynamic>{
  'instances': <Object>[],
  'recent': <Object>[],
};

Map<String, dynamic> _snapshotB({required bool withDefault}) => {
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
            if (withDefault) 'default_option_id': 'high',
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

/// Counts transport work so zero-request/zero-connection assertions hold.
/// `connect()` only counts: it never reconnects a dropped transport, so a
/// later request cannot silently switch back to the retired binding.
class _CountingSocket extends FakeSanadSocketService {
  _CountingSocket({super.hardwareId});

  int connectCalls = 0;
  final List<String> emittedEvents = [];

  @override
  Future<void> connect() async {
    connectCalls += 1;
  }

  @override
  void emit(String event, dynamic data) {
    emittedEvents.add(event);
    super.emit(event, data);
  }
}

void main() {
  late _CountingSocket local;
  late _CountingSocket cloud;
  late DeviceConnectionCoordinator coordinator;
  late ProviderSetupClientImpl client;
  late ProviderUsageCubit usageCubit;
  late FakeDeviceRepository agentRepository;
  late FakeDeviceClientRegistry agentClientRegistry;
  late _CountingSocket cubitSocket;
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
  /// results. List fallback stays empty on both transports.
  void answerPending(
    FakeSanadSocketService socket, {
    required String socketName,
    required Map<String, dynamic> snapshotPayload,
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
      } else if (name == 'provider.instances.list') {
        answeredRequestIds.add(answerKey);
        record('answer provider.instances.list (empty) on $socketName device_id=${command['device_id']}');
        socket.debugEmitEvent({
          'device_id': command['device_id'],
          'event': 'provider.instances.result',
          'request_id': requestId,
          'payload': {'request_id': requestId, 'instances': <Object>[]},
        });
      } else if (name == 'provider.usage.support') {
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

  /// Drives a cubit call under the widget test's fake clock.
  Future<void> drive(WidgetTester tester, Future<void> call) async {
    var done = false;
    unawaited(call.whenComplete(() => done = true));
    for (var i = 0; i < 60 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(done, isTrue, reason: 'composer call must complete');
    await tester.pump(const Duration(milliseconds: 50));
  }

  setUp(() {
    trace = <String>[];
    answeredRequestIds = <String>{};
    local = _CountingSocket(hardwareId: 'this-hardware')..setConnected(true);
    local.autoCapabilitiesPayload = _capabilitiesPayload;
    cloud = _CountingSocket(hardwareId: 'this-hardware')..setConnected(true);
    cloud.autoCapabilitiesPayload = _capabilitiesPayload;
    coordinator = DeviceConnectionCoordinator(
      cloudSocketService: cloud,
      localSocketService: local,
      currentDeviceId: 'this-hardware',
    );
    client = ProviderSetupClientImpl(connectionCoordinator: coordinator);
    agentRepository = FakeDeviceRepository();
    agentClientRegistry = FakeDeviceClientRegistry();
    cubitSocket = _CountingSocket(hardwareId: 'this-hardware')..setConnected(true);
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

  /// Mounts the cold stack through step 4: agentless local snapshot A becomes
  /// authoritative, the local transport drops, capabilities and the readiness
  /// pair resolve for the cloud binding, and the composer is mounted with the
  /// pending cloud snapshot still unanswered when [answerB] is false.
  Future<bool> mountCold(
    WidgetTester tester, {
    bool answerB = true,
    bool withDefault = true,
  }) async {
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

    // 5. Answer the cloud B snapshot when requested; list fallback stays
    //    neutral (empty) on both transports.
    final snapshotB = _snapshotB(withDefault: withDefault);
    if (answerB) {
      var answered = false;
      for (var i = 0; i < 24; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        answerPending(local, socketName: 'local', snapshotPayload: _snapshotA);
        if (commandsOn(cloud, 'model.snapshot').isNotEmpty) {
          answerPending(cloud, socketName: 'cloud', snapshotPayload: snapshotB);
          answered = true;
        }
      }
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump();
      record('cloud snapshot answered=$answered');
    }
    return true;
  }

  void recordTrace() {
    final cloudSnapshots = commandsOn(cloud, 'model.snapshot');
    final localSnapshotsAll = commandsOn(local, 'model.snapshot');
    record('AFTER MOUNT: local model.snapshot count=${localSnapshotsAll.length}, '
        'cloud model.snapshot count=${cloudSnapshots.length}');
    record('cloud model.snapshot device_ids=${cloudSnapshots.map((c) => c['device_id']).toList()}');
    record('logical key B=${bindingB.canonicalDeviceKey}');
    record('A wire binding: local scope protocol=this-hardware; '
        'B wire binding: cloud scope protocol=${bindingB.accountDeviceId ?? bindingB.id}');
    record('provider UUID rendered=${find.text(seededProviderId).evaluate().isNotEmpty}');
    record('model-only label present=${find.text('model-b').evaluate().isNotEmpty}');
    record('provider label present=${find.textContaining('Seed Provider').evaluate().isNotEmpty}');
    record('Not reported present=${find.textContaining('Not reported').evaluate().isNotEmpty}');
    record('High present=${find.text('High').evaluate().isNotEmpty}');
    record('Loading present=${find.text('Loading...').evaluate().isNotEmpty}');
    record('list fallback commands local=${commandsOn(local, 'provider.instances.list').length} '
        'cloud=${commandsOn(cloud, 'provider.instances.list').length}');
    final finalEntry = usageCubit.state.modelSnapshotStateFor(bindingB.canonicalDeviceKey);
    record('owner B entry authoritative=${finalEntry?.isAuthoritative} '
        'instances=${finalEntry?.snapshot?.instances.map((i) => i.id).toList()}');
    record('displayNames=${usageCubit.state.displayNamesFor(bindingB.canonicalDeviceKey)}');
  }

  testWidgets('cold New Conversation timeline proves C1 and resolves on B', (tester) async {
    AppPlatform.overrideIsDesktop = true;
    addTearDown(() => AppPlatform.overrideIsDesktop = null);
    addTearDown(() {
      coordinator.dispose();
      local.dispose();
      cloud.dispose();
      cubitSocket.dispose();
      unawaited(conversationRepository.dispose());
      agentRepository.dispose();
    });

    await mountCold(tester);
    recordTrace();
    final cloudSnapshots = commandsOn(cloud, 'model.snapshot');
    final traceText = trace.join('\n');

    // Pre-resolution / settled assertions. The seeded UUID is never rendered
    // literally; the provider name and thinking level resolve from B.
    expect(find.text(seededProviderId), findsNothing, reason: traceText);
    expect(
      cloudSnapshots,
      hasLength(1),
      reason: 'C1: a catalog snapshot A under the local wire binding must not '
          'be reused for B on the cloud wire binding; one B model.snapshot must '
          'address the cloud binding.\n$traceText',
    );
    expect(cloudSnapshots.single['device_id'], 'this-hardware', reason: traceText);
    expect(find.textContaining('Seed Provider'), findsWidgets, reason: traceText);
    expect(find.text('High'), findsOneWidget, reason: traceText);
    expect(find.textContaining('Not reported'), findsNothing, reason: traceText);
    // Both projections come from B without visiting another session, and the
    // route admission never writes device preferences.
    expect(sessionCubit.state.selectedSession, isNull, reason: 'no session visit');
    expect(
      preferencesRepository.getLastThinkingMode(bindingB.id),
      isNull,
      reason: 'no thinking preference is written by the cold projection/admission',
    );
    // The readiness seed wrote only the provider/model pair.
    expect(preferencesRepository.getLastProvider(bindingB.id), seededProviderId);
    expect(preferencesRepository.getLastModel(bindingB.id), 'model-b');
  });

  testWidgets('matching unchanged remounts and callers add zero commands and zero connect/presence work', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = true;
    addTearDown(() => AppPlatform.overrideIsDesktop = null);
    addTearDown(() {
      coordinator.dispose();
      local.dispose();
      cloud.dispose();
      cubitSocket.dispose();
      unawaited(conversationRepository.dispose());
      agentRepository.dispose();
    });

    await mountCold(tester);
    expect(commandsOn(cloud, 'model.snapshot'), hasLength(1));

    final snapshotCountBefore = commandsOn(cloud, 'model.snapshot').length;
    final localSnapshotCountBefore = commandsOn(local, 'model.snapshot').length;
    final listCountBefore =
        commandsOn(local, 'provider.instances.list').length + commandsOn(cloud, 'provider.instances.list').length;
    final localConnectBefore = local.connectCalls;
    final cloudConnectBefore = cloud.connectCalls;
    final localEmitsBefore = local.emittedEvents.where((e) => e == 'delivery_presence_interest' || e == 'get_capabilities').length;
    final cloudEmitsBefore = cloud.emittedEvents.where((e) => e == 'delivery_presence_interest' || e == 'get_capabilities').length;

    // Matching unchanged callers on the same route/agent add no requests.
    await drive(tester, usageCubit.ensureModelSnapshot(
      agent: bindingB,
      providerId: seededProviderId,
      modelId: 'model-b',
    ));
    await drive(tester, usageCubit.ensureProviderDisplayNames(agent: bindingB));

    // Unmount and remount the cold composer for the same route.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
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
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      answerPending(local, socketName: 'local', snapshotPayload: _snapshotA);
      if (commandsOn(cloud, 'model.snapshot').isNotEmpty) {
        answerPending(cloud, socketName: 'cloud', snapshotPayload: _snapshotB(withDefault: true));
      }
    }
    await tester.pump(const Duration(milliseconds: 100));

    expect(commandsOn(cloud, 'model.snapshot'), hasLength(snapshotCountBefore));
    expect(commandsOn(local, 'model.snapshot'), hasLength(localSnapshotCountBefore));
    expect(
      commandsOn(local, 'provider.instances.list').length + commandsOn(cloud, 'provider.instances.list').length,
      listCountBefore,
      reason: 'unchanged same-binding catalog hits add zero list commands',
    );
    expect(local.connectCalls, localConnectBefore, reason: 'fresh hits must not connect the local transport');
    expect(cloud.connectCalls, cloudConnectBefore, reason: 'fresh hits must not connect the cloud transport');
    expect(
      local.emittedEvents.where((e) => e == 'delivery_presence_interest' || e == 'get_capabilities').length,
      localEmitsBefore,
      reason: 'fresh hits must not synchronize delivery presence or capabilities',
    );
    expect(
      cloud.emittedEvents.where((e) => e == 'delivery_presence_interest' || e == 'get_capabilities').length,
      cloudEmitsBefore,
      reason: 'fresh hits must not synchronize delivery presence or capabilities',
    );
    expect(find.text('High'), findsOneWidget);
  });

  testWidgets('owner decision: send during pending resolution omits thinking_mode and keeps truthful Loading; after resolution the admitted mode is sent', (
    tester,
  ) async {
    AppPlatform.overrideIsDesktop = true;
    addTearDown(() => AppPlatform.overrideIsDesktop = null);
    addTearDown(() {
      coordinator.dispose();
      local.dispose();
      cloud.dispose();
      cubitSocket.dispose();
      unawaited(conversationRepository.dispose());
      agentRepository.dispose();
    });

    // Mount with B's snapshot still unanswered: the route is unresolved.
    await mountCold(tester, answerB: false);
    // Let the cloud request dispatch without answering it.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      answerPending(local, socketName: 'local', snapshotPayload: _snapshotA);
    }
    expect(commandsOn(cloud, 'model.snapshot'), hasLength(1), reason: 'one B request is in flight');
    expect(find.byKey(const Key('route_thinking_mode_loading')), findsOneWidget, reason: 'pending header keeps its truthful state');
    expect(find.byTooltip('Loading...'), findsOneWidget);
    expect(find.text(seededProviderId), findsNothing, reason: 'provider UUID is never rendered');
    expect(find.textContaining('Not reported'), findsNothing);

    // Send while unresolved: no thinking_mode with create_session or the turn.
    await drive(tester, inputCubit.sendMessage('first cold send'));
    final created = conversationRepository.createdSessionRequests.last;
    expect(created.containsKey('thinking_mode'), isFalse, reason: 'no send gate; pending send omits the key');
    final sentPending = conversationRepository.sentMessageRequests.last;
    expect(sentPending['thinking_mode'], isNull);
    expect(find.byKey(const Key('route_thinking_mode_loading')), findsOneWidget, reason: 'header stays truthful while unresolved');
    expect(find.byTooltip('Loading...'), findsOneWidget);

    // Resolution: admitted mode resolves in memory and is sent afterwards.
    // Send the remaining snapshot over the cloud transport.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      answerPending(cloud, socketName: 'cloud', snapshotPayload: _snapshotB(withDefault: true));
    }
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(find.text('High'), findsOneWidget, reason: 'admitted route default resolves after snapshot');
    expect(find.textContaining('Seed Provider'), findsWidgets);
    expect(
      preferencesRepository.getLastThinkingMode(bindingB.id),
      isNull,
      reason: 'admission is in-memory only',
    );

    // Clear the session route so the next send targets the same route and
    // carries the admitted mode on the existing conversation turn.
    await drive(tester, inputCubit.sendMessage('second send after resolution'));
    final sentAfter = conversationRepository.sentMessageRequests.last;
    expect(
      sentAfter['thinking_mode'],
      'high',
      reason: 'after resolution the admitted mode is sent with the turn',
    );
  });

  testWidgets('resolved cold route carries the user explicit choice on the first send', (tester) async {
    AppPlatform.overrideIsDesktop = true;
    addTearDown(() => AppPlatform.overrideIsDesktop = null);
    addTearDown(() {
      coordinator.dispose();
      local.dispose();
      cloud.dispose();
      cubitSocket.dispose();
      unawaited(conversationRepository.dispose());
      agentRepository.dispose();
    });

    await mountCold(tester);
    expect(find.text('High'), findsOneWidget, reason: 'admitted route default resolves after snapshot');
    expect(find.textContaining('Seed Provider'), findsWidgets);

    // The user explicitly picks another declared option on the cold route.
    await drive(tester, inputCubit.selectThinkingMode(
      scope: CapabilityValueScope.message,
      thinkingMode: 'low',
    ));
    await drive(tester, inputCubit.sendMessage('explicit cold send'));
    final created = conversationRepository.createdSessionRequests.last;
    expect(created['thinking_mode'], 'low', reason: 'explicit choice is carried on the first cold send');
    final sent = conversationRepository.sentMessageRequests.last;
    expect(sent['thinking_mode'], 'low');
  });

  testWidgets('resolved cold route with no declared native default omits thinking_mode', (tester) async {
    AppPlatform.overrideIsDesktop = true;
    addTearDown(() => AppPlatform.overrideIsDesktop = null);
    addTearDown(() {
      coordinator.dispose();
      local.dispose();
      cloud.dispose();
      cubitSocket.dispose();
      unawaited(conversationRepository.dispose());
      agentRepository.dispose();
    });

    await mountCold(tester, withDefault: false);
    expect(find.text('Provider default'), findsOneWidget, reason: 'resolved no-default route stays truthful');
    expect(find.textContaining('Seed Provider'), findsWidgets);

    await drive(tester, inputCubit.sendMessage('no default send'));
    final created = conversationRepository.createdSessionRequests.last;
    expect(created.containsKey('thinking_mode'), isFalse, reason: 'a resolved no-default route omits the key');
    final sent = conversationRepository.sentMessageRequests.last;
    expect(sent['thinking_mode'], isNull);
  });

  tearDown(() {
    // Never block the runner on subscriptions created by the test's own
    // fake-async zone; close them without awaiting.
    if (!usageCubit.isClosed) unawaited(usageCubit.close());
    if (!inputCubit.isClosed) unawaited(inputCubit.close());
    if (!messagesCubit.isClosed) unawaited(messagesCubit.close());
    if (!sessionCubit.isClosed) unawaited(sessionCubit.close());
    if (!agentCubit.isClosed) unawaited(agentCubit.close());
    capabilitiesStore.dispose();
    if (getIt.isRegistered<ProviderUsageCubit>()) {
      unawaited(Future<void>.sync(() async {
        await getIt.unregister<ProviderUsageCubit>();
      }));
    }
  });
}
