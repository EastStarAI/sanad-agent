import 'dart:async';
import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_payload.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/support/session_notification_preference.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/elicitation_notification_identity.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';

const _sessionId = 'session-1';
const _instance = '11111111-1111-4111-8111-111111111111';

final class _Presence implements NotificationTargetPresence {
  _Presence(this.attached);

  final Set<String> attached;

  @override
  bool isInstanceAttached(String clientInstanceId) =>
      attached.contains(clientInstanceId.toLowerCase());
}

final class _Harness {
  _Harness({Set<String>? attached, bool withNotifications = true}) {
    profiles.register(clientInstanceId: _instance);
    final dispatcher = withNotifications
        ? NotificationDispatcher(
            sink: instructions.add,
            presence: _Presence(attached ?? {_instance}),
            profiles: profiles,
            sessionTitle: (sessionId) => 'Fix the build',
          )
        : null;
    this.dispatcher = dispatcher;
    bridge = PlatformRuntimeBridge(notifications: dispatcher);
  }

  final List<NotificationInstructionMessage> instructions = [];
  final ClientInstanceProfiles profiles = ClientInstanceProfiles();
  final List<GatewayResponse> responses = [];
  late final NotificationDispatcher? dispatcher;
  late final PlatformRuntimeBridge bridge;

  void registerOrigin({PlatformFamily family = PlatformFamily.sanadClient}) {
    bridge
      ..registerSessionOrigin(
        _sessionId,
        OriginContext(
          platformFamily: family,
          transport: family == PlatformFamily.cli
              ? PlatformTransport.cli
              : PlatformTransport.local,
          platformId: 'local-daemon',
          sessionId: _sessionId,
          clientInstanceId: _instance,
        ),
      )
      ..attachResponseSink(responses.add);
  }

  List<Map<String, dynamic>> get dispatches => [
    for (final instruction in instructions)
      if (instruction.eventType == CanonicalEventTypes.notificationDispatch)
        instruction.payload[NotificationWire.payloadKey]
            as Map<String, dynamic>,
  ];

  List<Map<String, dynamic>> get withdrawals => [
    for (final instruction in instructions)
      if (instruction.eventType == CanonicalEventTypes.notificationWithdraw)
        instruction.payload[NotificationWire.payloadKey]
            as Map<String, dynamic>,
  ];

  Future<Map<String, dynamic>> ask({
    Map<String, dynamic> payload = const {
      'request_id': 'permission-1',
      'tool_name': 'shell_execute',
      'tool_input': {'command': 'git status'},
    },
  }) => bridge.requestToolPermission(sessionId: _sessionId, payload: payload);

  void respond({
    String requestId = 'permission-1',
    Map<String, dynamic> decision = const {'allowed': true},
  }) {
    expect(
      bridge.handleProtocolEvent(
        CanonicalEvent(
          type: CanonicalEventTypes.toolPermissionResponse,
          sessionId: _sessionId,
          payload: {
            'session_id': _sessionId,
            'request_id': requestId,
            ...decision,
          },
        ),
      ),
      isTrue,
    );
  }
}

final class _NoopTimer implements NotificationTimer {
  @override
  void cancel() {}
}

final class _FailingCheckpointStore extends SuspendedCheckpointStore {
  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {
    throw StateError('disk full');
  }
}

void main() {
  group('bridge to notification dispatcher', () {
    test(
      'a permission ask dispatches to the origin and withdraws on resolve',
      () async {
        final harness = _Harness()..registerOrigin();
        final pending = harness.ask();
        await Future<void>.delayed(Duration.zero);

        expect(harness.dispatches, hasLength(1));
        final dispatched = harness.dispatches.single;
        expect(dispatched['step'], 'origin');
        expect(dispatched['kind'], 'permission_request');
        expect(dispatched['title'], 'Fix the build');
        expect(dispatched['body'], contains('git status'));
        expect((dispatched['target'] as Map)['client_instance_id'], _instance);

        harness.respond();
        await pending;

        expect(harness.withdrawals, hasLength(1));
        expect(harness.withdrawals.single['reason'], 'resolved');
        // The ask's canonical event id is preserved as the notification identity.
        final requestEvent = harness.responses.firstWhere(
          (response) =>
              response.message.metadata?['canonical_event_type'] ==
              CanonicalEventTypes.toolPermissionRequest,
        );
        expect(dispatched['event_id'], requestEvent.eventId);
      },
    );

    test('an ask-user payload is a user question, not a permission', () async {
      final harness = _Harness()..registerOrigin();
      final pending = harness.ask(
        payload: const {
          'request_id': 'ask-1',
          'tool_name': 'system_ask_user',
          'questions': [
            {
              'question': 'Which database should I target?',
              'options': ['local', 'staging', 'production'],
            },
          ],
        },
      );
      await Future<void>.delayed(Duration.zero);

      final dispatched = harness.dispatches.single;
      expect(dispatched['kind'], 'user_question');
      expect(
        dispatched['body'],
        'Answer requested: Which database should I target?',
      );
      expect(
        (dispatched['actions'] as List).map((action) => (action as Map)['id']),
        ['answer', 'open'],
      );

      harness.respond(requestId: 'ask-1', decision: const {'answer': 'local'});
      await pending;
    });

    test(
      'a secret request is a user-input ask and never quotes field names',
      () async {
        final harness = _Harness()..registerOrigin();
        final pending = harness.ask(
          payload: const {
            'request_id': 'secret-1',
            'tool_name': 'system_request_secret',
            'reason': 'A deployment token is required to continue.',
            'fields': [
              {'name': 'DEPLOY_TOKEN', 'label': 'Deployment token'},
            ],
          },
        );
        await Future<void>.delayed(Duration.zero);

        final dispatched = harness.dispatches.single;
        expect(dispatched['kind'], 'user_question');
        expect(
          dispatched['body'],
          'Answer requested: A deployment token is required to continue.',
        );
        expect(dispatched.toString(), isNot(contains('DEPLOY_TOKEN')));

        // The form itself stays open: a secret decision needs values this test
        // never supplies, and an open suspension is the real state after an ask.
        unawaited(pending);
      },
    );

    test('a report carries the authenticated origin platform into the profile', () {
      final harness = _Harness();
      expect(harness.profiles.platformFor(_instance), ClientDevicePlatform.unknown);

      expect(
        harness.bridge.handleProtocolEvent(
          CanonicalEvent(
            type: CanonicalEventTypes.notificationDeviceUsed,
            payload: const {
              'client_instance_id': _instance,
              'client_kind': 'mobile',
              'platform_family': 'ios',
            },
          ),
        ),
        isTrue,
      );

      expect(harness.profiles.platformFor(_instance), ClientDevicePlatform.phone);
    });

    test('a CLI-originated ask fans out immediately with no timer', () async {
      final harness = _Harness()..registerOrigin(family: PlatformFamily.cli);
      final pending = harness.ask();
      await Future<void>.delayed(Duration.zero);

      expect(harness.dispatches.single['step'], 'immediate');
      expect((harness.dispatches.single['target'] as Map)['scope'], 'account');
      expect(
        harness.dispatcher!.isEscalationArmed(
          sessionId: _sessionId,
          requestId: 'permission-1',
        ),
        isFalse,
      );

      harness.respond();
      await pending;
    });

    test('a late second response never withdraws twice', () async {
      final harness = _Harness()..registerOrigin();
      final pending = harness.ask();
      await Future<void>.delayed(Duration.zero);

      harness.respond();
      await pending;
      harness.respond();

      expect(harness.withdrawals, hasLength(1));
    });
  });

  group('bridge without a notification owner', () {
    test(
      'a suspension is delivered with no instruction and no throw',
      () async {
        final harness = _Harness(withNotifications: false)..registerOrigin();
        final pending = harness.ask();
        await Future<void>.delayed(Duration.zero);

        expect(harness.instructions, isEmpty);
        expect(harness.responses, isNotEmpty);

        harness.respond();
        await pending;
        expect(harness.instructions, isEmpty);
      },
    );
  });

  group('resolution emission failure', () {
    test(
      'a failed resolution emit still withdraws and disarms the timer',
      () async {
        final instructions = <NotificationInstructionMessage>[];
        final dispatcher = NotificationDispatcher(
          sink: instructions.add,
          presence: _Presence({_instance}),
          profiles: ClientInstanceProfiles()
            ..register(clientInstanceId: _instance),
          sessionTitle: (sessionId) => 'Fix the build',
        );
        final bridge = PlatformRuntimeBridge(notifications: dispatcher);
        var emits = 0;
        bridge
          ..registerSessionOrigin(
            _sessionId,
            OriginContext(
              platformFamily: PlatformFamily.sanadClient,
              transport: PlatformTransport.local,
              platformId: 'local-daemon',
              sessionId: _sessionId,
              clientInstanceId: _instance,
            ),
          )
          ..attachResponseSink((_) {
            emits += 1;
            if (emits > 1) throw StateError('transport down');
          });

        final pending = bridge.requestToolPermission(
          sessionId: _sessionId,
          payload: const {
            'request_id': 'permission-1',
            'tool_name': 'shell_execute',
            'tool_input': {'command': 'git status'},
          },
        );
        await Future<void>.delayed(Duration.zero);
        expect(
          dispatcher.isEscalationArmed(
            sessionId: _sessionId,
            requestId: 'permission-1',
          ),
          isTrue,
        );

        bridge.handleProtocolEvent(
          CanonicalEvent(
            type: CanonicalEventTypes.toolPermissionResponse,
            sessionId: _sessionId,
            payload: const {
              'session_id': _sessionId,
              'request_id': 'permission-1',
              'allowed': true,
            },
          ),
        );
        await expectLater(pending, throwsA(isA<StateError>()));

        final withdrawals = instructions
            .where(
              (i) => i.eventType == CanonicalEventTypes.notificationWithdraw,
            )
            .toList();
        expect(withdrawals, hasLength(1));
        expect(
          dispatcher.isEscalationArmed(
            sessionId: _sessionId,
            requestId: 'permission-1',
          ),
          isFalse,
          reason: 'an answered ask must never escalate after the answer',
        );
      },
    );
  });

  group('elicitation notification identity', () {
    late Directory tempDir;
    late SessionManager sessions;
    late SuspendedCheckpointStore checkpoints;
    late List<NotificationInstructionMessage> instructions;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('elicitation-identity-');
      setSanadHomeOverride(tempDir.path);
      await getIt.reset();
      SessionManager.resetForTesting();
      getIt.allowReassignment = true;
      sessions = SessionManager();
      getIt.registerSingleton<SessionManager>(sessions);
      checkpoints = SuspendedCheckpointStore(sessionManager: sessions);
      getIt.registerSingleton<SuspendedCheckpointStore>(checkpoints);
      instructions = [];
    });

    tearDown(() async {
      await getIt.reset();
      SessionManager.resetForTesting();
      setSanadHomeOverride(null);
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    NotificationDispatcher emptyDispatcher() => NotificationDispatcher(
      sink: instructions.add,
      presence: _Presence({_instance}),
      profiles: ClientInstanceProfiles(),
      sessionTitle: (sessionId) => 'Fix the build',
      timerFactory: (delay, onFire) => _NoopTimer(),
    );

    void registerOrigin(PlatformRuntimeBridge bridge) {
      bridge
        ..registerSessionOrigin(
          _sessionId,
          OriginContext(
            platformFamily: PlatformFamily.sanadClient,
            transport: PlatformTransport.local,
            platformId: 'local-daemon',
            sessionId: _sessionId,
            clientInstanceId: _instance,
          ),
        )
        ..attachResponseSink((_) {});
    }

    Map<String, dynamic> elicitationPayload({required String requestId}) => {
      'tool_name': McpElicitation.toolName,
      'request_id': requestId,
      'elicitation': {
        'server_name': 'gmail',
        'message': 'Send the prepared email?',
        'fields': <dynamic>[],
      },
    };

    test(
      'the real producer stores only the withdrawal identity and deletes it when the ask ends',
      () async {
        final bridge = PlatformRuntimeBridge(
          notifications: emptyDispatcher(),
          checkpointStore: checkpoints,
        );
        registerOrigin(bridge);

        final pending = bridge.requestElicitationPermission(
          sessionId: _sessionId,
          payload: elicitationPayload(requestId: 'elicit-durable'),
        );
        await Future<void>.delayed(Duration.zero);

        final stored = sessions.getSuspendedCheckpointByRequestId(
          'elicit-durable',
        );
        expect(stored, isNotNull);
        expect(stored!.status, SuspendedCheckpoint.notificationPendingStatus);
        expect(stored.toolArguments, isEmpty);
        expect(stored.permissionPayload.keys, isNot(contains('elicitation')));
        expect(
          stored.permissionPayload.toString(),
          isNot(contains('Send the prepared email')),
          reason: 'only the withdrawal identity is durable, never the form',
        );
        expect(await checkpoints.listRecoverable(), isEmpty);
        expect(await checkpoints.listAwaitingPermission(), isEmpty);

        final outcome = await bridge.handlePermissionResponse(
          CanonicalEvent(
            type: CanonicalEventTypes.toolPermissionResponse,
            sessionId: _sessionId,
            payload: const {
              'session_id': _sessionId,
              'request_id': 'elicit-durable',
              'elicitation_action': 'cancel',
            },
          ),
        );
        expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
        await pending;

        expect(
          sessions.getSuspendedCheckpointByRequestId('elicit-durable'),
          isNull,
          reason: 'the identity ends with the ask',
        );
      },
    );

    test(
      'muting a live elicitation withdraws to the account and leaves the ask open',
      () async {
        final dispatcher = emptyDispatcher();
        final before = PlatformRuntimeBridge(
          notifications: dispatcher,
          checkpointStore: checkpoints,
        );
        registerOrigin(before);
        final pending = before.requestElicitationPermission(
          sessionId: _sessionId,
          payload: elicitationPayload(requestId: 'elicit-restart'),
        );
        await Future<void>.delayed(Duration.zero);
        expect(
          sessions.getSuspendedCheckpointByRequestId('elicit-restart'),
          isNotNull,
        );

        // Without the live waiter, the stored identity is not answerable.
        final afterRestart = PlatformRuntimeBridge(
          checkpointStore: checkpoints,
        );
        expect(
          afterRestart.pendingPermissionRequestIdsForSession(_sessionId),
          isEmpty,
        );
        final refusal = await afterRestart.handlePermissionResponse(
          CanonicalEvent(
            type: CanonicalEventTypes.toolPermissionResponse,
            sessionId: _sessionId,
            payload: const {
              'session_id': _sessionId,
              'request_id': 'elicit-restart',
              'elicitation_action': 'accept',
            },
          ),
        );
        expect(refusal.isSuccess, isFalse);
        expect(refusal.errorCode, 'ALREADY_RESOLVED');

        applySessionNotificationPreference(
          sessionManager: sessions,
          notifications: dispatcher,
          sessionId: _sessionId,
          enabled: false,
        );

        final withdrawals = instructions
            .where(
              (instruction) =>
                  instruction.eventType ==
                  CanonicalEventTypes.notificationWithdraw,
            )
            .toList(growable: false);
        expect(withdrawals, hasLength(1));
        final withdrawn =
            withdrawals.single.payload[NotificationWire.payloadKey]
                as Map<String, dynamic>;
        expect(
          withdrawn['event_id'],
          NotificationAsk.eventIdFor(_sessionId, 'elicit-restart'),
        );
        expect(withdrawn['reason'], 'notifications_disabled');

        expect(withdrawn['target'], {'scope': 'account'});
        expect(before.pendingPermissionRequestIdsForSession(_sessionId), [
          'elicit-restart',
        ]);
        await before.cancelPendingElicitationPermissions(sessionId: _sessionId);
        await pending;
      },
    );

    SuspendedCheckpoint notificationCheckpoint(String requestId) {
      final now = DateTime.utc(2026, 1, 1);
      return SuspendedCheckpoint(
        checkpointId: 'notification-$requestId',
        sessionId: _sessionId,
        requestId: requestId,
        toolCallId: 'tool-$requestId',
        toolName: McpElicitation.toolName,
        status: SuspendedCheckpoint.notificationPendingStatus,
        toolArguments: const <String, dynamic>{},
        permissionPayload: {
          'request_id': requestId,
          'session_id': _sessionId,
          'tool_name': McpElicitation.toolName,
        },
        createdAt: now,
        updatedAt: now,
      );
    }

    test(
      'a failed identity store keeps the ask usable and dispatches nothing',
      () async {
        final bridge = PlatformRuntimeBridge(
          notifications: emptyDispatcher(),
          checkpointStore: _FailingCheckpointStore(),
        );
        registerOrigin(bridge);

        final pending = bridge.requestElicitationPermission(
          sessionId: _sessionId,
          payload: elicitationPayload(requestId: 'elicit-failing'),
        );
        final outcome = await bridge.handlePermissionResponse(
          CanonicalEvent(
            type: CanonicalEventTypes.toolPermissionResponse,
            sessionId: _sessionId,
            payload: const {
              'session_id': _sessionId,
              'request_id': 'elicit-failing',
              'elicitation_action': 'cancel',
            },
          ),
        );
        expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
        await pending;

        expect(
          instructions.where(
            (instruction) =>
                instruction.eventType == CanonicalEventTypes.notificationDispatch,
          ),
          isEmpty,
          reason: 'an untracked notification is never sent',
        );
      },
    );

    test('deleting a session deletes its notification identity', () async {
      sessions.saveSuspendedCheckpoint(notificationCheckpoint('elicit-deleted'));

      sessions.deleteSession(_sessionId);

      expect(
        sessions.getSuspendedCheckpointByRequestId('elicit-deleted'),
        isNull,
      );
    });

    test(
      'a start deletes a leftover identity without sending, and a second start sends nothing',
      () async {
        sessions.saveSuspendedCheckpoint(
          notificationCheckpoint('elicit-leftover'),
        );
        final waiting = notificationCheckpoint(
          'real-wait',
        ).copyWith(toolName: 'system_ask_user', status: 'awaiting_permission');
        sessions.saveSuspendedCheckpoint(waiting);

        await discardNotificationLeftovers(store: checkpoints);

        expect(
          instructions,
          isEmpty,
          reason: 'the owner removes the old notification by hand',
        );
        expect(
          sessions.getSuspendedCheckpointByRequestId('elicit-leftover'),
          isNull,
        );

        await discardNotificationLeftovers(store: checkpoints);
        expect(instructions, isEmpty);
        expect(
          (await checkpoints.listAwaitingPermission()).single.requestId,
          waiting.requestId,
        );
      },
    );

    test(
      'a failed session delete keeps the session, checkpoint, and attachment bytes',
      () async {
        sessions.db.saveSession(
          SessionState(
            sessionId: _sessionId,
            model: 'deepseek-v4.1-flash',
            titleStatus: SessionTitleStatus.pending,
            createdAt: DateTime.utc(2026, 1, 1),
            updatedAt: DateTime.utc(2026, 1, 1),
          ),
        );
        sessions.db.state.db.execute(
          'CREATE TRIGGER refuse_session_delete BEFORE DELETE ON sessions '
          "BEGIN SELECT RAISE(ABORT, 'refused'); END;",
        );

        void expectFailedDeleteKeepsBoth() {
          expect(() => sessions.deleteSession(_sessionId), throwsA(anything));
          expect(sessions.getSessionRecord(_sessionId), isNotNull);
          expect(
            sessions.getSuspendedCheckpointByRequestId('elicit-kept'),
            isNotNull,
          );
        }

        sessions.saveSuspendedCheckpoint(notificationCheckpoint('elicit-kept'));
        expectFailedDeleteKeepsBoth();

        // Fail at COMMIT in the attachment branch, after the DELETE succeeds.
        final db = sessions.db.state.db;
        db.execute('DROP TRIGGER refuse_session_delete');
        db.execute('''
          CREATE TABLE deferred_reference (
            session_id TEXT REFERENCES sessions(session_id)
              DEFERRABLE INITIALLY DEFERRED
          );
        ''');
        db.execute('INSERT INTO deferred_reference VALUES (?)', [_sessionId]);
        final store = AttachmentStore(
          sessions.db.state,
          stateHome: tempDir.path,
        );
        getIt.registerSingleton<AttachmentStore>(store);
        final upload = await store.create(fileName: 'owned.txt');
        await store.write(upload, 'owned'.codeUnits);
        final attachment = await store.commit(
          upload,
          sessionId: _sessionId,
          admissionId: 'admission',
        );
        final file = File(store.resolveAttachmentPath(attachment)!);
        expectFailedDeleteKeepsBoth();
        expect(file.readAsStringSync(), 'owned');

        db.execute('DROP TABLE deferred_reference');
        sessions.deleteSession(_sessionId);
        expect(file.existsSync(), isFalse);
        expect(
          sessions.getSuspendedCheckpointByRequestId('elicit-kept'),
          isNull,
        );
      },
    );
  });
}
