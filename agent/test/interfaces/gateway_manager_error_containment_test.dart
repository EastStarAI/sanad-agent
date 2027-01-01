import 'dart:async';

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/gateway_manager.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/base_platform.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

void main() {
  tearDown(() async {
    await GetIt.I.reset();
  });

  _familyEventTests();
  _seenReplyTests();

  test(
    'one command failure is contained and later commands are still handled',
    () async {
      final orchestrator = _ThrowingOrchestrator();
      GetIt.I.registerSingleton<SessionRunOrchestrator>(orchestrator);
      final platform = _RecordingPlatform();
      final gateway = GatewayManager()..registerPlatform(platform);
      addTearDown(gateway.stop);
      await gateway.start();

      platform.add(_event('session-failure-1', requestId: 'req-1'));
      platform.add(_event('session-failure-2', requestId: 'req-2'));
      await Future<void>.delayed(const Duration(milliseconds: 40));

      expect(
        orchestrator.handledSessions,
        equals(['session-failure-1', 'session-failure-2']),
      );
      expect(platform.responses, hasLength(2));
      for (final response in platform.responses) {
        expect(
          response.message.content,
          'Error: The command could not be processed.',
        );
        expect(response.isComplete, isTrue);
        expect(
          response.message.metadata?['error_code'],
          SessionTurnExecutor.turnNotAdmittedErrorCode,
          reason: 'a turn that owns nothing was never admitted',
        );
        expect(
          MessageHistoryIdentity.isDisplayOnlyFailedTurn(response.message),
          isFalse,
          reason: 'a plain final answer still ends the turn for old Clients',
        );
      }
      expect(
        platform.responses.first.requestId,
        'req-1',
        reason: 'the refusal answers the request that waited for it',
      );
    },
  );

  test('an unidentifiable failure is never reported retryable', () async {
    final orchestrator = _ThrowingOrchestrator();
    GetIt.I.registerSingleton<SessionRunOrchestrator>(orchestrator);
    final platform = _RecordingPlatform();
    final gateway = GatewayManager()..registerPlatform(platform);
    addTearDown(gateway.stop);
    await gateway.start();

    platform.add(_event('session-unidentified-failure'));
    await Future<void>.delayed(const Duration(milliseconds: 40));

    final response = platform.responses.single;
    expect(
      response.message.metadata?['error_code'],
      SessionTurnExecutor.turnFailedErrorCode,
      reason: 'without a request id nothing proves the turn was not accepted',
    );
  });

  test(
    'a command failure while the session still owns work keeps turn_failed',
    () async {
      final orchestrator = _ThrowingOrchestrator(ownsWork: true);
      GetIt.I.registerSingleton<SessionRunOrchestrator>(orchestrator);
      final platform = _RecordingPlatform();
      final gateway = GatewayManager()..registerPlatform(platform);
      addTearDown(gateway.stop);
      await gateway.start();

      platform.add(_event('session-owned-failure'));
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final response = platform.responses.single;
      expect(
        response.message.metadata?['error_code'],
        SessionTurnExecutor.turnFailedErrorCode,
        reason: 'an admitted turn may have run and must never be retried'
            ' automatically',
      );
    },
  );

  test(
    'a durably queued request is admitted, so an event failure keeps '
    'turn_failed',
    () async {
      final stateDb = AgentStateDatabase.inMemory();
      addTearDown(stateDb.dispose);
      final store = PersistedRuntimeStateRepository(stateDb.db);
      GetIt.I.registerSingleton<PersistedRuntimeStateRepository>(store);
      addTearDown(
        () => GetIt.I.unregister<PersistedRuntimeStateRepository>(),
      );
      stateDb.db.execute(
        "INSERT INTO sessions (session_id, model, created_at, updated_at) "
        "VALUES ('session-queued', 'model', '2026-01-01', '2026-01-01')",
      );
      // Accepted during a restart drain, behind compaction, or by a restored
      // queue whose claim failed: the durable row is `queued`, which the
      // session busy projection deliberately excludes.
      store.insertWorkItem(
        SessionWorkItem(
          workItemId: 'w-queued',
          sessionId: 'session-queued',
          requestId: 'req-queued',
          sequence: 1,
          state: SessionWorkState.queued,
          attempt: 0,
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        ),
      );
      final orchestrator = _ThrowingOrchestrator(useRealBusyProjection: true);
      GetIt.I.registerSingleton<SessionRunOrchestrator>(orchestrator);
      final platform = _RecordingPlatform();
      final gateway = GatewayManager()..registerPlatform(platform);
      addTearDown(gateway.stop);
      await gateway.start();

      platform.add(_event('session-queued', requestId: 'req-queued'));
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final response = platform.responses.single;
      expect(
        response.message.metadata?['error_code'],
        SessionTurnExecutor.turnFailedErrorCode,
        reason: 'recovery may still run the accepted queued request, so a'
            ' relaunch here would duplicate work',
      );
    },
  );
}

/// Card 727 (a): a real user message admitted from a Client cancels the
/// pending result escalation of that conversation; one from any other
/// family (a schedule, a sub-agent, a machine continuation) never does.
const _secondDevice = '22222222-2222-4222-8222-222222222222';

void _seenReplyTests() {
  const desktop = '11111111-1111-4111-8111-111111111111';
  const origin = OriginContext(
    platformFamily: PlatformFamily.sanadClient,
    transport: PlatformTransport.local,
    platformId: 'local-daemon',
    sessionId: 'session-seen',
    clientInstanceId: desktop,
  );

  late _SeenHarness harness;

  setUp(() {
    harness = _SeenHarness(desktop);
    GetIt.I.registerSingleton<NotificationDispatcher>(harness.dispatcher);
    harness.dispatcher.onResultCreated(
      result: const NotificationAsk(
        sessionId: 'session-seen',
        requestId: 'turn-1',
        eventId: 'evt-turn-1',
        kind: NotificationKind.completed,
        excerpt: 'done',
      ),
      origin: origin,
    );
  });

  tearDown(() async {
    await GetIt.I.unregister<NotificationDispatcher>();
  });

  Future<void> sendFrom(PlatformFamily family, {String? clientInstanceId}) async {
    final orchestrator = _RecordingOrchestrator();
    GetIt.I.registerSingleton<SessionRunOrchestrator>(orchestrator);
    addTearDown(() async {
      await GetIt.I.unregister<SessionRunOrchestrator>();
    });
    final platform = _RecordingPlatform(family: family);
    final gateway = GatewayManager()..registerPlatform(platform);
    addTearDown(gateway.stop);
    await gateway.start();
    platform.add(
      _event(
        'session-seen',
        requestId: 'req-seen',
        clientInstanceId: clientInstanceId,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(orchestrator.handledSessions, ['session-seen']);
  }

  test('a Client user message cancels the result timer and withdraws', () async {
    expect(harness.timers.started, hasLength(1));

    await sendFrom(PlatformFamily.sanadClient, clientInstanceId: desktop);

    expect(harness.timers.started.single.cancelled, isTrue);
    expect(harness.dispatcher.pendingCount, 0);
    expect(
      harness.withdrawals.where(
        (w) => w.eventType == 'notification.withdraw',
      ),
      hasLength(1),
    );
  });

  test('a policy-capable Client user message withdraws the old reply and nothing rings later', () async {
    final modern = _SeenHarness(desktop, policyCapable: true);
    await GetIt.I.unregister<NotificationDispatcher>();
    GetIt.I.registerSingleton<NotificationDispatcher>(modern.dispatcher);
    modern.dispatcher.onDeviceUsed(desktop);
    modern.dispatcher.onResultCreated(
      result: const NotificationAsk(
        sessionId: 'session-seen',
        requestId: 'turn-1',
        eventId: 'evt-turn-1',
        kind: NotificationKind.completed,
        excerpt: 'done',
      ),
      origin: origin,
    );
    modern.answerVisibility(desktop);
    modern.dispatcher.onAskCreated(
      ask: const NotificationAsk(
        sessionId: 'session-seen',
        requestId: 'ask-1',
        eventId: 'evt-ask-1',
        kind: NotificationKind.permissionRequest,
        excerpt: 'shell_execute: git status',
      ),
      origin: origin,
    );
    modern.answerVisibility(desktop);
    expect(modern.dispatches, hasLength(2));
    expect(modern.escalationTimers, hasLength(2));

    await sendFrom(PlatformFamily.sanadClient, clientInstanceId: desktop);

    expect(modern.escalationTimers.first.cancelled, isTrue);
    expect(
      modern.escalationTimers.last.cancelled,
      isFalse,
      reason: 'an open question keeps its notification',
    );
    expect(modern.dispatcher.pendingCount, 1);
    expect(modern.withdrawals, hasLength(1));
    modern.timers.fireAll();
    expect(
      modern.dispatches.where(
        (dispatch) =>
            (dispatch.payload['notification'] as Map)['event_id'] ==
            'evt-turn-1',
      ),
      hasLength(1),
      reason: 'the withdrawn reply never rings again',
    );
  });

  test('an unlearned Sanad Client user message still withdraws the old reply', () async {
    final unknown = _SeenHarness(desktop, registerProfile: false);
    await GetIt.I.unregister<NotificationDispatcher>();
    GetIt.I.registerSingleton<NotificationDispatcher>(unknown.dispatcher);
    unknown.dispatcher.onResultCreated(
      result: const NotificationAsk(
        sessionId: 'session-seen',
        requestId: 'turn-1',
        eventId: 'evt-turn-1',
        kind: NotificationKind.completed,
        excerpt: 'done',
      ),
      origin: origin,
    );
    expect(unknown.dispatches, hasLength(1));

    await sendFrom(PlatformFamily.sanadClient, clientInstanceId: desktop);

    expect(unknown.dispatcher.pendingCount, 0);
    expect(unknown.withdrawals, hasLength(1));
  });

  test('a scheduled turn never withdraws a pending result', () async {
    await sendFrom(PlatformFamily('schedule'));

    expect(harness.timers.started.single.cancelled, isFalse);
    expect(harness.dispatcher.pendingCount, 1);
    expect(harness.withdrawals, isEmpty);
    harness.timers.fireAll();
    expect(harness.dispatches, hasLength(2));
  });

  test('a non-Client message leaves the result to escalate', () async {
    await sendFrom(PlatformFamily.cli);

    expect(harness.timers.started.single.cancelled, isFalse);
    expect(harness.dispatcher.pendingCount, 1);
    expect(harness.withdrawals, isEmpty);
    harness.timers.fireAll();
    expect(harness.dispatches, hasLength(2));
  });
}

final class _SeenTimer implements NotificationTimer {
  _SeenTimer(this.delay, this.onFire);
  final Duration delay;
  final void Function() onFire;
  bool cancelled = false;
  bool fired = false;
  @override
  void cancel() => cancelled = true;
}

final class _SeenTimers {
  final List<_SeenTimer> started = [];
  NotificationTimer create(Duration delay, void Function() onFire) {
    final timer = _SeenTimer(delay, onFire);
    started.add(timer);
    return timer;
  }

  void fireAll() {
    for (final timer in List<_SeenTimer>.from(started)) {
      if (timer.cancelled || timer.fired) continue;
      timer.fired = true;
      timer.onFire();
    }
  }
}

final class _SeenPresence implements NotificationTargetPresence {
  _SeenPresence(this.attached);
  final String attached;
  @override
  bool isInstanceAttached(String clientInstanceId) =>
      clientInstanceId.toLowerCase() == attached;
}

final class _SeenHarness {
  _SeenHarness(
    String desktop, {
    bool policyCapable = false,
    bool registerProfile = true,
  }) {
    if (registerProfile) {
      profiles.register(
        clientInstanceId: desktop,
        capabilities: policyCapable ? const ['notification_policy_v1'] : const [],
      );
      profiles.register(clientInstanceId: _secondDevice);
    }
    dispatcher = NotificationDispatcher(
      sink: instructions.add,
      presence: _SeenPresence(desktop),
      profiles: profiles,
      timerFactory: timers.create,
      now: () => DateTime.utc(2026, 11, 13, 10),
    );
  }

  final ClientInstanceProfiles profiles = ClientInstanceProfiles();
  final List<NotificationInstructionMessage> instructions = [];
  final _SeenTimers timers = _SeenTimers();
  late final NotificationDispatcher dispatcher;

  List<_SeenTimer> get escalationTimers => timers.started
      .where((timer) => timer.delay == const Duration(seconds: 90))
      .toList(growable: false);

  void answerVisibility(String clientId) {
    final check = instructions.lastWhere(
      (item) => item.eventType == 'notification.visibility_check',
    );
    dispatcher.onVisibilityAnswer(
      queryId: check.payload['query_id']!.toString(),
      clientInstanceId: clientId,
      seen: false,
    );
  }

  List<NotificationInstructionMessage> get dispatches => instructions
      .where((i) => i.eventType == 'notification.dispatch')
      .toList(growable: false);
  List<NotificationInstructionMessage> get withdrawals => instructions
      .where((i) => i.eventType == 'notification.withdraw')
      .toList(growable: false);
}

final class _RecordingOrchestrator extends SessionRunOrchestrator {
  final List<String> handledSessions = [];
  @override
  Future<void> handleEvent(GatewayEvent event) async {
    handledSessions.add(event.sessionId);
  }
}

// Plan 83 live D2: a family event must reach every Sanad client platform.
void _familyEventTests() {
  test('publishFamilyEvent reaches every Sanad client platform', () async {
    final local = _RecordingPlatform();
    final cloud = _RecordingPlatform(
      id: 'cloud-platform',
      transport: PlatformTransport.cloud,
    );
    final gateway = GatewayManager()
      ..registerPlatform(local)
      ..registerPlatform(cloud);
    gateway.publishFamilyEvent(
      CanonicalEvent(
        type: CanonicalEventTypes.workspacePolicyChanged,
        payload: const {'workspace_id': 'ws-1', 'policy': {}},
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    for (final platform in [local, cloud]) {
      final response = platform.responses.single;
      expect(response.delivery.scope, DeliveryScope.platformFamily);
      expect(
        response.message.metadata?['canonical_event_type'],
        CanonicalEventTypes.workspacePolicyChanged,
      );
    }
  });
}

GatewayEvent _event(
  String sessionId, {
  String? requestId,
  String? clientInstanceId,
}) {
  return GatewayEvent(
    sessionId: sessionId,
    platformId: 'recording-platform',
    message: Message(role: MessageRole.user, content: 'run'),
    metadata: {
      if (requestId != null) 'payload': {'request_id': requestId},
      'client_instance_id': ?clientInstanceId,
    },
  );
}

class _ThrowingOrchestrator extends SessionRunOrchestrator {
  _ThrowingOrchestrator({
    this.ownsWork = false,
    this.useRealBusyProjection = false,
  });

  final bool ownsWork;
  final bool useRealBusyProjection;
  final List<String> handledSessions = [];

  @override
  bool isSessionBusy(String sessionId) =>
      useRealBusyProjection ? super.isSessionBusy(sessionId) : ownsWork;

  @override
  Future<void> handleEvent(GatewayEvent event) async {
    handledSessions.add(event.sessionId);
    throw StateError('command failure');
  }
}

class _RecordingPlatform extends BasePlatform {
  _RecordingPlatform({
    this.id = 'recording-platform',
    this.transport = PlatformTransport.local,
    this.family = PlatformFamily.sanadClient,
  });

  final String id;
  final PlatformTransport transport;
  final PlatformFamily family;
  final StreamController<GatewayEvent> _events =
      StreamController<GatewayEvent>();
  final List<GatewayResponse> responses = [];

  void add(GatewayEvent event) => _events.add(event);

  @override
  PlatformDescriptor get descriptor => PlatformDescriptor(
    platformFamily: family,
    transport: transport,
    platformInstanceId: id,
  );

  @override
  Stream<GatewayEvent> get eventStream => _events.stream;

  @override
  String get platformId => id;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> sendResponse(GatewayResponse response) async {
    responses.add(response);
  }

  @override
  Future<void> dispose() => _events.close();
}
