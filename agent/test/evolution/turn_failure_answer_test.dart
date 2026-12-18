import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/context/compaction_tail_selector.dart';
import 'package:sanad_agent/evolution/compaction/model_context_projection.dart';
import 'package:sanad_agent/engine/context/compaction_summary_prompt.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_snapshot_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/db/runtime/session_work_item_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/turn_failure_answer_committer.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/terminal_assistant_classifier.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/turn_failure_delivery.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_history/session_history_projector.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/translators/agent_to_canonical.dart';
import 'package:test/test.dart';

void main() {
  const sessionId = 'failure-session';
  const workItemId = 'failure-work';
  const runId = 'failure-run';
  const generation = 2;
  const requestId = 'req-failure-1';
  const rootMessageId = 'root-msg-1';
  const rootTurnId = 'turn-root-1';
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository repo;
  late SessionWorkItemRepository workItems;
  late SessionExecutionStateCoordinator coordinator;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    getIt.allowReassignment = true;
    getIt.registerSingleton<AgentStateDatabase>(state);
    SessionManager.resetForTesting();
    repo = PersistedRuntimeStateRepository.fromState(state);
    workItems = repo.workItems;
    coordinator = repo.executionState;
    state.db.execute(
      '''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES (?, ?, ?, ?)
      ''',
      [sessionId, 'model', '2026-09-14', '2026-09-14'],
    );
    workItems.insertWorkItem(
      SessionWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        requestId: requestId,
        sequence: 1,
        attempt: 0,
        state: SessionWorkState.running,
        createdAt: DateTime.utc(2026, 9, 14),
        updatedAt: DateTime.utc(2026, 9, 14),
      ),
    );
    coordinator.bindRunOwnership(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
    );
    state.db.execute(
      '''
      INSERT INTO messages (session_id, data, message_id, turn_id, history_status, input_kind, request_id)
      VALUES (?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        sessionId,
        '{"role":"user","content":"hello","metadata":{"request_id":"$requestId","message_id":"$rootMessageId","turn_id":"$rootTurnId","input_kind":"root_turn","history_status":"active"}}',
        rootMessageId,
        rootTurnId,
        'active',
        'root_turn',
        requestId,
      ],
    );
  });

  tearDown(() {
    SessionManager.resetForTesting();
    getIt.reset();
    state.dispose();
  });

  TurnFailureCommitResult commit() => coordinator.commitTurnFailureAnswer(
    sessionId: sessionId,
    workItemId: workItemId,
    runId: runId,
    generation: generation,
    answer: const TurnFailureAnswer(
      errorCode: 'turn_failed',
      content: 'Error: turn_failed: safe failure',
      requestId: requestId,
      rootMessageId: rootMessageId,
      rootTurnId: rootTurnId,
      metadata: {'model': 'gpt-test'},
    ),
  );

  test('commits one durable failure answer and cancels the owned work item', () {
    final beforeRevision = state.db
        .select('SELECT history_revision FROM sessions WHERE session_id = ?', [
          sessionId,
        ])
        .first['history_revision'] as int;

    final result = commit();

    expect(result.outcome, TurnFailureCommitOutcome.committed);
    expect(result.message, isNotNull);
    expect(result.historyRevision, greaterThan(beforeRevision));
    final stored = state.db
        .select(
          "SELECT * FROM messages WHERE session_id = ? AND json_extract(data, '\$.role') = 'assistant'",
          [sessionId],
        );
    expect(stored, hasLength(1));
    final row = stored.first;
    final message = MessageHistoryIdentity.fromRow(row);
    expect(message.metadata?['failure_answer'], isTrue);
    expect(message.metadata?['error_code'], 'turn_failed');
    expect(message.metadata?['request_id'], requestId);
    expect(message.metadata?['origin_message_id'], rootMessageId);
    expect(message.metadata?['turn_id'], rootTurnId);
    expect(message.metadata?['message_id'], isNot(rootMessageId));
    expect(message.metadata?['message_id'], isNotNull);
    expect(message.metadata?['model'], 'gpt-test');
    expect(workItems.findActiveWorkItem(sessionId), isNull);
    expect(
      workItems.findWorkItem(workItemId)!.state,
      SessionWorkState.cancelled,
    );
    final snapshot = SessionExecutionSnapshotRepository(state).getSnapshot(
      sessionId,
    );
    expect(snapshot.state, SessionExecutionState.idle);
  });

  test('Stop first makes the failure commit a stale no-op (no row)', () {
    workItems.transitionWorkItemState(
      workItemId: workItemId,
      fromState: SessionWorkState.running,
      toState: SessionWorkState.cancelled,
    );

    final result = commit();

    expect(result.outcome, TurnFailureCommitOutcome.staleOwner);
    final count = state.db.select(
      "SELECT COUNT(*) AS c FROM messages WHERE session_id = ? AND json_extract(data, '\$.role') = 'assistant'",
      [sessionId],
    ).first['c'];
    expect(count, 0);
  });

  test('failure answer is terminal across a later non-root row without stamp',
      () {
    final failure = Message(
      role: MessageRole.assistant,
      content: 'Error: turn_failed: safe failure',
      metadata: const {
        'message_id': 'failure-msg-1',
        'turn_id': rootTurnId,
        'request_id': requestId,
        'origin_message_id': rootMessageId,
        'failure_answer': true,
        'error_code': 'turn_failed',
        'history_status': 'active',
      },
    );
    final later = Message(role: MessageRole.assistant, content: 'later');
    final laterUser = Message(role: MessageRole.user, content: 'next');
    expect(TerminalAssistantClassifier.isFailureAnswer(failure), isTrue);
    expect(TerminalAssistantClassifier.isTerminal(failure, next: later), isTrue);
    expect(
      TerminalAssistantClassifier.isTerminal(failure, next: laterUser),
      isTrue,
    );
    expect(
      TerminalAssistantClassifier.isTerminal(
        later,
        next: Message(role: MessageRole.assistant, content: 'later still'),
      ),
      isFalse,
    );
  });

  test('projector and live translator expose identical failure identity', () {
    const projector = SessionHistoryProjector(
      toolCallOriginLookup: _noToolOrigin,
    );
    final failure = Message(
      role: MessageRole.assistant,
      content: 'Error: turn_failed: safe failure',
      metadata: const {
        'message_id': 'failure-msg-1',
        'turn_id': rootTurnId,
        'request_id': requestId,
        'origin_message_id': rootMessageId,
        'failure_answer': true,
        'error_code': 'turn_failed',
        'history_status': 'active',
        'run_id': runId,
      },
    );
    final projection = projector.project(
      sessionId: sessionId,
      persistedMessages: [
        PersistedMessage(
          rowId: 1,
          message: Message(
            role: MessageRole.user,
            content: 'hello',
            metadata: const {
              'message_id': rootMessageId,
              'turn_id': rootTurnId,
              'request_id': requestId,
              'input_kind': 'root_turn',
              'history_status': 'active',
            },
          ),
        ),
        PersistedMessage(rowId: 2, message: failure),
        PersistedMessage(
          rowId: 3,
          message: Message(role: MessageRole.user, content: 'next turn'),
        ),
      ],
      followingMessage: null,
      baseTime: DateTime.utc(2026, 9, 14),
      sessionMetadata: null,
      activeContinuation: const {},
    );
    final row = projection.messages.firstWhere(
      (entry) => entry['type'] == 'final_answer',
    );
    expect(row['message_id'], 'failure-msg-1');
    expect(row['turn_id'], rootTurnId);
    expect(row['request_id'], requestId);
    expect(row['origin_message_id'], rootMessageId);
    expect(row['failure_answer'], isTrue);
    expect(row['error_code'], 'turn_failed');
    expect(row['history_status'], 'active');

    final canonical = AgentToCanonical.translate(
      GatewayResponse(
        sessionId: sessionId,
        message: failure,
        isComplete: true,
        runId: runId,
        turnId: rootTurnId,
        requestId: requestId,
      ),
    );
    expect(canonical.type, 'final_answer');
    expect(canonical.payload['message_id'], 'failure-msg-1');
    expect(canonical.payload['turn_id'], rootTurnId);
    expect(canonical.payload['request_id'], requestId);
    expect(canonical.payload['origin_message_id'], rootMessageId);
    expect(canonical.payload['failure_answer'], isTrue);
    expect(canonical.payload['error_code'], 'turn_failed');
  });

  test(
    'DB failure rolls back completely, leaves no phantom idle, and stays retryable',
    () {
      final beforeRevision = state.db
          .select(
            'SELECT history_revision FROM sessions WHERE session_id = ?',
            [sessionId],
          )
          .first['history_revision'] as int;
      state.db.execute('''
        CREATE TRIGGER block_failure_answer_insert
        BEFORE INSERT ON messages
        WHEN json_extract(NEW.data, '\$.metadata.failure_answer') = 1
        BEGIN
          SELECT RAISE(ABORT, 'forced failure answer rollback');
        END;
      ''');

      final failed = commit();

      expect(failed.outcome, TurnFailureCommitOutcome.persistenceFailed);
      expect(failed.message, isNull);
      expect(
        state.db
            .select(
              "SELECT COUNT(*) AS c FROM messages WHERE session_id = ? AND json_extract(data, '\$.role') = 'assistant'",
              [sessionId],
            )
            .first['c'],
        0,
      );
      expect(
        state.db
            .select(
              'SELECT history_revision FROM sessions WHERE session_id = ?',
              [sessionId],
            )
            .first['history_revision'],
        beforeRevision,
      );
      expect(workItems.findWorkItem(workItemId)!.state, SessionWorkState.running);
      expect(workItems.findActiveWorkItem(sessionId)?.workItemId, workItemId);
      expect(
        SessionExecutionSnapshotRepository(state).findPersistedSnapshot(
          sessionId,
        ),
        isNull,
      );

      state.db.execute('DROP TRIGGER block_failure_answer_insert');
      final retried = commit();
      expect(retried.outcome, TurnFailureCommitOutcome.committed);
      expect(
        workItems.findWorkItem(workItemId)!.state,
        SessionWorkState.cancelled,
      );
    },
  );

  test('failure first wins the Stop race and a late failure is a no-op', () {
    final first = commit();
    expect(first.outcome, TurnFailureCommitOutcome.committed);
    final revisionAfterFirst = state.db
        .select(
          'SELECT history_revision FROM sessions WHERE session_id = ?',
          [sessionId],
        )
        .first['history_revision'];

    final late = commit();

    expect(late.outcome, TurnFailureCommitOutcome.staleOwner);
    expect(
      state.db
          .select(
            "SELECT COUNT(*) AS c FROM messages WHERE session_id = ? AND json_extract(data, '\$.role') = 'assistant'",
            [sessionId],
          )
          .first['c'],
      1,
    );
    expect(
      state.db
          .select(
            'SELECT history_revision FROM sessions WHERE session_id = ?',
            [sessionId],
          )
          .first['history_revision'],
      revisionAfterFirst,
    );
  });

  test(
    'failure delivery invalidates cache and clears in-flight before synchronous '
    'idle publication',
    () {
      final sessions = SessionManager();
      sessions.getSession(sessionId);
      coordinator.normalizeAfterRestart(sessionId);
      sessions.saveInFlightSnapshot(sessionId, {
        'run_id': runId,
        'turn_id': rootTurnId,
        'model_step_id': 'step-running',
        'type': 'thought_stream',
        'content': 'partial',
      });
      final observed = <({bool hasInFlight, bool hasFailureRow})>[];
      final subscription = coordinator.changes.listen((snapshot) {
        final history = sessions.getSession(sessionId)?.messages ?? const [];
        observed.add((
          hasInFlight: sessions.hasInFlightSnapshot(sessionId),
          hasFailureRow: history.any(
            (message) => message.metadata?['failure_answer'] == true,
          ),
        ));
      });

      final delivery = deliverTurnFailureAnswer(
        repo: repo,
        sessionManager: sessions,
        sessionId: sessionId,
        runId: runId,
        generation: generation,
        workItemId: workItemId,
        committedRoot: Message(
          role: MessageRole.user,
          content: 'hello',
          metadata: const {
            'request_id': requestId,
            'message_id': rootMessageId,
            'turn_id': rootTurnId,
            'input_kind': 'root_turn',
            'history_status': 'active',
          },
        ),
        errorCode: 'turn_failed',
        content: 'Error: turn_failed: safe failure',
        requestId: requestId,
      );
      subscription.cancel();

      expect(delivery.outcome, TurnFailureDeliveryOutcome.committed);
      expect(observed, hasLength(1));
      expect(
        observed.single.hasInFlight,
        isFalse,
        reason: 'in-flight projection must be cleared before idle publication',
      );
      expect(
        observed.single.hasFailureRow,
        isTrue,
        reason: 'synchronous listener must read the committed failure row',
      );
    },
  );

  test(
    'committed failure row stays terminal across a persisted later turn and '
    'live translation matches hydrated projection',
    () {
      final committed = commit();
      expect(committed.committed, isTrue);
      final failure = committed.message!;
      final laterUser = MessageHistoryIdentity.persist(
        state.db,
        sessionId,
        Message(
          role: MessageRole.user,
          content: 'next turn',
          metadata: const {
            'message_id': 'later-user-1',
            'turn_id': 'later-turn-1',
            'request_id': 'req-later',
            'input_kind': 'root_turn',
            'history_status': 'active',
          },
        ),
      );
      final laterAssistant = MessageHistoryIdentity.persist(
        state.db,
        sessionId,
        Message(
          role: MessageRole.assistant,
          content: 'later answer',
          metadata: const {
            'message_id': 'later-assistant-1',
            'turn_id': 'later-turn-1',
            'run_id': 'run-later',
            'history_status': 'active',
          },
        ),
      );

      final page = SessionDB.fromState(
        state,
      ).getPersistedMessagePage(sessionId, limit: 100);
      expect(
        page.messages.any(
          (entry) =>
              entry.message.metadata?['failure_answer'] == true,
        ),
        isTrue,
      );
      const projector = SessionHistoryProjector(
        toolCallOriginLookup: _noToolOrigin,
      );
      final projection = projector.project(
        sessionId: sessionId,
        persistedMessages: page.messages,
        followingMessage: laterAssistant,
        baseTime: DateTime.utc(2026, 9, 14),
        sessionMetadata: null,
        activeContinuation: const {},
      );
      final projectedFailure = projection.messages.firstWhere(
        (entry) =>
            entry['type'] == 'final_answer' &&
            entry['message_id'] ==
                MessageHistoryIdentity.read(failure).messageId,
      );
      expect(projectedFailure['turn_id'], rootTurnId);
      expect(projectedFailure['origin_message_id'], rootMessageId);
      expect(projectedFailure['failure_answer'], isTrue);
      expect(projectedFailure['error_code'], 'turn_failed');
      expect(projectedFailure['request_id'], requestId);

      final live = AgentToCanonical.translate(
        GatewayResponse(
          sessionId: sessionId,
          message: failure,
          isComplete: true,
          runId: runId,
          turnId: rootTurnId,
          requestId: requestId,
        ),
      );
      expect(live.type, 'final_answer');
      for (final key in [
        'message_id',
        'turn_id',
        'request_id',
        'origin_message_id',
        'failure_answer',
        'error_code',
      ]) {
        expect(live.payload[key], projectedFailure[key], reason: key);
      }
      expect(laterUser.content, 'next turn');
    },
  );

  test('failure answer is excluded from model projection and summary input', () {
    final now = DateTime.utc(2026, 9, 14);
    final sessions = SessionDB.fromState(state);
    sessions.saveSession(
      SessionState(
        sessionId: sessionId,
        model: 'gpt-test',
        createdAt: now,
        updatedAt: now,
        lastUserMessageAt: now,
      ),
    );
    final messageRepo = SessionMessageRepository(state);
    messageRepo.replaceMessages(sessionId, [
      Message(role: MessageRole.user, content: 'hello'),
      Message(
        role: MessageRole.assistant,
        content: 'Error: turn_failed: safe failure',
        metadata: const {
          'message_id': 'failure-msg-1',
          'failure_answer': true,
          'error_code': 'turn_failed',
        },
      ),
      Message(role: MessageRole.assistant, content: 'real answer'),
    ]);
    final builder = ModelProjectionBuilder(
      sessions: sessions,
      boundaries: CompactionBoundaryRepository(
        state,
        SessionHistoryRevisionRepository(state),
      ),
    );
    final projection = builder.buildForSession(sessionId);
    expect(
      projection.conversationMessages.map((m) => m.content),
      isNot(contains('Error: turn_failed: safe failure')),
    );
    expect(
      projection.conversationMessages.map((m) => m.content),
      contains('real answer'),
    );
    // Canonical history still carries it.
    expect(
      builder.loadCanonicalTimeline(sessionId).messages.any(
        (entry) => entry.message.metadata?['failure_answer'] == true,
      ),
      isTrue,
    );

    final prompt = CompactionSummaryPrompt.build(
      sourceMessages: [
        IndexedConversationMessage(
          rowId: 1,
          message: Message(role: MessageRole.user, content: 'hello'),
        ),
        IndexedConversationMessage(
          rowId: 2,
          message: Message(
            role: MessageRole.assistant,
            content: 'Error: turn_failed: safe failure',
            metadata: const {
              'failure_answer': true,
              'error_code': 'turn_failed',
            },
          ),
        ),
      ],
    );
    expect(prompt, isNot(contains('Error: turn_failed: safe failure')));
  });
}

OriginatingToolCallContext? _noToolOrigin(
  String sessionId, {
  required String toolCallId,
  String? turnId,
}) => null;
