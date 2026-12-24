import 'package:sanad_agent/core/di.dart';
import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/models/llm_finish_reason.dart';
import 'package:sanad_agent/core/models/llm_provider_state.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/context/compaction_tail_selector.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/compaction_message_anchor_locator.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/migrations/fork_compaction_endpoint_repair.dart';
import 'package:sanad_agent/evolution/db/runtime/pending_input_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_snapshot_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_work_item_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/models/compaction_operation_record.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'package:sanad_agent/interfaces/runtime/session_fork_service.dart';
import 'package:test/test.dart';

void main() {
  late AgentStateDatabase state;
  late SessionManager sessions;
  late SessionForkService fork;

  setUp(() async {
    await getIt.reset();
    SessionManager.resetForTesting();
    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    sessions = SessionManager();
    fork = SessionForkService(sessionManager: sessions);
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
  });

  String seedThreeTurns() {
    final session = sessions.createSession('model');
    sessions.updateSessionTitle(session.sessionId, 'Refactor auth');
    sessions.saveSessionHistory(session.sessionId, [
      _user('m-u1', 'turn-1', 'one'),
      _assistant('m-a1', 'turn-1', 'first'),
      _user('m-u2', 'turn-2', 'two'),
      Message(
        role: MessageRole.assistant,
        content: '',
        finishReason: LLMFinishReason.toolCalls,
        toolCalls: [
          ToolCall(id: 'call-1', name: 'read', arguments: const {'path': 'a'}),
        ],
        metadata: const {'message_id': 'm-tool-ask', 'turn_id': 'turn-2'},
      ),
      Message(
        role: MessageRole.tool,
        content: 'file contents',
        toolCallId: 'call-1',
        metadata: const {'message_id': 'm-tool-res', 'turn_id': 'turn-2'},
      ),
      Message(
        role: MessageRole.assistant,
        content: 'second final',
        reasoning: 'checked the file',
        finishReason: LLMFinishReason.stop,
        providerState: const LLMProviderState(
          namespace: 'test',
          data: {'cursor': 'abc'},
        ),
        metadata: {
          'message_id': 'm-a2',
          'turn_id': 'turn-2',
          'model_step_id': 'step-2',
          'provider_blob': 'blob-' * 800,
        },
      ),
      _user('m-u3', 'turn-3', 'three'),
      _assistant('m-a3', 'turn-3', 'third'),
    ]);
    return session.sessionId;
  }

  /// Forks [seedThreeTurns] with one completed parent compaction whose
  /// retained tail ends before the fork target, and returns the child session
  /// plus the operation copied into it.
  ({String parentId, String childId, String cloneId}) forkCompactedConversation({
    required String requestId,
    String goal = 'copied goal',
  }) {
    final parentId = seedThreeTurns();
    final db = SessionDB.fromState(state);
    final parentRows = db.getPersistedMessages(parentId);
    int parentRowId(String messageId) => parentRows
        .singleWhere(
          (entry) =>
              MessageHistoryIdentity.read(entry.message).messageId == messageId,
        )
        .rowId;
    _insertCompaction(
      state,
      id: 'compact-$requestId',
      sessionId: parentId,
      status: 'completed',
      sourceStart: parentRowId('m-u1'),
      sourceEnd: parentRowId('m-a1'),
      tailStart: parentRowId('m-u2'),
      tailEnd: parentRowId('m-tool-res'),
      startedAt: '2026-08-30T00:01:00Z',
      completedAt: '2026-08-30T00:01:01Z',
      summaryGoal: goal,
    );
    final result = fork.fork(
      sourceSessionId: parentId,
      requestId: requestId,
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    expect(result.outcome, SessionForkOutcome.accepted);
    final childId = result.child!.sessionId;
    return (
      parentId: parentId,
      childId: childId,
      cloneId: _cloneIdForGoal(state, childId, goal),
    );
  }

  test('copies the active prefix through the target turn only', () {
    final parentId = seedThreeTurns();
    final result = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-1',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );

    expect(result.outcome, SessionForkOutcome.accepted);
    final child = result.child!;
    expect(child.title, '(1) Refactor auth');
    expect(child.lineageId, parentId);
    expect(child.parentSessionId, parentId);
    expect(child.forkSequence, 1);
    expect(child.historyRevision, 0);
    expect(
      SessionExecutionSnapshotRepository(
        state,
      ).findPersistedSnapshot(child.sessionId),
      isNull,
    );
    expect(child.messages, hasLength(6));
    expect(child.messages.last.content, 'second final');
    expect(child.messages.last.reasoning, 'checked the file');
    expect(child.messages.last.providerState?.data['cursor'], 'abc');
    expect(child.messages.last.metadata?['model_step_id'], 'step-2');
    expect(
      (child.messages.last.metadata?['provider_blob'] as String).length,
      greaterThan(1000),
    );
    expect(
      MessageHistoryIdentity.read(child.messages.last).originMessageId,
      'm-a2',
    );
    expect(
      MessageHistoryIdentity.read(child.messages.last).messageId,
      isNot('m-a2'),
    );

    final parent = sessions.getSession(parentId)!;
    expect(parent.messages, hasLength(8));
    expect(parent.title, 'Refactor auth');

    final childTool = child.messages
        .where((message) => message.role == MessageRole.tool)
        .single;
    final childAsk = child.messages.firstWhere(
      (message) => message.toolCalls?.isNotEmpty == true,
    );
    expect(childTool.toolCallId, childAsk.toolCalls!.single.id);
    expect(childTool.toolCallId, isNot('call-1'));
  });

  test('the fork child takes the conversation notification switch', () {
    final parentId = seedThreeTurns();

    final first = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-notify-1',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    expect(
      sessions.getSessionMetadata(first.child!.sessionId),
      isNull,
      reason: 'a conversation that never chose stays absent, which is on',
    );

    sessions.saveSessionMetadata(parentId, const {
      notificationsEnabledMetadataKey: false,
    });
    final second = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-notify-2',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );

    expect(second.outcome, SessionForkOutcome.accepted);
    expect(
      sessions.getSessionMetadata(second.child!.sessionId)?[
          notificationsEnabledMetadataKey],
      isFalse,
    );
  });

  test(
    'copies legacy rows with missing or repeated message IDs separately',
    () {
      final parentId = seedThreeTurns();
      state.db.execute(
        "UPDATE messages SET message_id = NULL, "
        "data = json_set(data, '\$.metadata.message_id', 'legacy-shared') "
        "WHERE session_id = ? AND message_id IN ('m-u1', 'm-a1')",
        [parentId],
      );
      state.db.execute(
        "UPDATE messages SET message_id = NULL, "
        "data = json_remove(data, '\$.metadata.message_id') "
        "WHERE session_id = ? AND message_id = 'm-tool-res'",
        [parentId],
      );

      final result = fork.fork(
        sourceSessionId: parentId,
        requestId: 'fork-with-legacy-ids',
        targetMessageId: 'm-a2',
        targetTurnId: 'turn-2',
      );

      expect(result.outcome, SessionForkOutcome.accepted);
      final copied = result.child!.messages;
      expect(copied.map((message) => message.content), [
        'one',
        'first',
        'two',
        '',
        'file contents',
        'second final',
      ]);
      final ids = copied.map(
        (message) => MessageHistoryIdentity.read(message).messageId,
      );
      expect(ids, everyElement(isNotEmpty));
      expect(ids.toSet(), hasLength(copied.length));
    },
  );

  test(
    'copies all terminal compaction events through the fork point and projects the latest summary',
    () {
      final parentId = seedThreeTurns();
      final db = SessionDB.fromState(state);
      final persisted = db.getPersistedMessages(parentId);
      int rowId(String messageId) => persisted
          .singleWhere(
            (entry) =>
                MessageHistoryIdentity.read(entry.message).messageId ==
                messageId,
          )
          .rowId;

      _insertCompaction(
        state,
        id: 'compact-1',
        sessionId: parentId,
        status: 'completed',
        sourceStart: rowId('m-u1'),
        sourceEnd: rowId('m-u1'),
        tailStart: rowId('m-a1'),
        tailEnd: rowId('m-a1'),
        startedAt: '2026-08-30T00:01:00Z',
        completedAt: '2026-08-30T00:01:01Z',
        summaryGoal: 'first compacted goal',
      );
      _insertCompaction(
        state,
        id: 'compact-failed',
        sessionId: parentId,
        status: 'failed',
        sourceStart: rowId('m-u1'),
        sourceEnd: rowId('m-a1'),
        tailStart: rowId('m-u2'),
        tailEnd: rowId('m-tool-res'),
        startedAt: '2026-08-30T00:02:00Z',
        completedAt: '2026-08-30T00:02:01Z',
      );
      _insertCompaction(
        state,
        id: 'compact-2',
        sessionId: parentId,
        status: 'completed',
        sourceStart: rowId('m-u1'),
        sourceEnd: rowId('m-a1'),
        tailStart: rowId('m-u2'),
        tailEnd: rowId('m-tool-res'),
        startedAt: '2026-08-30T00:03:00Z',
        completedAt: '2026-08-30T00:03:01Z',
        summaryGoal: 'latest compacted goal',
      );
      _insertCompaction(
        state,
        id: 'compact-started',
        sessionId: parentId,
        status: 'started',
        sourceStart: rowId('m-u1'),
        sourceEnd: rowId('m-a1'),
        tailStart: rowId('m-u2'),
        tailEnd: rowId('m-tool-res'),
        startedAt: '2026-08-30T00:03:30Z',
        completedAt: null,
      );
      // This event is ordered after the selected final answer and is outside
      // the materialized fork prefix.
      _insertCompaction(
        state,
        id: 'compact-after-target',
        sessionId: parentId,
        status: 'completed',
        sourceStart: rowId('m-u1'),
        sourceEnd: rowId('m-a1'),
        tailStart: rowId('m-u2'),
        tailEnd: rowId('m-a2'),
        startedAt: '2026-08-30T00:04:00Z',
        completedAt: '2026-08-30T00:04:01Z',
        summaryGoal: 'after target',
      );

      // Search-surface row ids share the connection's last-insert id and drift
      // from message rows once history is rewritten. A stale surface row models
      // that drift so the fork mapping cannot lean on the two counters
      // happening to agree.
      state.db.execute(
        'INSERT INTO search_surfaces (session_id, message_row_id, '
        'surface_kind, anchor_ordinal, candidate_priority, normalized_text, '
        "source_field) VALUES (?, ?, 'user_message', 99, 1, 'stale', 'content')",
        [parentId, rowId('m-u1')],
      );

      final result = fork.fork(
        sourceSessionId: parentId,
        requestId: 'fork-with-compactions',
        targetMessageId: 'm-a2',
        targetTurnId: 'turn-2',
      );

      expect(result.outcome, SessionForkOutcome.accepted);
      final child = result.child!;
      final boundaries = CompactionBoundaryRepository(
        state,
        SessionHistoryRevisionRepository(state),
      );
      final childLifecycle = boundaries.listLifecycleForSession(
        child.sessionId,
      );
      expect(childLifecycle, hasLength(3));
      expect(childLifecycle.map((entry) => entry.status), [
        CompactionStatus.completed,
        CompactionStatus.failed,
        CompactionStatus.completed,
      ]);
      expect(
        childLifecycle.map((entry) => entry.compactionId),
        isNot(contains(anyOf('compact-1', 'compact-failed', 'compact-2'))),
      );

      final childRowIds = db
          .getPersistedMessages(child.sessionId)
          .map((entry) => entry.rowId)
          .toSet();
      for (final operation in childLifecycle) {
        expect(childRowIds, contains(operation.sourceRange.start.rowId));
        expect(childRowIds, contains(operation.sourceRange.end.rowId));
        expect(childRowIds, contains(operation.retainedTailRange.start.rowId));
        expect(childRowIds, contains(operation.retainedTailRange.end.rowId));
      }

      // A cloned boundary must land on the copied row carrying the same source
      // message: a neighbouring row would move it past the answer it preceded.
      final originByChildRowId = {
        for (final entry in db.getPersistedMessages(child.sessionId))
          entry.rowId: MessageHistoryIdentity.read(
            entry.message,
          ).originMessageId,
      };
      final latest = childLifecycle.singleWhere(
        (entry) =>
            entry.internalSummary?.currentGoal == 'latest compacted goal',
      );
      expect(
        originByChildRowId[latest.retainedTailRange.end.rowId],
        'm-tool-res',
      );
      expect(
        latest.retainedTailRange.end.rowId,
        lessThan(
          originByChildRowId.entries
              .singleWhere((entry) => entry.value == 'm-a2')
              .key,
        ),
        reason: 'the boundary must stay before the forked answer',
      );

      final projection = ModelProjectionBuilder(
        sessions: db,
        boundaries: boundaries,
      ).buildForSession(child.sessionId);
      expect(projection.usesCompactionBoundary, isTrue);
      expect(
        projection.activeBoundary!.internalSummary!.currentGoal,
        'latest compacted goal',
      );
      expect(
        projection.conversationMessages.first.content,
        contains('latest compacted goal'),
      );
    },
  );

  test('same request_id returns the existing child', () {
    final parentId = seedThreeTurns();
    final first = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-1',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    final second = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-1',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    expect(second.outcome, SessionForkOutcome.alreadyExists);
    expect(second.child!.sessionId, first.child!.sessionId);
    expect(sessions.getAllSessions(), hasLength(2));
  });

  test('same request_id with a different target is invalid', () {
    final parentId = seedThreeTurns();
    final first = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-1',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    final conflicting = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-1',
      targetMessageId: 'm-a1',
      targetTurnId: 'turn-1',
    );

    expect(first.outcome, SessionForkOutcome.accepted);
    expect(conflicting.outcome, SessionForkOutcome.invalidRequest);
    expect(conflicting.child, isNull);
    expect(sessions.getAllSessions(), hasLength(2));
  });

  test('branch-from-branch keeps lineage and increments sequence', () {
    final parentId = seedThreeTurns();
    final child = fork
        .fork(
          sourceSessionId: parentId,
          requestId: 'fork-1',
          targetMessageId: 'm-a2',
          targetTurnId: 'turn-2',
        )
        .child!;
    final grandchild = fork.fork(
      sourceSessionId: child.sessionId,
      requestId: 'fork-2',
      targetMessageId: MessageHistoryIdentity.read(
        child.messages.last,
      ).messageId,
      targetTurnId: MessageHistoryIdentity.read(child.messages.last).turnId,
    );
    expect(grandchild.outcome, SessionForkOutcome.accepted);
    expect(grandchild.child!.lineageId, parentId);
    expect(grandchild.child!.forkSequence, 2);
    expect(grandchild.child!.title, '(2) Refactor auth');
    expect(grandchild.child!.parentSessionId, child.sessionId);
  });

  test('rejects a user row and leaves history unchanged', () {
    final parentId = seedThreeTurns();
    final result = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-bad',
      targetMessageId: 'm-u2',
      targetTurnId: 'turn-2',
    );
    expect(result.outcome, SessionForkOutcome.targetNotForkable);
    expect(result.child, isNull);
    expect(sessions.getAllSessions(), hasLength(1));
    expect(sessions.getSession(parentId)!.messages, hasLength(8));
  });

  test('rejects a superseded final answer', () {
    final parentId = seedThreeTurns();
    state.db.execute(
      "UPDATE messages SET history_status = 'superseded' WHERE message_id = ?",
      ['m-a2'],
    );
    final result = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-superseded',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    expect(result.outcome, SessionForkOutcome.targetNotForkable);
    expect(sessions.getAllSessions(), hasLength(1));
  });

  test('rejects a steer-superseded thought row', () {
    final session = sessions.createSession('model');
    sessions.saveSessionHistory(session.sessionId, [
      _user('m-u1', 'turn-1', 'one'),
      Message(
        role: MessageRole.assistant,
        content: 'pre-steer thought',
        finishReason: LLMFinishReason.stop,
        metadata: const {
          'message_id': 'm-thought',
          'turn_id': 'turn-1',
          'superseded_by_steer': true,
        },
      ),
      _assistant('m-a1', 'turn-1', 'final after steer'),
    ]);
    final result = fork.fork(
      sourceSessionId: session.sessionId,
      requestId: 'fork-thought',
      targetMessageId: 'm-thought',
      targetTurnId: 'turn-1',
    );
    expect(result.outcome, SessionForkOutcome.targetNotForkable);
    expect(sessions.getAllSessions(), hasLength(1));
  });

  test('rejects an incomplete assistant row', () {
    final session = sessions.createSession('model');
    sessions.saveSessionHistory(session.sessionId, [
      _user('m-u1', 'turn-1', 'one'),
      Message(
        role: MessageRole.assistant,
        content: 'partial',
        finishReason: LLMFinishReason.incomplete,
        metadata: const {'message_id': 'm-partial', 'turn_id': 'turn-1'},
      ),
    ]);
    final result = fork.fork(
      sourceSessionId: session.sessionId,
      requestId: 'fork-incomplete',
      targetMessageId: 'm-partial',
      targetTurnId: 'turn-1',
    );
    expect(result.outcome, SessionForkOutcome.targetNotForkable);
    expect(sessions.getAllSessions(), hasLength(1));
  });

  test('rejects unknown-finish assistant text without a terminal marker', () {
    final session = sessions.createSession('model');
    sessions.saveSessionHistory(session.sessionId, [
      _user('m-u1', 'turn-1', 'one'),
      Message(
        role: MessageRole.assistant,
        content: 'ambiguous persisted chunk',
        metadata: const {'message_id': 'm-unknown', 'turn_id': 'turn-1'},
      ),
    ]);

    final result = fork.fork(
      sourceSessionId: session.sessionId,
      requestId: 'fork-unknown',
      targetMessageId: 'm-unknown',
      targetTurnId: 'turn-1',
    );

    expect(result.outcome, SessionForkOutcome.targetNotForkable);
    expect(sessions.getAllSessions(), hasLength(1));
  });

  test('two forks in the same lineage get unique sequences and titles', () {
    final parentId = seedThreeTurns();
    final first = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-a',
      targetMessageId: 'm-a1',
      targetTurnId: 'turn-1',
    );
    final second = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-b',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    expect(first.child!.title, '(1) Refactor auth');
    expect(second.child!.title, '(2) Refactor auth');
    expect(first.child!.forkSequence, 1);
    expect(second.child!.forkSequence, 2);
    expect(first.child!.sessionId, isNot(second.child!.sessionId));
  });

  test('renaming the parent does not change later fork titles', () {
    final parentId = seedThreeTurns();
    fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-1',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    sessions.updateSessionTitle(parentId, 'Renamed later');
    final second = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-2',
      targetMessageId: 'm-a1',
      targetTurnId: 'turn-1',
    );
    expect(second.child!.title, '(2) Refactor auth');
    expect(second.child!.lineageBaseTitle, 'Refactor auth');
  });

  test('parent and child continue independently after fork', () {
    final parentId = seedThreeTurns();
    final child = fork
        .fork(
          sourceSessionId: parentId,
          requestId: 'fork-1',
          targetMessageId: 'm-a2',
          targetTurnId: 'turn-2',
        )
        .child!;

    sessions.saveSessionHistory(parentId, [
      ...sessions.getMessages(parentId),
      _user('m-u4', 'turn-4', 'parent only'),
    ]);
    sessions.saveSessionHistory(child.sessionId, [
      ...sessions.getMessages(child.sessionId),
      _user('m-u-child', 'turn-child', 'child only'),
    ]);

    expect(
      sessions.getMessages(parentId).map((message) => message.content),
      contains('parent only'),
    );
    expect(
      sessions.getMessages(parentId).map((message) => message.content),
      isNot(contains('child only')),
    );
    expect(
      sessions.getMessages(child.sessionId).map((message) => message.content),
      contains('child only'),
    );
    expect(
      sessions.getMessages(child.sessionId).map((message) => message.content),
      isNot(contains('parent only')),
    );
    expect(
      sessions.getMessages(child.sessionId).map((message) => message.content),
      isNot(contains('three')),
    );
  });

  test('does not copy queued work or pending steers onto the child', () {
    final parentId = seedThreeTurns();
    SessionWorkItemRepository(state).enqueueWorkItem(
      workItemId: 'queued-parent',
      sessionId: parentId,
      requestId: 'queued-req',
      payload: const {'message': 'later turn waiting'},
    );
    PendingInputRepository(state).insertPending(
      sessionId: parentId,
      requestId: 'steer-req',
      runId: 'run-1',
      generation: 1,
      text: 'pending steer text',
      receivedAt: DateTime.utc(2026, 8, 30),
    );

    final child = fork
        .fork(
          sourceSessionId: parentId,
          requestId: 'fork-1',
          targetMessageId: 'm-a2',
          targetTurnId: 'turn-2',
        )
        .child!;

    expect(
      SessionWorkItemRepository(state).findQueuedWorkItems(parentId),
      hasLength(1),
    );
    expect(
      SessionWorkItemRepository(state).findQueuedWorkItems(child.sessionId),
      isEmpty,
    );
    expect(
      PendingInputRepository(state).findForSession(parentId),
      hasLength(1),
    );
    expect(
      PendingInputRepository(state).findForSession(child.sessionId),
      isEmpty,
    );
    expect(
      SessionExecutionSnapshotRepository(
        state,
      ).findPersistedSnapshot(child.sessionId),
      isNull,
    );
  });

  test('reloading the database restores forked lineage and copied history', () {
    final parentId = seedThreeTurns();
    final childId = fork
        .fork(
          sourceSessionId: parentId,
          requestId: 'fork-1',
          targetMessageId: 'm-a2',
          targetTurnId: 'turn-2',
        )
        .child!
        .sessionId;

    SessionManager.resetForTesting();
    sessions = SessionManager();
    final restored = sessions.getSession(childId)!;
    expect(restored.lineageId, parentId);
    expect(restored.forkSequence, 1);
    expect(restored.messages, hasLength(6));
    expect(restored.messages.last.content, 'second final');
    expect(restored.messages.last.reasoning, 'checked the file');
    expect(restored.messages.last.providerState?.data['cursor'], 'abc');
    expect(
      MessageHistoryIdentity.read(restored.messages.last).originMessageId,
      'm-a2',
    );
  });

  test('fork excludes compaction operations superseded by soft rewind', () {
    final parentId = seedThreeTurns();
    final db = SessionDB.fromState(state);
    final rows = db.getPersistedMessages(parentId);
    int rowId(String messageId) => rows
        .singleWhere(
          (entry) =>
              MessageHistoryIdentity.read(entry.message).messageId == messageId,
        )
        .rowId;
    _insertCompaction(
      state,
      id: 'compact-active',
      sessionId: parentId,
      status: 'completed',
      sourceStart: rowId('m-u1'),
      sourceEnd: rowId('m-a1'),
      tailStart: rowId('m-u2'),
      tailEnd: rowId('m-tool-res'),
      startedAt: '2026-08-30T00:01:00Z',
      completedAt: '2026-08-30T00:01:01Z',
      summaryGoal: 'active compaction',
    );
    _insertCompaction(
      state,
      id: 'compact-superseded',
      sessionId: parentId,
      status: 'completed',
      sourceStart: rowId('m-u1'),
      sourceEnd: rowId('m-a1'),
      tailStart: rowId('m-u2'),
      tailEnd: rowId('m-tool-res'),
      startedAt: '2026-08-30T00:02:00Z',
      completedAt: '2026-08-30T00:02:01Z',
      summaryGoal: 'superseded compaction',
    );
    state.db.execute(
      'UPDATE session_compaction_operations SET superseded_by_turn_id = ? '
      'WHERE compaction_id = ?',
      ['turn-replacement', 'compact-superseded'],
    );

    final result = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-superseded-compaction',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );

    expect(result.outcome, SessionForkOutcome.accepted);
    final boundaries = CompactionBoundaryRepository(
      state,
      SessionHistoryRevisionRepository(state),
    );
    final childLifecycle = boundaries.listLifecycleForSession(
      result.child!.sessionId,
    );
    expect(childLifecycle, hasLength(1));
    expect(
      childLifecycle.single.internalSummary?.currentGoal,
      'active compaction',
    );
    expect(
      boundaries.findById('compact-superseded')?.status,
      CompactionStatus.completed,
    );
    expect(
      boundaries.findById('compact-superseded')?.supersededByTurnId,
      'turn-replacement',
    );
  });

  test('rolls back the child when copied compaction history cannot commit', () {
    final parentId = seedThreeTurns();
    final db = SessionDB.fromState(state);
    final rows = db.getPersistedMessages(parentId);
    int rowId(String messageId) => rows
        .singleWhere(
          (entry) =>
              MessageHistoryIdentity.read(entry.message).messageId == messageId,
        )
        .rowId;
    _insertCompaction(
      state,
      id: 'compact-parent',
      sessionId: parentId,
      status: 'completed',
      sourceStart: rowId('m-u1'),
      sourceEnd: rowId('m-u1'),
      tailStart: rowId('m-a1'),
      tailEnd: rowId('m-a1'),
      startedAt: '2026-08-30T00:01:00Z',
      completedAt: '2026-08-30T00:01:01Z',
      summaryGoal: 'must copy atomically',
    );
    state.db.execute('''
      CREATE TRIGGER fail_fork_compaction BEFORE INSERT
      ON session_compaction_operations
      WHEN NEW.session_id != '$parentId'
      BEGIN
        SELECT RAISE(ABORT, 'fork compaction copy failed');
      END;
    ''');

    final result = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-compaction-fail',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );

    expect(result.outcome, SessionForkOutcome.failed);
    expect(sessions.getAllSessions(), hasLength(1));
    expect(sessions.getSession(parentId)!.messages, hasLength(8));
    expect(
      state.db.select(
        'SELECT * FROM session_compaction_operations WHERE session_id != ?',
        [parentId],
      ),
      isEmpty,
    );
  });

  test('rolls back the child when copied history cannot commit', () {
    final parentId = seedThreeTurns();
    state.db.execute('''
      CREATE TRIGGER fail_fork_copy AFTER INSERT ON messages
      WHEN NEW.session_id != '$parentId'
      BEGIN
        SELECT RAISE(ABORT, 'fork copy failed');
      END;
    ''');

    final result = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-fail',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    expect(result.outcome, SessionForkOutcome.failed);
    expect(sessions.getAllSessions(), hasLength(1));
    expect(sessions.getSession(parentId)!.messages, hasLength(8));
  });

  test(
    'repairs a legacy cloned boundary so projection and the next compaction keep the first retained message',
    () {
      final parentId = seedThreeTurns();
      final db = SessionDB.fromState(state);
      final parentRows = db.getPersistedMessages(parentId);
      int parentRowId(String messageId) => parentRows
          .singleWhere(
            (entry) =>
                MessageHistoryIdentity.read(entry.message).messageId ==
                messageId,
          )
          .rowId;

      _insertCompaction(
        state,
        id: 'compact-earlier',
        sessionId: parentId,
        status: 'completed',
        sourceStart: parentRowId('m-u1'),
        sourceEnd: parentRowId('m-u1'),
        tailStart: parentRowId('m-a1'),
        tailEnd: parentRowId('m-a1'),
        startedAt: '2026-08-30T00:01:00Z',
        completedAt: '2026-08-30T00:01:01Z',
        summaryGoal: 'earlier goal',
      );
      _insertCompaction(
        state,
        id: 'compact-latest',
        sessionId: parentId,
        status: 'completed',
        sourceStart: parentRowId('m-u1'),
        sourceEnd: parentRowId('m-a1'),
        tailStart: parentRowId('m-u2'),
        tailEnd: parentRowId('m-tool-res'),
        startedAt: '2026-08-30T00:02:00Z',
        completedAt: '2026-08-30T00:02:01Z',
        summaryGoal: 'latest goal',
      );

      final result = fork.fork(
        sourceSessionId: parentId,
        requestId: 'fork-legacy-boundary',
        targetMessageId: 'm-a2',
        targetTurnId: 'turn-2',
      );
      expect(result.outcome, SessionForkOutcome.accepted);
      final childId = result.child!.sessionId;
      final childRows = db.getPersistedMessages(childId);
      int childRowForOrigin(String originMessageId) => childRows
          .singleWhere(
            (entry) =>
                MessageHistoryIdentity.read(entry.message).originMessageId ==
                originMessageId,
          )
          .rowId;
      final legacyCloneId = _cloneIdForGoal(state, childId, 'latest goal');

      // The old fork map stored the row after each copied message, so every
      // endpoint of this clone points one row late. This is the stored shape
      // the repair must resolve from the source operation.
      _storeOneRowLate(state, compactionId: legacyCloneId, sessionId: childId);

      final boundaries = CompactionBoundaryRepository(
        state,
        SessionHistoryRevisionRepository(state),
      );
      const selector = CompactionTailSelector();
      final timeline = [
        for (final entry in childRows)
          IndexedConversationMessage(
            rowId: entry.rowId,
            message: entry.message,
          ),
      ];
      CompactionOperationRecord? clone() {
        final active = boundaries.listCompletedForSession(childId);
        for (final entry in active) {
          if (entry.compactionId == legacyCloneId) return entry;
        }
        return null;
      }

      final brokenProjection = ModelProjectionBuilder(
        sessions: db,
        boundaries: boundaries,
      ).buildForSession(childId);
      expect(
        brokenProjection.conversationMessages.map((message) => message.content),
        isNot(contains('two')),
        reason: 'a one-row-late tail start drops the first retained message',
      );
      expect(
        timeline[selector.sourceStartIndex(
          timeline: timeline,
          previousSourceEnd: clone()!.sourceRange,
        )].message.content,
        isNot('two'),
        reason: 'a one-row-late source end makes the next compaction skip it',
      );

      ForkCompactionEndpointRepair.apply(state.db);

      final repaired = clone()!;
      expect(repaired.sourceRange.start.rowId, childRowForOrigin('m-u1'));
      expect(repaired.sourceRange.end.rowId, childRowForOrigin('m-a1'));
      expect(repaired.retainedTailRange.start.rowId, childRowForOrigin('m-u2'));
      expect(
        repaired.retainedTailRange.end.rowId,
        childRowForOrigin('m-tool-res'),
      );
      expect(
        timeline[selector.sourceStartIndex(
          timeline: timeline,
          previousSourceEnd: repaired.sourceRange,
        )].message.content,
        'two',
      );
      final repairedProjection = ModelProjectionBuilder(
        sessions: db,
        boundaries: boundaries,
      ).buildForSession(childId);
      expect(
        repairedProjection.conversationMessages.map((message) => message.content),
        contains('two'),
      );
      expect(repairedProjection.activeBoundary?.compactionId, legacyCloneId);
      expect(
        repaired.retainedTailEndFingerprint,
        CompactionMessageAnchor.fingerprint(
          childRows
              .singleWhere(
                (entry) => entry.rowId == repaired.retainedTailRange.end.rowId,
              )
              .message,
        ),
      );

      final afterFirstRun = _compactionRows(state);
      ForkCompactionEndpointRepair.apply(state.db);
      expect(_compactionRows(state), afterFirstRun, reason: 'idempotent');
    },
  );

  test('leaves an already-correct clone and a child-owned operation untouched', () {
    final parentId = seedThreeTurns();
    final db = SessionDB.fromState(state);
    final parentRows = db.getPersistedMessages(parentId);
    int parentRowId(String messageId) => parentRows
        .singleWhere(
          (entry) =>
              MessageHistoryIdentity.read(entry.message).messageId == messageId,
        )
        .rowId;
    _insertCompaction(
      state,
      id: 'compact-parent',
      sessionId: parentId,
      status: 'completed',
      sourceStart: parentRowId('m-u1'),
      sourceEnd: parentRowId('m-a1'),
      tailStart: parentRowId('m-u2'),
      tailEnd: parentRowId('m-tool-res'),
      startedAt: '2026-08-30T00:01:00Z',
      completedAt: '2026-08-30T00:01:01Z',
      summaryGoal: 'copied goal',
    );

    final result = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-touch-guard',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    expect(result.outcome, SessionForkOutcome.accepted);
    final childId = result.child!.sessionId;
    final childRows = db.getPersistedMessages(childId);
    final childOwnStartedAt = DateTime.now()
        .toUtc()
        .add(const Duration(hours: 1));
    _insertCompaction(
      state,
      id: 'compact-child-own',
      sessionId: childId,
      status: 'completed',
      sourceStart: childRows[0].rowId,
      sourceEnd: childRows[1].rowId,
      tailStart: childRows[2].rowId,
      tailEnd: childRows[3].rowId,
      startedAt: childOwnStartedAt.toIso8601String(),
      completedAt: childOwnStartedAt
          .add(const Duration(minutes: 1))
          .toIso8601String(),
      summaryGoal: 'child own goal',
    );
    final cloneId = _cloneIdForGoal(state, childId, 'copied goal');

    final before = {
      for (final id in [cloneId, 'compact-child-own'])
        id: _compactionRow(state, id),
    };
    ForkCompactionEndpointRepair.apply(state.db);
    for (final id in [cloneId, 'compact-child-own']) {
      expect(_compactionRow(state, id), before[id]);
    }
  });

  test('invalidates a legacy clone after its parent session is deleted', () {
    final parentId = seedThreeTurns();
    final db = SessionDB.fromState(state);
    final parentRows = db.getPersistedMessages(parentId);
    int parentRowId(String messageId) => parentRows
        .singleWhere(
          (entry) =>
              MessageHistoryIdentity.read(entry.message).messageId == messageId,
        )
        .rowId;
    _insertCompaction(
      state,
      id: 'compact-parent-deleted',
      sessionId: parentId,
      status: 'completed',
      sourceStart: parentRowId('m-u1'),
      sourceEnd: parentRowId('m-a1'),
      tailStart: parentRowId('m-u2'),
      tailEnd: parentRowId('m-tool-res'),
      startedAt: '2026-08-30T00:01:00Z',
      completedAt: '2026-08-30T00:01:01Z',
      summaryGoal: 'deleted parent goal',
    );
    final result = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-parent-deleted',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    expect(result.outcome, SessionForkOutcome.accepted);
    final childId = result.child!.sessionId;
    final cloneId = _cloneIdForGoal(state, childId, 'deleted parent goal');
    _storeOneRowLate(state, compactionId: cloneId, sessionId: childId);

    sessions.deleteSession(parentId);
    ForkCompactionEndpointRepair.apply(state.db);

    final boundaries = CompactionBoundaryRepository(
      state,
      SessionHistoryRevisionRepository(state),
    );
    final invalidated = boundaries.findById(cloneId)!;
    expect(
      invalidated.supersededByTurnId,
      ForkCompactionEndpointRepair.invalidationMarker,
    );
    expect(boundaries.listCompletedForSession(childId), isEmpty);
    final projection = ModelProjectionBuilder(
      sessions: db,
      boundaries: boundaries,
    ).buildForSession(childId);
    expect(
      projection.conversationMessages.map((message) => message.content),
      containsAll(['one', 'two', 'second final']),
    );
  });

  test('invalidates a clone whose source operation no longer exists', () {
    final parentId = seedThreeTurns();
    final db = SessionDB.fromState(state);
    final parentRows = db.getPersistedMessages(parentId);
    int parentRowId(String messageId) => parentRows
        .singleWhere(
          (entry) =>
              MessageHistoryIdentity.read(entry.message).messageId == messageId,
        )
        .rowId;
    _insertCompaction(
      state,
      id: 'compact-doomed',
      sessionId: parentId,
      status: 'completed',
      sourceStart: parentRowId('m-u1'),
      sourceEnd: parentRowId('m-a1'),
      tailStart: parentRowId('m-u2'),
      tailEnd: parentRowId('m-tool-res'),
      startedAt: '2026-08-30T00:01:00Z',
      completedAt: '2026-08-30T00:01:01Z',
      summaryGoal: 'orphan goal',
    );
    final result = fork.fork(
      sourceSessionId: parentId,
      requestId: 'fork-orphan-source',
      targetMessageId: 'm-a2',
      targetTurnId: 'turn-2',
    );
    expect(result.outcome, SessionForkOutcome.accepted);
    final childId = result.child!.sessionId;
    final boundaries = CompactionBoundaryRepository(
      state,
      SessionHistoryRevisionRepository(state),
    );
    final cloneId = _cloneIdForGoal(state, childId, 'orphan goal');
    expect(boundaries.listCompletedForSession(childId), hasLength(1));
    // A copy from before the verification mark: a copy known sound is kept.
    _clearForkCopyMark(state, cloneId);

    state.db.execute(
      'DELETE FROM session_compaction_operations WHERE session_id = ?',
      [parentId],
    );
    ForkCompactionEndpointRepair.apply(state.db);

    final invalidated = boundaries.findById(cloneId)!;
    expect(
      invalidated.supersededByTurnId,
      ForkCompactionEndpointRepair.invalidationMarker,
    );
    expect(boundaries.listCompletedForSession(childId), isEmpty);
    final projection = ModelProjectionBuilder(
      sessions: db,
      boundaries: boundaries,
    ).buildForSession(childId);
    expect(projection.usesCompactionBoundary, isFalse);
    expect(
      projection.conversationMessages.map((message) => message.content),
      containsAll(['one', 'two', 'second final']),
    );
  });

  test(
    'skips repair for a conversation with an unreadable message row and leaves it unchanged',
    () {
      final parentId = seedThreeTurns();
      final db = SessionDB.fromState(state);
      final parentRows = db.getPersistedMessages(parentId);
      int parentRowId(String messageId) => parentRows
          .singleWhere(
            (entry) =>
                MessageHistoryIdentity.read(entry.message).messageId ==
                messageId,
          )
          .rowId;
      _insertCompaction(
        state,
        id: 'compact-unreadable-parent',
        sessionId: parentId,
        status: 'completed',
        sourceStart: parentRowId('m-u1'),
        sourceEnd: parentRowId('m-a1'),
        tailStart: parentRowId('m-u2'),
        tailEnd: parentRowId('m-tool-res'),
        startedAt: '2026-08-30T00:01:00Z',
        completedAt: '2026-08-30T00:01:01Z',
        summaryGoal: 'unreadable goal one',
      );
      _insertCompaction(
        state,
        id: 'compact-unreadable-parent-2',
        sessionId: parentId,
        status: 'completed',
        sourceStart: parentRowId('m-u1'),
        sourceEnd: parentRowId('m-a1'),
        tailStart: parentRowId('m-u2'),
        tailEnd: parentRowId('m-a2'),
        startedAt: '2026-08-30T00:02:00Z',
        completedAt: '2026-08-30T00:02:01Z',
        summaryGoal: 'unreadable goal two',
      );

      final broken = fork.fork(
        sourceSessionId: parentId,
        requestId: 'fork-unreadable-broken',
        targetMessageId: 'm-a3',
        targetTurnId: 'turn-3',
      );
      final healthy = fork.fork(
        sourceSessionId: parentId,
        requestId: 'fork-unreadable-healthy',
        targetMessageId: 'm-a3',
        targetTurnId: 'turn-3',
      );
      expect(broken.outcome, SessionForkOutcome.accepted);
      expect(healthy.outcome, SessionForkOutcome.accepted);
      final brokenChildId = broken.child!.sessionId;
      final healthyChildId = healthy.child!.sessionId;

      final brokenClone1 = _cloneIdForGoal(
        state,
        brokenChildId,
        'unreadable goal one',
      );
      final brokenClone2 = _cloneIdForGoal(
        state,
        brokenChildId,
        'unreadable goal two',
      );
      final healthyClone = _cloneIdForGoal(
        state,
        healthyChildId,
        'unreadable goal one',
      );
      final expectedHealthy = _compactionRow(state, healthyClone);
      _storeOneRowLate(state, compactionId: brokenClone1, sessionId: brokenChildId);
      _storeOneRowLate(state, compactionId: brokenClone2, sessionId: brokenChildId);
      _storeOneRowLate(state, compactionId: healthyClone, sessionId: healthyChildId);

      // Corrupt the row between clone1's tail end and clone2's tail end so a
      // per-session rollback is also exercised, and include a non-JSON payload
      // sentinel to ensure no content leaks to logs.
      const secretSentinel = 'secret-unreadable-payload-marker';
      final brokenTail2 = state.db
          .select(
            'SELECT tail_end_message_id FROM session_compaction_operations '
            'WHERE compaction_id = ?',
            [brokenClone2],
          )
          .single['tail_end_message_id'] as int;
      state.db.execute(
        'UPDATE messages SET data = ? WHERE session_id = ? AND id = ?',
        ['{"role":"unknown_role","content":"$secretSentinel"', brokenChildId, brokenTail2 - 1],
      );

      final brokenOpsBefore = {
        brokenClone1: _compactionRow(state, brokenClone1),
        brokenClone2: _compactionRow(state, brokenClone2),
      };
      final brokenMessagesBefore = state.db
          .select(
            'SELECT id, data FROM messages WHERE session_id = ? ORDER BY id',
            [brokenChildId],
          )
          .map((row) => [row['id'], row['data']])
          .toList();

      final warnings = <String>[];
      final sub = Logger('ForkCompactionEndpointRepair').onRecord.listen((rec) {
        if (rec.level >= Level.WARNING) warnings.add(rec.message);
      });
      addTearDown(sub.cancel);

      ForkCompactionEndpointRepair.apply(state.db);

      expect(_compactionRow(state, brokenClone1), brokenOpsBefore[brokenClone1]);
      expect(_compactionRow(state, brokenClone2), brokenOpsBefore[brokenClone2]);
      expect(
        state.db
            .select(
              'SELECT id, data FROM messages WHERE session_id = ? ORDER BY id',
              [brokenChildId],
            )
            .map((row) => [row['id'], row['data']])
            .toList(),
        brokenMessagesBefore,
      );
      expect(
        _compactionRow(state, healthyClone)['tail_end_message_id'],
        expectedHealthy['tail_end_message_id'],
        reason: 'a sibling healthy conversation is still repaired',
      );
      expect(warnings, hasLength(1));
      expect(warnings.single, isNot(contains(secretSentinel)));
      expect(warnings.single, isNot(contains('unknown_role')));

      // Valid JSON with an invalid message schema (ArgumentError) must also
      // be skipped without leaking content.
      state.db.execute(
        'UPDATE messages SET data = ? WHERE session_id = ? AND id = ?',
        ['{"role":"unknown_role","content":"$secretSentinel"}', brokenChildId, brokenTail2 - 1],
      );
      warnings.clear();
      ForkCompactionEndpointRepair.apply(state.db);
      expect(_compactionRow(state, brokenClone1), brokenOpsBefore[brokenClone1]);
      expect(_compactionRow(state, brokenClone2), brokenOpsBefore[brokenClone2]);
      expect(warnings, hasLength(1));
      expect(warnings.single, isNot(contains(secretSentinel)));
      expect(warnings.single, isNot(contains('unknown_role')));
    },
  );

  test('does not check a sound fork copy on a second startup', () {
    final ids = forkCompactedConversation(requestId: 'fork-second-open');
    final before = _compactionRow(state, ids.cloneId);

    // A second startup would re-check the copy; with the source operation gone
    // that check could only invalidate it.
    state.db.execute(
      'DELETE FROM session_compaction_operations WHERE session_id = ?',
      [ids.parentId],
    );
    ForkCompactionEndpointRepair.apply(state.db);

    expect(_compactionRow(state, ids.cloneId), before);
  });

  test('keeps a sound fork copy after the original conversation is deleted', () {
    final ids = forkCompactedConversation(requestId: 'fork-original-deleted');

    sessions.deleteSession(ids.parentId);
    ForkCompactionEndpointRepair.apply(state.db);

    final boundaries = CompactionBoundaryRepository(
      state,
      SessionHistoryRevisionRepository(state),
    );
    expect(boundaries.findById(ids.cloneId)!.supersededByTurnId, isNull);
    expect(boundaries.listCompletedForSession(ids.childId), hasLength(1));
  });

  test('repairs a wrong fork copy once and never cancels it again', () {
    final ids = forkCompactedConversation(requestId: 'fork-wrong-once');
    _storeOneRowLate(state, compactionId: ids.cloneId, sessionId: ids.childId);

    ForkCompactionEndpointRepair.apply(state.db);

    final repaired = _compactionRow(state, ids.cloneId);
    expect(repaired['superseded_by_turn_id'], isNull);
    expect(_forkCopyMark(state, ids.cloneId), 1);
    state.db.execute(
      'DELETE FROM session_compaction_operations WHERE session_id = ?',
      [ids.parentId],
    );
    ForkCompactionEndpointRepair.apply(state.db);
    expect(_compactionRow(state, ids.cloneId), repaired);
  });

  test('invalidates an unprovable fork copy once', () {
    final ids = forkCompactedConversation(requestId: 'fork-unprovable-once');
    _storeOneRowLate(state, compactionId: ids.cloneId, sessionId: ids.childId);
    state.db.execute(
      'DELETE FROM session_compaction_operations WHERE session_id = ?',
      [ids.parentId],
    );

    ForkCompactionEndpointRepair.apply(state.db);

    final invalidated = _compactionRow(state, ids.cloneId);
    expect(
      invalidated['superseded_by_turn_id'],
      ForkCompactionEndpointRepair.invalidationMarker,
    );
    ForkCompactionEndpointRepair.apply(state.db);
    expect(_compactionRow(state, ids.cloneId), invalidated);
  });

  test('marks a fork copy at creation', () {
    final ids = forkCompactedConversation(requestId: 'fork-marked');

    expect(_forkCopyMark(state, ids.cloneId), 1);
  });

  test('checks a pre-change database once and never again', () {
    final ids = forkCompactedConversation(requestId: 'fork-pre-change');
    _clearForkCopyMark(state, ids.cloneId);

    ForkCompactionEndpointRepair.apply(state.db);

    expect(_forkCopyMark(state, ids.cloneId), 1);
    final checked = _compactionRow(state, ids.cloneId);
    state.db.execute(
      'DELETE FROM session_compaction_operations WHERE session_id = ?',
      [ids.parentId],
    );
    ForkCompactionEndpointRepair.apply(state.db);
    expect(_compactionRow(state, ids.cloneId), checked);
  });
}

void _insertCompaction(
  AgentStateDatabase state, {
  required String id,
  required String sessionId,
  required String status,
  required int sourceStart,
  required int sourceEnd,
  required int tailStart,
  required int tailEnd,
  required String startedAt,
  required String? completedAt,
  String? summaryGoal,
}) {
  final completed = status == 'completed';
  final failed = status == 'failed';
  state.db.execute(
    '''
    INSERT INTO session_compaction_operations (
      compaction_id, session_id, trigger, status,
      source_history_revision,
      source_start_message_id, source_end_message_id,
      tail_start_message_id, tail_end_message_id,
      provider_instance_id, model_id, template_id, protocol,
      normalized_base_url, config_revision, credential_revision,
      context_window_tokens, effective_input_budget_tokens,
      auto_threshold_tokens, estimated_request_tokens_before,
      estimated_request_tokens_after, before_measurement_kind,
      retained_tail_tokens, duration_ms, internal_summary_json,
      failure_reason, started_at, completed_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''',
    [
      id,
      sessionId,
      'manual',
      status,
      0,
      sourceStart,
      sourceEnd,
      tailStart,
      tailEnd,
      'provider',
      'model',
      'template',
      'test',
      'https://example.invalid',
      1,
      1,
      if (completed) 1000 else null,
      if (completed) 900 else null,
      if (completed) 800 else null,
      if (completed) 700 else null,
      if (completed) 200 else null,
      'estimated',
      if (completed) 100 else null,
      if (completed) 10 else null,
      if (completed)
        jsonEncode({
          'currentGoal': summaryGoal,
          'constraints': 'preserve constraints',
        })
      else
        null,
      if (failed) 'interrupted' else null,
      startedAt,
      completedAt,
    ],
  );
}

Message _user(String id, String turnId, String content) {
  return Message(
    role: MessageRole.user,
    content: content,
    metadata: {
      'message_id': id,
      'turn_id': turnId,
      'request_id': 'req-$id',
      'input_kind': MessageHistoryIdentity.rootTurn,
    },
  );
}

Message _assistant(String id, String turnId, String content) {
  return Message(
    role: MessageRole.assistant,
    content: content,
    finishReason: LLMFinishReason.stop,
    metadata: {'message_id': id, 'turn_id': turnId},
  );
}

/// The cloned operation carrying [goal] in its stored summary.
String _cloneIdForGoal(
  AgentStateDatabase state,
  String sessionId,
  String goal,
) => state.db.select(
  'SELECT compaction_id FROM session_compaction_operations '
  'WHERE session_id = ? AND internal_summary_json LIKE ?',
  [sessionId, '%$goal%'],
).single['compaction_id'] as String;

/// Rewrites a clone to the shape the old fork map stored: every endpoint names
/// the row after the copied message, and the anchor describes that shifted tail
/// end because the old code derived it from the same wrong row. It also clears
/// the verification mark, because a row in that shape predates the mark.
void _storeOneRowLate(
  AgentStateDatabase state, {
  required String compactionId,
  required String sessionId,
}) {
  _clearForkCopyMark(state, compactionId);
  final row = state.db.select(
    'SELECT * FROM session_compaction_operations WHERE compaction_id = ?',
    [compactionId],
  ).single;
  final sourceStart = (row['source_start_message_id'] as int) + 1;
  final sourceEnd = (row['source_end_message_id'] as int) + 1;
  final tailStart = (row['tail_start_message_id'] as int) + 1;
  final tailEnd = (row['tail_end_message_id'] as int) + 1;
  final anchor = CompactionMessageAnchorLocator.locate(
    state.db,
    sessionId,
    tailEnd,
  );
  state.db.execute(
    'UPDATE session_compaction_operations SET source_start_message_id = ?, '
    'source_end_message_id = ?, tail_start_message_id = ?, '
    'tail_end_message_id = ?, tail_end_anchor_fingerprint = ?, '
    'tail_end_anchor_ordinal = ? WHERE compaction_id = ?',
    [
      sourceStart,
      sourceEnd,
      tailStart,
      tailEnd,
      anchor?.fingerprint,
      anchor?.occurrence,
      compactionId,
    ],
  );
}

Map<String, Object?> _compactionRow(AgentStateDatabase state, String id) {
  final row = state.db.select(
    'SELECT * FROM session_compaction_operations WHERE compaction_id = ?',
    [id],
  ).single;
  return {for (final key in row.keys) key: row[key]};
}

List<Map<String, Object?>> _compactionRows(AgentStateDatabase state) => [
  for (final row in state.db.select(
    'SELECT * FROM session_compaction_operations ORDER BY compaction_id',
  ))
    {for (final key in row.keys) key: row[key]},
];

/// Whether this database carries the durable fork-copy verification mark.
bool _hasForkCopyMark(AgentStateDatabase state) => state.db
    .select('PRAGMA table_info(session_compaction_operations)')
    .map((row) => row['name'])
    .contains('fork_copy_verified');

/// The durable fork-copy verification mark, or -1 when the column is absent
/// (a database shaped before Task 813).
int _forkCopyMark(AgentStateDatabase state, String compactionId) {
  if (!_hasForkCopyMark(state)) return -1;
  return state.db
          .select(
            'SELECT fork_copy_verified FROM session_compaction_operations '
            'WHERE compaction_id = ?',
            [compactionId],
          )
          .single['fork_copy_verified']
      as int;
}

/// Emulates a copy cloned before the durable mark existed.
void _clearForkCopyMark(AgentStateDatabase state, String compactionId) {
  if (!_hasForkCopyMark(state)) return;
  state.db.execute(
    'UPDATE session_compaction_operations SET fork_copy_verified = 0 '
    'WHERE compaction_id = ?',
    [compactionId],
  );
}
