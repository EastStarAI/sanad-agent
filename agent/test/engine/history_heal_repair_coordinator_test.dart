import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/engine/runtime/history_heal_repair_coordinator.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/session_message_repository.dart';
import 'package:test/test.dart';

void main() {
  const sessionId = 'heal-session';
  const workItemId = 'heal-work';
  const runId = 'heal-run';
  const generation = 3;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persistedState;
  late SessionMessageRepository messages;
  late SessionHistoryRevisionRepository revisions;
  late HistoryHealRepairCoordinator coordinator;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    persistedState = PersistedRuntimeStateRepository.fromState(state);
    messages = SessionMessageRepository(state);
    revisions = SessionHistoryRevisionRepository(state);
    coordinator = HistoryHealRepairCoordinator(
      state: state,
      persistedState: persistedState,
    );
    state.db.execute(
      '''
      INSERT INTO sessions (session_id, model, created_at, updated_at, history_revision)
      VALUES (?, ?, ?, ?, ?)
      ''',
      [sessionId, 'model', '2026-09-14', '2026-09-14', 5],
    );
    persistedState.enqueueWorkItem(
      workItemId: workItemId,
      sessionId: sessionId,
      requestId: 'request-heal',
      state: SessionWorkState.running,
    );
    expect(
      persistedState.bindRunOwnership(
        sessionId: sessionId,
        workItemId: workItemId,
        runId: runId,
        generation: generation,
      ),
      isTrue,
    );
  });

  tearDown(() => state.dispose());

  Message orphanAssistant() => Message(
    role: MessageRole.assistant,
    toolCalls: [
      ToolCall(id: 'orphan', name: 'shell_execute', arguments: const {}),
    ],
  );

  HistoryHealRepairResult repair({int? expectedRevision, bool Function()? owner}) =>
      coordinator.repairIfNeeded(
        sessionId: sessionId,
        workItemId: workItemId,
        runId: runId,
        generation: generation,
        expectedHistoryRevision: expectedRevision ?? revisions.read(sessionId)!.value,
        isOwnerCurrent: owner,
      );

  test('persists the heal plan under owner and revision CAS', () {
    messages.replaceMessages(sessionId, [
      Message(role: MessageRole.user, content: 'u1'),
      orphanAssistant(),
      Message(role: MessageRole.user, content: 'u2'),
    ]);
    final before = messages.getPersistedMessages(sessionId);
    final beforeRevision = revisions.read(sessionId)!.value;

    final result = repair(expectedRevision: beforeRevision);

    expect(result.applied, isTrue);
    expect(result.conflict, isFalse);
    expect(result.insertedToolResults, 1);
    expect(result.historyRevision, greaterThan(beforeRevision));
    final after = messages.getPersistedMessages(sessionId);
    expect(after, hasLength(4));
    expect(after[2].message.toolCallId, 'orphan');
    expect(after[2].message.metadata?['reason'], 'daemon_interrupted');
    expect(after[0].rowId, before[0].rowId);
    expect(after[1].rowId, before[1].rowId);
  });

  test('stale expected revision rolls back with no write', () {
    messages.replaceMessages(sessionId, [orphanAssistant()]);
    final beforeRevision = revisions.read(sessionId)!.value;

    final result = repair(expectedRevision: beforeRevision - 1);

    expect(result.applied, isFalse);
    expect(result.conflict, isTrue);
    expect(revisions.read(sessionId)!.value, beforeRevision);
    expect(
      messages.getPersistedMessages(sessionId).single.message.toolCalls,
      hasLength(1),
    );
  });

  test('protection added without a history revision change is honored', () {
    messages.replaceMessages(sessionId, [orphanAssistant()]);
    final beforeRevision = revisions.read(sessionId)!.value;
    state.db.execute(
      '''
      INSERT INTO suspended_checkpoints (
        checkpoint_id, session_id, request_id, tool_call_id, tool_name,
        status, tool_arguments, permission_payload, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        'cp-1',
        sessionId,
        'suspended-request',
        'orphan',
        'shell_execute',
        'awaiting_permission',
        '{}',
        '{}',
        '2026-09-14',
        '2026-09-14',
      ],
    );
    expect(revisions.read(sessionId)!.value, beforeRevision);

    final result = repair(expectedRevision: beforeRevision);

    expect(result.applied, isFalse);
    expect(result.conflict, isFalse);
    expect(revisions.read(sessionId)!.value, beforeRevision);
    expect(
      messages.getPersistedMessages(sessionId).single.message.toolCalls,
      hasLength(1),
    );
  });

  test('owner loss or Stop discards the repair', () {
    messages.replaceMessages(sessionId, [orphanAssistant()]);
    final beforeRevision = revisions.read(sessionId)!.value;

    final result = repair(owner: () => false);

    expect(result.applied, isFalse);
    expect(result.conflict, isTrue);
    expect(revisions.read(sessionId)!.value, beforeRevision);
    expect(
      messages.getPersistedMessages(sessionId).single.message.toolCalls,
      hasLength(1),
    );
  });

  test('stale run generation cannot repair', () {
    messages.replaceMessages(sessionId, [orphanAssistant()]);
    final result = coordinator.repairIfNeeded(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: 'other-run',
      generation: generation,
      expectedHistoryRevision: revisions.read(sessionId)!.value,
    );
    expect(result.applied, isFalse);
    expect(result.conflict, isTrue);
  });

  test('late owner loss before the write check discards the repair', () {
    messages.replaceMessages(sessionId, [orphanAssistant()]);
    final beforeRevision = revisions.read(sessionId)!.value;
    var checks = 0;
    final result = repair(
      owner: () {
        checks++;
        return checks == 1;
      },
    );

    expect(checks, greaterThanOrEqualTo(2));
    expect(result.applied, isFalse);
    expect(result.conflict, isTrue);
    expect(revisions.read(sessionId)!.value, beforeRevision);
    expect(
      messages.getPersistedMessages(sessionId).single.message.toolCalls,
      hasLength(1),
    );
  });

  test('executing and deferred tools are refreshed as protection inside the transaction', () {
    messages.replaceMessages(sessionId, [orphanAssistant()]);
    final beforeRevision = revisions.read(sessionId)!.value;
    persistedState.transitionWorkItemState(
      workItemId: workItemId,
      fromState: SessionWorkState.running,
      toState: SessionWorkState.running,
      continuationMetadata: {
        'owner_run_id': runId,
        'owner_generation': generation,
        'currently_executing_tools': ['orphan'],
      },
    );
    final active = repair(expectedRevision: beforeRevision);
    expect(active.applied, isFalse);
    expect(active.conflict, isFalse);
    expect(revisions.read(sessionId)!.value, beforeRevision);
    expect(
      messages.getPersistedMessages(sessionId).single.message.toolCalls,
      hasLength(1),
    );

    persistedState.transitionWorkItemState(
      workItemId: workItemId,
      fromState: SessionWorkState.running,
      toState: SessionWorkState.running,
      continuationMetadata: {
        'owner_run_id': runId,
        'owner_generation': generation,
        'currently_executing_tools': <String>[],
        'deferred_tool_results': {
          'orphan': {
            'kind': 'sanad_dev_switch',
            'transaction_id': 'switch-1',
            'manifest_path': '/tmp/runtime-switch.json',
            'requester_session_id': sessionId,
            'requester_tool_call_id': 'orphan',
          },
        },
      },
    );
    final deferred = repair(expectedRevision: beforeRevision);
    expect(deferred.applied, isFalse);
    expect(deferred.conflict, isFalse);
    expect(revisions.read(sessionId)!.value, beforeRevision);
  });

  test('repairing one session leaves a forked sibling history untouched', () {
    const sourceSessionId = 'source-session';
    state.db.execute(
      '''
      INSERT INTO sessions (session_id, model, created_at, updated_at, history_revision)
      VALUES (?, ?, ?, ?, ?)
      ''',
      [sourceSessionId, 'model', '2026-09-14', '2026-09-14', 7],
    );
    messages.replaceMessages(sourceSessionId, [orphanAssistant()]);
    final sourceBefore = messages.getPersistedMessages(sourceSessionId);
    final sourceRevision = revisions.read(sourceSessionId)!.value;
    messages.replaceMessages(sessionId, [orphanAssistant()]);

    final result = repair();

    expect(result.applied, isTrue);
    final sourceAfter = messages.getPersistedMessages(sourceSessionId);
    expect(sourceAfter.length, sourceBefore.length);
    expect(
      MessageHistoryIdentity.read(sourceAfter.single.message).messageId,
      MessageHistoryIdentity.read(sourceBefore.single.message).messageId,
    );
    expect(revisions.read(sourceSessionId)!.value, sourceRevision);
  });

  test('clean history is a true no-op with no revision bump', () {
    messages.replaceMessages(sessionId, [
      Message(role: MessageRole.user, content: 'u1'),
      Message(role: MessageRole.assistant, content: 'a1'),
    ]);
    final beforeRevision = revisions.read(sessionId)!.value;
    final before = messages.getPersistedMessages(sessionId);

    final result = repair(expectedRevision: beforeRevision);

    expect(result.applied, isFalse);
    expect(result.conflict, isFalse);
    expect(revisions.read(sessionId)!.value, beforeRevision);
    expect(
      MessageHistoryIdentity.read(before.first.message).messageId,
      MessageHistoryIdentity.read(messages.getPersistedMessages(sessionId).first.message).messageId,
    );
  });
}
