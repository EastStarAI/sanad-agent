import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/llm_finish_reason.dart';
import 'package:sanad_agent/core/models/llm_provider_state.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_snapshot_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/db/runtime/session_work_item_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/terminal_commit_result.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:test/test.dart';

void main() {
  const sessionId = 'terminal-session';
  const workItemId = 'terminal-work';
  const runId = 'terminal-run';
  const generation = 2;
  late AgentStateDatabase state;
  late SessionWorkItemRepository workItems;
  late SessionExecutionStateCoordinator coordinator;

  void ownWork() {
    workItems.insertWorkItem(
      SessionWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        requestId: 'req-terminal',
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
  }

  setUp(() {
    state = AgentStateDatabase.inMemory();
    workItems = SessionWorkItemRepository(state);
    coordinator = SessionExecutionStateCoordinator(
      state: state,
      workItems: workItems,
      snapshots: SessionExecutionSnapshotRepository(state),
    );
    state.db.execute(
      '''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES (?, ?, ?, ?)
      ''',
      [sessionId, 'model', '2026-09-14', '2026-09-14'],
    );
    state.db.execute(
      '''
      INSERT INTO messages (session_id, data, message_id, turn_id, history_status, input_kind, request_id)
      VALUES (?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        sessionId,
        '{"role":"user","content":"hello","metadata":{"request_id":"req-terminal","message_id":"root-1","turn_id":"turn-1","input_kind":"root_turn","history_status":"active"}}',
        'root-1',
        'turn-1',
        'active',
        'root_turn',
        'req-terminal',
      ],
    );
    ownWork();
  });

  tearDown(() {
    getIt.reset();
    SessionManager.resetForTesting();
    state.dispose();
  });

  test('inserts one terminal assistant with explicit revision result', () {
    final result = coordinator.commitTerminalResult(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      assistantResult: Message(
        role: MessageRole.assistant,
        content: 'done',
        metadata: {'run_id': runId, 'model': 'm'},
      ),
    );
    expect(result.outcome, TerminalCommitOutcome.committed);
    expect(result.mode, TerminalCommitMode.inserted);
    expect(result.baseRevision, 0);
    expect(result.committedRevision, 1);
    expect(result.committedAssistant?.content, 'done');
    expect(result.targetMessageId, isNull);
    expect(
      workItems.findWorkItem(workItemId)?.state,
      SessionWorkState.completed,
    );
    final rows = state.db.select(
      "SELECT * FROM messages WHERE session_id = ? AND json_extract(data, '\$.role') = 'assistant'",
      [sessionId],
    );
    expect(rows.length, 1);
  });

  test('stamps the exact final assistant row identity', () {
    final existing = MessageHistoryIdentity.persist(
      state.db,
      sessionId,
      Message(
        role: MessageRole.assistant,
        content: '',
        metadata: {
          'message_id': 'final-1',
          'run_id': runId,
          'turn_id': 'turn-1',
          'history_status': 'active',
        },
      ),
    );
    final result = coordinator.commitTerminalResult(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      assistantResult: Message(
        role: MessageRole.assistant,
        content: 'final text',
        metadata: {'run_id': runId, 'model': 'm'},
      ),
    );
    expect(result.outcome, TerminalCommitOutcome.committed);
    expect(result.mode, TerminalCommitMode.stamped);
    expect(result.targetMessageId, 'final-1');
    expect(result.committedAssistant?.content, 'final text');
    final rows = state.db.select(
      "SELECT * FROM messages WHERE session_id = ? AND json_extract(data, '\$.role') = 'assistant'",
      [sessionId],
    );
    expect(rows.length, 1);
    final stored = MessageHistoryIdentity.fromRow(rows.single);
    expect(MessageHistoryIdentity.read(stored).messageId, 'final-1');
    expect(stored.metadata?['terminal_work_item_id'], workItemId);
    expect(MessageHistoryIdentity.read(existing).messageId, 'final-1');
  });

  test('preserves rich final-row fields while merging committed metadata', () {
    final existing = MessageHistoryIdentity.persist(
      state.db,
      sessionId,
      Message(
        role: MessageRole.assistant,
        content: 'streamed draft',
        thought: 'hidden thought',
        reasoning: 'reasoning text',
        providerState: const LLMProviderState(
          namespace: 'test-provider',
          issuer: 'issuer-1',
          data: {'token': 'state-1'},
        ),
        finishReason: LLMFinishReason.stop,
        metadata: {
          'message_id': 'rich-final',
          'run_id': runId,
          'turn_id': 'turn-1',
          'history_status': 'active',
          'model_step_id': 'step-1',
        },
      ),
    );
    final result = coordinator.commitTerminalResult(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      assistantResult: Message(
        role: MessageRole.assistant,
        content: 'final rendered text',
        metadata: const {
          'run_id': runId,
          'model': 'gpt-test',
          'usage': {'output_tokens': 12},
          'context_usage': {'window': 1000},
        },
      ),
    );

    expect(result.outcome, TerminalCommitOutcome.committed);
    expect(result.mode, TerminalCommitMode.stamped);
    expect(result.changed, isTrue);
    expect(result.baseRevision, 0);
    expect(result.committedRevision, 1);
    expect(result.targetMessageId, 'rich-final');
    final committed = result.committedAssistant!;
    expect(committed.content, 'final rendered text');
    expect(committed.thought, 'hidden thought');
    expect(committed.reasoning, 'reasoning text');
    expect(committed.providerState?.toJson(), {
      'namespace': 'test-provider',
      'issuer': 'issuer-1',
      'data': {'token': 'state-1'},
    });
    expect(committed.finishReason, LLMFinishReason.stop);
    expect(committed.metadata?['model_step_id'], 'step-1');
    expect(committed.metadata?['model'], 'gpt-test');
    expect(committed.metadata?['usage'], {'output_tokens': 12});
    expect(committed.metadata?['terminal_work_item_id'], workItemId);
    expect(committed.metadata?['terminal_generation'], generation);
    expect(
      MessageHistoryIdentity.read(existing).messageId,
      MessageHistoryIdentity.read(committed).messageId,
    );
  });

  test('idempotent exact-row commit reports changed false without a revision bump', () {
    MessageHistoryIdentity.persist(
      state.db,
      sessionId,
      Message(
        role: MessageRole.assistant,
        content: 'same final',
        metadata: {
          'message_id': 'same-final',
          'run_id': runId,
          'turn_id': 'turn-1',
          'history_status': 'active',
          'terminal_work_item_id': workItemId,
          'terminal_generation': generation,
        },
      ),
    );
    state.db.execute(
      'UPDATE sessions SET history_revision = 4 WHERE session_id = ?',
      [sessionId],
    );

    final result = coordinator.commitTerminalResult(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      assistantResult: Message(
        role: MessageRole.assistant,
        content: 'same final',
        metadata: const {'run_id': runId},
      ),
    );

    expect(result.outcome, TerminalCommitOutcome.committed);
    expect(result.mode, TerminalCommitMode.stamped);
    expect(result.changed, isFalse);
    expect(result.baseRevision, 4);
    expect(result.committedRevision, 4);
    expect(result.targetMessageId, 'same-final');
    final revision = state.db
        .select(
          'SELECT history_revision FROM sessions WHERE session_id = ?',
          [sessionId],
        )
        .first['history_revision'];
    expect(revision, 4);
  });

  test('empty response still inserts one terminal row', () {
    final result = coordinator.commitTerminalResult(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      assistantResult: Message(
        role: MessageRole.assistant,
        content: '',
        metadata: const {'run_id': runId},
      ),
    );
    expect(result.outcome, TerminalCommitOutcome.committed);
    expect(result.mode, TerminalCommitMode.inserted);
    expect(result.changed, isTrue);
    expect(result.committedAssistant?.content, '');
    expect(result.committedAssistant?.metadata?['terminal_work_item_id'], workItemId);
  });

  test('blocked recovery-owned work commits no terminal row', () {
    workItems.transitionWorkItemState(
      workItemId: workItemId,
      fromState: SessionWorkState.running,
      toState: SessionWorkState.blocked,
    );
    final result = coordinator.commitTerminalResult(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      assistantResult: Message(
        role: MessageRole.assistant,
        content: 'must not land',
      ),
    );
    expect(result.outcome, TerminalCommitOutcome.recoveryOwnsState);
    expect(result.isCommitted, isFalse);
    expect(result.changed, isFalse);
    final rows = state.db.select(
      "SELECT COUNT(*) AS c FROM messages WHERE session_id = ? AND json_extract(data, '\$.role') = 'assistant'",
      [sessionId],
    );
    expect(rows.first['c'], 0);
    expect(workItems.findWorkItem(workItemId)?.state, SessionWorkState.blocked);
  });

  test('newest tool assistant prevents stamping an older same-run assistant', () {
    MessageHistoryIdentity.persist(
      state.db,
      sessionId,
      Message(
        role: MessageRole.assistant,
        content: 'older answer',
        metadata: {
          'message_id': 'older-answer',
          'run_id': runId,
          'turn_id': 'turn-1',
          'history_status': 'active',
        },
      ),
    );
    MessageHistoryIdentity.persist(
      state.db,
      sessionId,
      Message(
        role: MessageRole.assistant,
        content: 'calling tool',
        toolCalls: [ToolCall(id: 'call-2', name: 'tool', arguments: {})],
        metadata: {
          'message_id': 'tool-newest',
          'run_id': runId,
          'turn_id': 'turn-1',
          'history_status': 'active',
        },
      ),
    );
    final result = coordinator.commitTerminalResult(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      assistantResult: Message(
        role: MessageRole.assistant,
        content: 'new final after tool',
        metadata: const {'run_id': runId},
      ),
    );
    expect(result.outcome, TerminalCommitOutcome.committed);
    expect(result.mode, TerminalCommitMode.inserted);
    expect(result.targetMessageId, isNull);
    final rows = state.db.select(
      "SELECT * FROM messages WHERE session_id = ? AND json_extract(data, '\$.role') = 'assistant' ORDER BY id ASC",
      [sessionId],
    );
    expect(rows.length, 3);
    final older = MessageHistoryIdentity.fromRow(rows[0]);
    expect(older.metadata?['terminal_work_item_id'], isNull);
    expect(MessageHistoryIdentity.read(older).messageId, 'older-answer');
    final tool = MessageHistoryIdentity.fromRow(rows[1]);
    expect(tool.toolCalls?.single.id, 'call-2');
    expect(tool.metadata?['terminal_work_item_id'], isNull);
  });

  test('never overwrites or stamps a tool assistant row', () {
    final tool = MessageHistoryIdentity.persist(
      state.db,
      sessionId,
      Message(
        role: MessageRole.assistant,
        content: 'call',
        toolCalls: [ToolCall(id: 'call-1', name: 'tool', arguments: {})],
        metadata: {
          'message_id': 'tool-assistant',
          'run_id': runId,
          'turn_id': 'turn-1',
          'history_status': 'active',
        },
      ),
    );
    final result = coordinator.commitTerminalResult(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
      assistantResult: Message(
        role: MessageRole.assistant,
        content: 'final after tool',
        metadata: {'run_id': runId},
      ),
    );
    expect(result.outcome, TerminalCommitOutcome.committed);
    expect(result.mode, TerminalCommitMode.inserted);
    final rows = state.db.select(
      "SELECT * FROM messages WHERE session_id = ? AND json_extract(data, '\$.role') = 'assistant' ORDER BY id ASC",
      [sessionId],
    );
    expect(rows.length, 2);
    final preserved = MessageHistoryIdentity.fromRow(rows.first);
    expect(preserved.content, 'call');
    expect(preserved.toolCalls?.first.id, 'call-1');
    expect(preserved.metadata?['terminal_work_item_id'], isNull);
    expect(MessageHistoryIdentity.read(tool).messageId, 'tool-assistant');
  });
}
