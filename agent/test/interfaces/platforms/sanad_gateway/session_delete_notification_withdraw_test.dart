import 'dart:io';

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_query_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:test/test.dart';

/// 2026-12-23: deleting a conversation left its pending ask's notification on
/// every device. `buildDeleteSessionEnvelope` deleted the session and
/// broadcast `session_deleted`, but never told the notification owner, so
/// nothing withdrew the ask.
void main() {
  late Directory tempDir;
  late AgentStateDatabase state;
  late SessionManager sessions;
  late List<NotificationInstructionMessage> instructions;
  late NotificationDispatcher dispatcher;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('sanad_delete_withdraw_');
    Directory('${tempDir.path}/memories').createSync(recursive: true);
    setSanadHomeOverride(tempDir.path);
    state = AgentStateDatabase.inMemory();
    GetIt.I.registerSingleton<AgentStateDatabase>(state);
    sessions = SessionManager();
    instructions = <NotificationInstructionMessage>[];
    final legacyProfiles = ClientInstanceProfiles()
      ..register(
        clientInstanceId: '44444444-4444-4444-8444-444444444444',
        capabilities: const [],
      );
    dispatcher = NotificationDispatcher(
      sink: instructions.add,
      presence: _NoPresence(),
      profiles: legacyProfiles,
      now: () => DateTime.utc(2026, 12, 23),
      isRequestOpen: sessions.isRequestOpen,
    );
  });

  tearDown(() {
    GetIt.I.reset();
    SessionManager.resetForTesting();
    state.dispose();
    setSanadHomeOverride(null);
    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('deleting a conversation withdraws its pending ask', () {
    final sessionId = sessions.createSession('model').sessionId;
    const requestId = 'req-1';
    final askEventId = NotificationAsk.eventIdFor(sessionId, requestId);
    final now = DateTime.now().toUtc();
    sessions.saveSuspendedCheckpoint(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-$requestId',
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: 'call-$requestId',
        toolName: 'system_ask_user',
        status: 'awaiting_permission',
        toolArguments: const {},
        permissionPayload: const {},
        createdAt: now,
        updatedAt: now,
      ),
    );
    dispatcher.onAskCreated(
      ask: NotificationAsk(
        sessionId: sessionId,
        requestId: requestId,
        eventId: askEventId,
        kind: NotificationKind.permissionRequest,
        excerpt: 'shell',
      ),
    );
    instructions.clear();

    // A terminal turn state keeps the ask while its request is open.
    dispatcher.onSessionTerminal(sessionId);
    expect(instructions, isEmpty);

    final envelope =
        SessionQueryHandler(
          sessionManager: sessions,
          bridge: _EnvelopeBridge(),
          notifications: dispatcher,
        ).buildDeleteSessionEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.deleteSession,
            sessionId: sessionId,
            payload: const {'request_id': 'delete-1'},
          ),
        );

    expect(envelope, isNotNull);
    expect(sessions.getSession(sessionId), isNull);
    final withdraw = instructions.single;
    expect(withdraw.eventType, CanonicalEventTypes.notificationWithdraw);
    expect(withdraw.sessionId, sessionId);
    final notification = withdraw.payload['notification'] as Map;
    expect(notification['event_id'], askEventId);
    expect(notification['request_id'], requestId);
  });

  test(
    'deleting a conversation withdraws a stale durable ask and keeps an open one',
    () {
      final sessionId = sessions.createSession('model').sessionId;
      final now = DateTime.now().toUtc();
      for (final requestId in ['req-stale', 'req-open']) {
        sessions.saveSuspendedCheckpoint(
          SuspendedCheckpoint(
            checkpointId: 'checkpoint-$requestId',
            sessionId: sessionId,
            requestId: requestId,
            toolCallId: 'call-$requestId',
            toolName: 'system_ask_user',
            status: 'awaiting_permission',
            toolArguments: const {},
            permissionPayload: const {},
            createdAt: now,
            updatedAt: now,
          ),
        );
      }
      final openRequests = {'req-open'};
      // A restarted dispatcher remembers no ask, so only the durable asks read
      // before the deletion reach the withdrawal.
      final localInstructions = <NotificationInstructionMessage>[];
      final localDispatcher = NotificationDispatcher(
        sink: localInstructions.add,
        presence: _NoPresence(),
        profiles: ClientInstanceProfiles(),
        isRequestOpen: (_, requestId) => openRequests.contains(requestId),
      );

      final envelope =
          SessionQueryHandler(
            sessionManager: sessions,
            bridge: _EnvelopeBridge(),
            notifications: localDispatcher,
          ).buildDeleteSessionEnvelope(
            CanonicalEvent(
              type: CanonicalEventTypes.deleteSession,
              sessionId: sessionId,
              payload: const {'request_id': 'delete-2'},
            ),
          );

      expect(envelope, isNotNull);
      expect(localInstructions, hasLength(1));
      final notification =
          localInstructions.single.payload['notification'] as Map;
      expect(notification['request_id'], 'req-stale');
    },
  );

  test('a policy-capable peer conversation_opened never cancels an unseen result', () async {
    const modernClient = '11111111-1111-4111-8111-111111111111';
    final sessionId = sessions.createSession('model').sessionId;
    final profiles = ClientInstanceProfiles()
      ..register(
        clientInstanceId: modernClient,
        capabilities: const ['notification_policy_v1'],
      );
    final modernInstructions = <NotificationInstructionMessage>[];
    final modernDispatcher = NotificationDispatcher(
      sink: modernInstructions.add,
      presence: _NoPresence(),
      profiles: profiles,
      now: () => DateTime.utc(2026, 12, 23),
    );
    modernDispatcher.onResultCreated(
      result: NotificationAsk(
        sessionId: sessionId,
        requestId: 'result-modern',
        eventId: NotificationAsk.eventIdFor(sessionId, 'result-modern'),
        kind: NotificationKind.completed,
        excerpt: '',
      ),
    );
    modernInstructions.clear();
    final handler = SessionQueryHandler(
      sessionManager: sessions,
      bridge: _EnvelopeBridge(),
      notifications: modernDispatcher,
    );

    await handler.buildHistoryEnvelopeAsync(
      CanonicalEvent(
        type: CanonicalEventTypes.getSessionHistory,
        sessionId: sessionId,
        payload: const {
          'request_id': 'hist-modern',
          'limit': 1,
          'conversation_opened': true,
          'client_instance_id': modernClient,
        },
      ),
    );

    expect(modernInstructions, isEmpty);
    expect(modernDispatcher.pendingCount, 1);
  });

  test('an unknown peer conversation_opened never cancels an unseen result', () async {
    const unknownClient = '33333333-3333-4333-8333-333333333333';
    final sessionId = sessions.createSession('model').sessionId;
    final localInstructions = <NotificationInstructionMessage>[];
    final localDispatcher = NotificationDispatcher(
      sink: localInstructions.add,
      presence: _NoPresence(),
      profiles: ClientInstanceProfiles(),
      now: () => DateTime.utc(2026, 12, 23),
    );
    localDispatcher.onResultCreated(
      result: NotificationAsk(
        sessionId: sessionId,
        requestId: 'result-unknown',
        eventId: NotificationAsk.eventIdFor(sessionId, 'result-unknown'),
        kind: NotificationKind.completed,
        excerpt: '',
      ),
    );
    localInstructions.clear();
    final handler = SessionQueryHandler(
      sessionManager: sessions,
      bridge: _EnvelopeBridge(),
      notifications: localDispatcher,
    );

    await handler.buildHistoryEnvelopeAsync(
      CanonicalEvent(
        type: CanonicalEventTypes.getSessionHistory,
        sessionId: sessionId,
        payload: const {
          'request_id': 'hist-unknown',
          'limit': 1,
          'conversation_opened': true,
          'client_instance_id': unknownClient,
        },
      ),
    );

    expect(localInstructions, isEmpty);
    expect(localDispatcher.pendingCount, 1);
  });

  test('a marked history request withdraws a pending result and an unmarked one does not', () async {
    final sessionId = sessions.createSession('model').sessionId;
    final handler = SessionQueryHandler(
      sessionManager: sessions,
      bridge: _EnvelopeBridge(),
      notifications: dispatcher,
    );
    dispatcher.onResultCreated(
      result: NotificationAsk(
        sessionId: sessionId,
        requestId: 'result-1',
        eventId: NotificationAsk.eventIdFor(sessionId, 'result-1'),
        kind: NotificationKind.completed,
        excerpt: '',
      ),
    );
    instructions.clear();

    final unmarked = await handler.buildHistoryEnvelopeAsync(
      CanonicalEvent(
        type: CanonicalEventTypes.getSessionHistory,
        sessionId: sessionId,
        payload: const {'request_id': 'hist-1', 'limit': 100},
      ),
    );
    expect((unmarked['payload'] as Map)['error'], isNull);
    expect(instructions, isEmpty);

    final marked = await handler.buildHistoryEnvelopeAsync(
      CanonicalEvent(
        type: CanonicalEventTypes.getSessionHistory,
        sessionId: sessionId,
        payload: const {
          'request_id': 'hist-2',
          'limit': 1,
          'conversation_opened': true,
          'client_instance_id': '44444444-4444-4444-8444-444444444444',
        },
      ),
    );
    expect((marked['payload'] as Map)['error'], isNull);
    final withdraw = instructions.single;
    expect(withdraw.eventType, CanonicalEventTypes.notificationWithdraw);
    expect(
      (withdraw.payload['notification'] as Map)['reason'],
      'conversation_opened',
    );
  });
}

final class _NoPresence implements NotificationTargetPresence {
  @override
  bool isInstanceAttached(String clientInstanceId) => false;
}

/// Minimal bridge: returns the event envelope unchanged so the test reads the
/// same payload the local transport sends.
class _EnvelopeBridge extends SanadProtocolBridge {
  @override
  Map<String, dynamic> buildAgentEventEnvelope(CanonicalEvent canonicalEvent) {
    return {
      'event': canonicalEvent.type,
      'payload': canonicalEvent.payload,
      'session_id': canonicalEvent.sessionId,
    };
  }
}
