import 'dart:async';

import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/client_instance_profiles.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/notifications/notification_payload.dart';
import 'package:sanad_agent/interfaces/notifications/notification_presence.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/background_card_answer_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';
import 'package:test/test.dart';

/// Plan 252f, finding 3: a card preserved across a restart is answered through
/// the background-owned claim when its call moved, the call is resumed exactly
/// once, and the durable record is superseded afterwards.
void main() {
  const sessionId = 'session-bg-answer';
  const toolCallId = 'call-bg-answer';
  const requestId = 'req-bg-answer';
  const taskId = 'task-bg-answer';

  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late SessionManager sessionManager;
  late SuspendedCheckpointStore checkpoints;
  late _RecordingResumeService resume;
  late PlatformRuntimeBridge bridge;
  late List<GatewayResponse> responses;
  late NotificationDispatcher dispatcher;
  late List<NotificationInstructionMessage> instructions;

  setUp(() async {
    await getIt.reset();
    getIt.allowReassignment = true;
    SessionManager.resetForTesting();
    state = AgentStateDatabase.inMemory();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('$sessionId', 'model-a', '2026-12-23', '2026-12-23')
    ''');
    sessionManager = SessionManager();
    getIt.registerSingleton<SessionManager>(sessionManager);
    checkpoints = SuspendedCheckpointStore(sessionManager: sessionManager);
    getIt.registerSingleton<SuspendedCheckpointStore>(checkpoints);
    resume = _RecordingResumeService(checkpoints);
    getIt.registerSingleton<SuspendedResumeService>(resume);
    instructions = [];
    dispatcher = NotificationDispatcher(
      sink: instructions.add,
      presence: _NoPresence(),
      profiles: ClientInstanceProfiles(),
      isRequestOpen: sessionManager.isRequestOpen,
    );
    bridge = PlatformRuntimeBridge(
      notifications: dispatcher,
      backgroundCardAnswers: BackgroundCardAnswerCoordinator(
        repository: () => persisted.backgroundTasks,
      ),
    );
    responses = [];
    bridge.attachResponseSink(responses.add);
    bridge.registerSessionHandlers(
      sessionId,
      responseEmitter: (response) async => responses.add(response),
    );
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
    state.dispose();
  });

  Future<void> saveCard({
    String toolName = 'shell_execute',
    Map<String, dynamic> permissionPayload = const {},
    BackgroundToolTaskStatus status = BackgroundToolTaskStatus.awaitingUser,
  }) async {
    final now = DateTime.now().toUtc();
    await checkpoints.save(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-$requestId',
        sessionId: sessionId,
        requestId: requestId,
        toolCallId: toolCallId,
        toolName: toolName,
        status: 'awaiting_permission',
        toolArguments: const {'command': 'printf real-output'},
        permissionPayload: {
          'request_id': requestId,
          'tool_name': toolName,
          'tool_call_id': toolCallId,
          ...permissionPayload,
        },
        createdAt: now,
        updatedAt: now,
      ),
    );
    persisted.backgroundTasks.insertTask(
      BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: sessionId,
        toolCallId: toolCallId,
        toolName: toolName,
        runId: 'run-bg-answer',
        generation: 1,
        status: status,
        movedAt: now,
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  CanonicalEvent answer(Map<String, dynamic> body) => CanonicalEvent(
    type: CanonicalEventTypes.toolPermissionResponse,
    sessionId: sessionId,
    payload: {
      'request_id': requestId,
      'session_id': sessionId,
      ...body,
      CommandAuthority.payloadKey: CommandAuthority.owner.value,
    },
  );

  Iterable<Map<String, dynamic>> resolutions() => responses
      .where(
        (response) =>
            response.message.metadata?['canonical_event_type'] ==
            CanonicalEventTypes.toolPermissionResolved,
      )
      .map(
        (response) => Map<String, dynamic>.from(
          response.message.metadata?['canonical_payload'] as Map? ?? const {},
        ),
      );

  /// Lets the unawaited resume finish its settlement and resolution emit.
  Future<void> pumpUntil(bool Function() condition) async {
    for (var turn = 0; turn < 100 && !condition(); turn++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  List<NotificationInstructionMessage> withdrawals() => instructions
      .where((message) => message.eventType == 'notification.withdraw')
      .toList(growable: false);

  Map<String, dynamic> notificationOf(
    NotificationInstructionMessage message,
  ) => message.payload[NotificationWire.payloadKey] as Map<String, dynamic>;

  test('an allowed answer resumes through the background owner once', () async {
    await saveCard();
    // A restarted dispatcher has no live entry, and a terminal turn state
    // cannot withdraw the restored open request.
    dispatcher.onSessionTerminal(sessionId);
    expect(withdrawals(), isEmpty);

    final outcome = await bridge.handlePermissionResponse(
      answer({'allowed': true, 'decision': 'allow', 'scope': 'once'}),
    );

    expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
    // The settlement runs after the claim acknowledgement, so the unawaited
    // resume is given turns to finish.
    await pumpUntil(
      () => resolutions().isNotEmpty && withdrawals().isNotEmpty,
    );
    expect(resume.backgroundCalls, 1);
    expect(resume.foregroundCalls, 0);
    expect(resume.decisions.single['allowed'], isTrue);
    expect(
      persisted.backgroundTasks.findTask(taskId),
      isNull,
      reason: 'the answered card leaves no record behind',
    );
    expect(
      resolutions().map((payload) => payload['outcome']),
      contains('resolved'),
    );
    expect(withdrawals(), hasLength(1));
    final withdrawn = notificationOf(withdrawals().single);
    expect(withdrawn['request_id'], requestId);
    expect(withdrawn['reason'], NotificationWithdrawReason.resolved);
    dispatcher.onSessionTerminal(sessionId);
    expect(withdrawals(), hasLength(1));
  });

  test('cancelling a restored waiting card withdraws its notification once', () async {
    await saveCard(
      toolName: 'system_ask_user',
      permissionPayload: {
        'questions': [
          {'question': 'Which file?'},
        ],
      },
    );
    final registry = ToolBackgroundRegistry(
      repository: persisted.backgroundTasks,
      onRequestEnded: (sessionId, requestId, toolName) {
        dispatcher.onAskResolved(
          sessionId: sessionId,
          requestId: requestId,
          kind: PendingPermissionEntry.notificationKindForToolName(toolName),
          reason: NotificationWithdrawReason.resolved,
        );
      },
    );
    dispatcher.onSessionTerminal(sessionId);
    expect(withdrawals(), isEmpty);

    expect(await registry.cancelToolCall(sessionId, toolCallId), isTrue);
    expect(await registry.cancelToolCall(sessionId, toolCallId), isFalse);

    expect(withdrawals(), hasLength(1));
    final withdrawn = notificationOf(withdrawals().single);
    expect(withdrawn['request_id'], requestId);
    expect(withdrawn['kind'], NotificationKind.userQuestion.value);
    expect(withdrawn['reason'], NotificationWithdrawReason.resolved);
    expect(await checkpoints.getByRequestId(requestId), isNull);
    expect(
      persisted.backgroundTasks.findTask(taskId)?.status,
      BackgroundToolTaskStatus.cancelled,
    );
  });

  group('a restored answer withdraws with the request kind', () {
    test('a restored permission withdraws as permission_request', () async {
      await saveCard(toolName: 'shell_execute');

      final outcome = await bridge.handlePermissionResponse(
        answer({'allowed': true, 'decision': 'allow', 'scope': 'once'}),
      );

      expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
      await pumpUntil(() => withdrawals().isNotEmpty);
      expect(
        notificationOf(withdrawals().single)['kind'],
        NotificationKind.permissionRequest.value,
      );
    });

    test('a restored question withdraws as user_question', () async {
      await saveCard(
        toolName: 'system_ask_user',
        permissionPayload: {
          'questions': [
            {'question': 'Which file?'},
          ],
        },
      );

      final outcome = await bridge.handlePermissionResponse(
        answer({'answer': 'README.md'}),
      );

      expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
      await pumpUntil(() => withdrawals().isNotEmpty);
      expect(
        notificationOf(withdrawals().single)['kind'],
        NotificationKind.userQuestion.value,
      );
    });

    test('a restored secret withdraws as user_question', () async {
      await saveCard(
        toolName: 'system_request_secret',
        permissionPayload: {
          'fields': [
            {'name': 'DEPLOY_TOKEN', 'label': 'Deployment token'},
          ],
        },
      );

      final outcome = await bridge.handlePermissionResponse(
        answer({'allowed': false}),
      );

      expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
      await pumpUntil(() => withdrawals().isNotEmpty);
      expect(
        notificationOf(withdrawals().single)['kind'],
        NotificationKind.userQuestion.value,
      );
    });
  });

  test('a denied answer settles the record too', () async {
    await saveCard();

    final outcome = await bridge.handlePermissionResponse(
      answer({'allowed': false, 'decision': 'deny', 'scope': 'once'}),
    );

    expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
    await Future<void>.delayed(Duration.zero);
    expect(resume.backgroundCalls, 1);
    expect(resume.decisions.single['allowed'], isFalse);
    expect(persisted.backgroundTasks.findTask(taskId), isNull);
  });

  test('a question answer carries the answer text', () async {
    await saveCard(
      toolName: 'system_ask_user',
      permissionPayload: {
        'questions': [
          {'question': 'Which file?'},
        ],
      },
    );

    final outcome = await bridge.handlePermissionResponse(
      answer({'answer': 'README.md'}),
    );

    expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
    await Future<void>.delayed(Duration.zero);
    expect(resume.backgroundCalls, 1);
    expect(resume.decisions.single['answer'], 'README.md');
    expect(persisted.backgroundTasks.findTask(taskId), isNull);
  });

  test('two devices answering resume the call only once', () async {
    await saveCard();

    final outcomes = await Future.wait([
      bridge.handlePermissionResponse(
        answer({'allowed': true, 'decision': 'allow', 'scope': 'once'}),
      ),
      bridge.handlePermissionResponse(
        answer({'allowed': true, 'decision': 'allow', 'scope': 'once'}),
      ),
    ]);

    expect(outcomes.where((outcome) => outcome.isSuccess), hasLength(1));
    expect(
      outcomes.where((outcome) => outcome.errorCode == 'ALREADY_RESOLVED'),
      hasLength(1),
    );
    await Future<void>.delayed(Duration.zero);
    // Both answers may reach the entry, but the durable claim resumes once.
    expect(resume.decisions, hasLength(1));
    expect(persisted.backgroundTasks.findTask(taskId), isNull);
  });

  test('a foreground card keeps the work-item route', () async {
    final now = DateTime.now().toUtc();
    await checkpoints.save(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-fg',
        sessionId: sessionId,
        requestId: 'req-fg',
        toolCallId: 'call-fg',
        toolName: 'shell_execute',
        status: 'awaiting_permission',
        toolArguments: const {'command': 'true'},
        permissionPayload: const {
          'request_id': 'req-fg',
          'tool_call_id': 'call-fg',
        },
        createdAt: now,
        updatedAt: now,
      ),
    );

    final outcome = await bridge.handlePermissionResponse(
      CanonicalEvent(
        type: CanonicalEventTypes.toolPermissionResponse,
        sessionId: sessionId,
        payload: {
          'request_id': 'req-fg',
          'session_id': sessionId,
          'allowed': true,
          'scope': 'once',
          CommandAuthority.payloadKey: CommandAuthority.owner.value,
        },
      ),
    );

    expect(outcome.isSuccess, isTrue, reason: outcome.errorMessage);
    await Future<void>.delayed(Duration.zero);
    expect(resume.backgroundCalls, 0);
    expect(resume.foregroundCalls, 1);
  });
}

final class _NoPresence implements NotificationTargetPresence {
  @override
  bool isInstanceAttached(String clientInstanceId) => false;
}

/// Consumes the checkpoint through the durable claim, then reports the entry it
/// was answered on.
class _RecordingResumeService implements SuspendedResumeService {
  _RecordingResumeService(this._checkpoints);

  final SuspendedCheckpointStore _checkpoints;
  final decisions = <Map<String, dynamic>>[];
  int backgroundCalls = 0;
  int foregroundCalls = 0;

  Future<bool> _claim(
    String requestId,
    Map<String, dynamic> decision,
    SuspendedDecisionClaimed? onClaimed,
  ) async {
    final checkpoint = await _checkpoints.getByRequestId(requestId);
    if (checkpoint == null || checkpoint.status != 'awaiting_permission') {
      return false;
    }
    final claimed = await _checkpoints.claimDecision(
      requestId: requestId,
      status: 'decision_ready',
    );
    if (!claimed) return false;
    decisions.add(decision);
    await onClaimed?.call();
    return true;
  }

  @override
  Future<bool> resumeFromDecision({
    required String requestId,
    required Map<String, dynamic> decision,
    required SuspendedResponseEmitter emitResponse,
    SuspendedDecisionClaimed? onClaimed,
  }) async {
    foregroundCalls++;
    return _claim(requestId, decision, onClaimed);
  }

  @override
  Future<bool> resumeBackgroundDecision({
    required String requestId,
    required Map<String, dynamic> decision,
    required SuspendedResponseEmitter emitResponse,
    SuspendedDecisionClaimed? onClaimed,
    bool reclaimPersistedDecision = false,
  }) async {
    backgroundCalls++;
    return _claim(requestId, decision, onClaimed);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
