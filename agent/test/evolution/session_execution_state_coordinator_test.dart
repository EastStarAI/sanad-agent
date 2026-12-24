import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/pending_input_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_snapshot_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/db/runtime/session_work_item_repository.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/suspended_checkpoint_repository.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:test/test.dart';

void main() {
  const sessionId = 'promotion-session';
  const workItemId = 'promotion-work';
  const runId = 'promotion-run';
  const generation = 7;
  const toolCallId = 'tool-1';
  late AgentStateDatabase state;
  late SessionWorkItemRepository workItems;
  late SuspendedCheckpointRepository checkpoints;
  late SessionExecutionStateCoordinator coordinator;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    workItems = SessionWorkItemRepository(state);
    checkpoints = SuspendedCheckpointRepository(state);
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
    coordinator.enqueueWorkItem(
      workItemId: workItemId,
      sessionId: sessionId,
      requestId: 'request',
      state: SessionWorkState.running,
    );
    expect(
      coordinator.bindRunOwnership(
        sessionId: sessionId,
        workItemId: workItemId,
        runId: runId,
        generation: generation,
      ),
      isTrue,
    );
  });

  tearDown(() => state.dispose());

  ToolExecutionResult richResult() => ToolExecutionResult(
    blocks: [
      ToolTextBlock(text: 'snapshot survives source deletion'),
      ToolImageBlock(
        dataBase64: base64.encode(const [4, 5, 6]),
        mimeType: 'image/png',
        width: 1,
        height: 1,
        detail: ToolImageDetail.high,
      ),
    ],
  );

  Message messageFor(ToolExecutionResult result) => Message(
    role: MessageRole.tool,
    toolCallId: toolCallId,
    toolResult: result,
    metadata: const {'tool_call_id': toolCallId, 'is_error': false},
  );

  void stage(ToolExecutionResult result) {
    final active = workItems.findActiveWorkItem(sessionId)!;
    final metadata = Map<String, dynamic>.from(active.continuationMetadata);
    metadata['completed_tool_results_v2'] = {
      toolCallId: {
        'schema_version': 2,
        'session_id': sessionId,
        'work_item_id': workItemId,
        'run_id': runId,
        'generation': generation,
        'tool_call_id': toolCallId,
        'result': result.toJson(),
      },
    };
    workItems.transitionWorkItemState(
      workItemId: workItemId,
      fromState: active.state,
      toState: active.state,
      continuationMetadata: metadata,
    );
  }

  int messageCount() =>
      state.db.select(
            'SELECT COUNT(*) AS count FROM messages WHERE session_id = ?',
            [sessionId],
          ).first['count']
          as int;

  void saveCheckpoint({String? session, String? callId}) {
    final owner = session ?? sessionId;
    final call = callId ?? toolCallId;
    final now = DateTime.utc(2026, 9, 14);
    checkpoints.saveSuspendedCheckpoint(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-$owner-$call',
        sessionId: owner,
        requestId: 'request-$owner-$call',
        toolCallId: call,
        toolName: 'shell_execute',
        status: 'decision_ready',
        toolArguments: const {},
        permissionPayload: const {},
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  bool hasCheckpoint({String? session, String? callId}) {
    final owner = session ?? sessionId;
    final call = callId ?? toolCallId;
    return checkpoints.listSuspendedCheckpoints().any(
      (checkpoint) =>
          checkpoint.sessionId == owner && checkpoint.toolCallId == call,
    );
  }

  test('crash-window promotion is atomic and exactly once', () {
    final result = richResult();
    stage(result);
    saveCheckpoint();

    // Crash-before-promotion state: the inline snapshot is durable while the
    // canonical history row and its revision are still absent.
    expect(messageCount(), 0);
    expect(
      workItems
          .findActiveWorkItem(sessionId)!
          .continuationMetadata['completed_tool_results_v2'],
      isNotNull,
    );

    expect(
      coordinator.promoteCompletedToolResult(
        sessionId: sessionId,
        workItemId: workItemId,
        runId: runId,
        generation: generation,
        toolCallId: toolCallId,
        historyMessage: messageFor(result),
      ),
      isTrue,
    );
    expect(messageCount(), 1);
    expect(SessionHistoryRevisionRepository(state).read(sessionId)!.value, 1);
    expect(
      workItems
          .findActiveWorkItem(sessionId)!
          .continuationMetadata['completed_tool_results_v2'],
      isNull,
    );

    // Crash-after-promotion retry observes the durable terminal and does not
    // append another message or revision.
    expect(
      coordinator.promoteCompletedToolResult(
        sessionId: sessionId,
        workItemId: workItemId,
        runId: runId,
        generation: generation,
        toolCallId: toolCallId,
        historyMessage: messageFor(result),
      ),
      isTrue,
    );
    expect(messageCount(), 1);
    expect(SessionHistoryRevisionRepository(state).read(sessionId)!.value, 1);
    expect(hasCheckpoint(), isFalse, reason: 'promotion removed its card');
  });

  test('a sibling session task with the same call id protects nothing', () {
    const sibling = 'promotion-sibling';
    state.db.execute(
      '''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES (?, ?, ?, ?)
      ''',
      [sibling, 'model', '2026-09-14', '2026-09-14'],
    );
    final now = DateTime.utc(2026, 9, 14);
    BackgroundToolTaskRepository(state).insertTask(
      BackgroundToolTaskRecord(
        taskId: 'task-sibling',
        sessionId: sibling,
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        runId: 'run-sibling',
        generation: 1,
        status: BackgroundToolTaskStatus.running,
        createdAt: now,
        updatedAt: now,
      ),
    );
    final result = richResult();
    stage(result);
    saveCheckpoint();
    saveCheckpoint(session: sibling);

    expect(
      coordinator.promoteCompletedToolResult(
        sessionId: sessionId,
        workItemId: workItemId,
        runId: runId,
        generation: generation,
        toolCallId: toolCallId,
        historyMessage: messageFor(result),
      ),
      isTrue,
    );

    expect(hasCheckpoint(), isFalse);
    expect(
      hasCheckpoint(session: sibling),
      isTrue,
      reason: "the sibling's own live task still owns its checkpoint",
    );
  });

  test('stale owner cannot consume or append a checkpoint', () {
    final result = richResult();
    stage(result);

    expect(
      coordinator.promoteCompletedToolResult(
        sessionId: sessionId,
        workItemId: workItemId,
        runId: 'stale-run',
        generation: generation,
        toolCallId: toolCallId,
        historyMessage: messageFor(result),
      ),
      isFalse,
    );
    expect(messageCount(), 0);
    expect(
      workItems
          .findActiveWorkItem(sessionId)!
          .continuationMetadata['completed_tool_results_v2'],
      isNotNull,
    );
  });

  test('promotion uses snapshot after its source changes or is deleted', () {
    final sourceDirectory = Directory.systemTemp.createTempSync(
      'sanad-rich-checkpoint-source-',
    );
    final source = File('${sourceDirectory.path}/image.png')
      ..writeAsBytesSync(const [4, 5, 6]);
    final stored = richResult();
    stage(stored);
    source.writeAsBytesSync(const [9, 9, 9]);
    final changed = ToolExecutionResult.text('changed source contents');

    expect(
      coordinator.promoteCompletedToolResult(
        sessionId: sessionId,
        workItemId: workItemId,
        runId: runId,
        generation: generation,
        toolCallId: toolCallId,
        historyMessage: messageFor(changed),
      ),
      isFalse,
    );
    expect(messageCount(), 0);
    source.deleteSync();
    expect(
      coordinator.promoteCompletedToolResult(
        sessionId: sessionId,
        workItemId: workItemId,
        runId: runId,
        generation: generation,
        toolCallId: toolCallId,
        historyMessage: messageFor(stored),
      ),
      isTrue,
    );
    final persisted = Message.fromJson(
      Map<String, dynamic>.from(
        jsonDecode(
              state.db.select(
                    'SELECT data FROM messages WHERE session_id = ?',
                    [sessionId],
                  ).single['data']
                  as String,
            )
            as Map,
      ),
    );
    expect(persisted.toolResult!.toJson(), stored.toJson());
    sourceDirectory.deleteSync(recursive: true);
  });

  group('manual owner authority', () {
    const manualSession = 'manual-session';
    final startedAt = DateTime.utc(2026, 12, 22, 10);

    setUp(() {
      state.db.execute(
        '''
        INSERT INTO sessions (session_id, model, created_at, updated_at)
        VALUES (?, ?, ?, ?)
        ''',
        [manualSession, 'model', '2026-12-22', '2026-12-22'],
      );
    });

    void setOwner(String requestId, {DateTime? started}) {
      coordinator.manualOwners.findActiveManualOwner = (sessionId) =>
          sessionId == manualSession
          ? (requestId: requestId, startedAt: started ?? startedAt)
          : null;
    }

    void clearOwner() =>
        coordinator.manualOwners.findActiveManualOwner = (_) => null;

    SessionExecutionSnapshotChange recompute({bool preserveStopping = false}) =>
        state.transaction(
          (tx) => coordinator.recomputeCommittedInTransaction(
            manualSession,
            tx,
            preserveStopping: preserveStopping,
          ),
        );

    test('a manual owner projects running with a null work item and '
        'the compact request id, start time and stop authority', () {
      setOwner('req-compact');

      final change = recompute();

      expect(change.changed, isTrue);
      expect(change.snapshot.state, SessionExecutionState.running);
      expect(change.snapshot.workItemId, isNull);
      expect(change.snapshot.requestId, 'req-compact');
      expect(change.snapshot.turnStartedAt, startedAt);
    });

    test('the manual owner change is published only after its transaction '
        'commits', () {
      setOwner('req-compact');
      final published = <SessionExecutionSnapshot>[];
      final subscription = coordinator.changes.listen(published.add);
      addTearDown(subscription.cancel);

      final change = state.transaction((tx) {
        final change = coordinator.recomputeCommittedInTransaction(
          manualSession,
          tx,
        );
        expect(published, isEmpty);
        return change;
      });
      coordinator.publishCommittedChange(change);

      expect(published, hasLength(1));
      expect(published.single.state, SessionExecutionState.running);
    });

    test('releasing the owner returns to idle without a second '
        'running projection', () {
      setOwner('req-compact');
      final published = <SessionExecutionState>[];
      final subscription = coordinator.changes.listen(
        (snapshot) => published.add(snapshot.state),
      );
      addTearDown(subscription.cancel);

      void recomputeAndPublish() {
        final change = recompute();
        coordinator.publishCommittedChange(change);
      }

      recomputeAndPublish();
      clearOwner();
      recomputeAndPublish();

      expect(published, [
        SessionExecutionState.running,
        SessionExecutionState.idle,
      ]);
    });

    test('stopping is preserved while the owner is captured and clears '
        'after the cancellation settles', () {
      setOwner('req-compact');
      state.transaction(
        (tx) => SessionExecutionSnapshotRepository(state).updateSnapshot(
          sessionId: manualSession,
          state: SessionExecutionState.stopping,
          transaction: tx,
        ),
      );

      expect(
        SessionExecutionSnapshotRepository(
          state,
        ).getSnapshot(manualSession).state,
        SessionExecutionState.stopping,
      );
      final preserved = recompute(preserveStopping: true);
      expect(preserved.changed, isFalse);
      expect(preserved.snapshot.state, SessionExecutionState.stopping);

      clearOwner();
      final settled = state.transaction(
        (tx) => coordinator.recomputeCommittedInTransaction(
          manualSession,
          tx,
          preserveStopping: false,
        ),
      );
      expect(settled.snapshot.state, SessionExecutionState.idle);
    });

    test('a newer owner is neither cleared nor replaced by the older one', () {
      setOwner('req-newer');

      final change = recompute();

      expect(change.snapshot.requestId, 'req-newer');
      expect(change.snapshot.state, SessionExecutionState.running);
    });

    test('idle only when no later work exists', () {
      setOwner('req-compact');
      coordinator.enqueueWorkItem(
        workItemId: 'queued-after-manual',
        sessionId: manualSession,
        requestId: 'req-queued',
        state: SessionWorkState.queued,
      );

      clearOwner();
      final change = recompute();

      expect(change.snapshot.state, SessionExecutionState.queued);
      expect(change.snapshot.workItemId, 'queued-after-manual');
    });
  });

  test(
    'queued promotion preserves ordered attachment ids from work payload',
    () {
      final payload = <String, dynamic>{
        'message': 'queued file',
        'eventMetadata': {
          'payload': {
            'attachment_ids': ['attachment-q1', 'attachment-q2'],
          },
        },
      };
      final pendingInputs = PendingInputRepository(state);
      final promotionCoordinator = SessionExecutionStateCoordinator(
        state: state,
        workItems: workItems,
        snapshots: SessionExecutionSnapshotRepository(state),
        pendingInputs: pendingInputs,
      );
      promotionCoordinator.enqueueWorkItem(
        workItemId: 'queued-attach',
        sessionId: sessionId,
        requestId: 'queued-attach-request',
        payload: payload,
      );
      final ids = queuedSteerAttachmentIds(payload);
      expect(ids, ['attachment-q1', 'attachment-q2']);
      final result = promotionCoordinator.promoteQueuedToPendingSteer(
        sessionId: sessionId,
        requestId: 'queued-attach-request',
        runId: runId,
        generation: generation,
        text: 'queued file',
        receivedAt: DateTime.utc(2026, 12, 17),
        attachmentIds: ids,
      );
      expect(result.outcome, QueueMutationOutcome.promoted);
      expect(result.pendingSteer!.attachmentIds, [
        'attachment-q1',
        'attachment-q2',
      ]);
    },
  );

  group('a live background task owns its waiting card', () {
    late SuspendedCheckpointRepository checkpoints;

    setUp(() {
      checkpoints = SuspendedCheckpointRepository(state);
    });

    void stageResult(String callId, ToolExecutionResult result) {
      final active = workItems.findActiveWorkItem(sessionId)!;
      final metadata = Map<String, dynamic>.from(active.continuationMetadata);
      final richResults = Map<String, dynamic>.from(
        metadata['completed_tool_results_v2'] as Map? ?? const {},
      );
      richResults[callId] = {
        'schema_version': 2,
        'session_id': sessionId,
        'work_item_id': workItemId,
        'run_id': runId,
        'generation': generation,
        'tool_call_id': callId,
        'result': result.toJson(),
      };
      metadata['completed_tool_results_v2'] = richResults;
      workItems.transitionWorkItemState(
        workItemId: workItemId,
        fromState: active.state,
        toState: active.state,
        continuationMetadata: metadata,
      );
    }

    /// The durable pair a waiting card leaves: its checkpoint and the moved
    /// call's live background record.
    void saveCard(String requestId, String callId, String toolName) {
      final now = DateTime.utc(2026, 12, 23);
      checkpoints.saveSuspendedCheckpoint(
        SuspendedCheckpoint(
          checkpointId: 'cp-$requestId',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: callId,
          toolName: toolName,
          status: 'awaiting_permission',
          toolArguments: const {},
          permissionPayload: const {},
          createdAt: now,
          updatedAt: now,
        ),
      );
      state.db.execute(
        '''
        INSERT INTO background_tool_tasks (
          task_id, session_id, tool_call_id, tool_name, run_id, generation,
          status, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, 'awaiting_user', ?, ?)
        ''',
        [
          'task-$callId',
          sessionId,
          callId,
          toolName,
          runId,
          generation,
          '2026-12-23',
          '2026-12-23',
        ],
      );
    }

    bool promote(String callId, ToolExecutionResult result) =>
        coordinator.promoteCompletedToolResult(
          sessionId: sessionId,
          workItemId: workItemId,
          runId: runId,
          generation: generation,
          toolCallId: callId,
          historyMessage: Message(
            role: MessageRole.tool,
            toolCallId: callId,
            toolResult: result,
            metadata: {'tool_call_id': callId, 'is_error': false},
          ),
        );

    test('a permission card survives the first-entry promotion', () {
      final result = ToolExecutionResult.text(
        'Still running in the background as task task-tool-1.',
      );
      stageResult(toolCallId, result);
      saveCard('permission-1', toolCallId, 'shell_execute');

      expect(promote(toolCallId, result), isTrue);

      expect(
        checkpoints.getSuspendedCheckpointByRequestId('permission-1'),
        isNotNull,
        reason: 'the card is the answer path of its still-live task',
      );
    });

    test('a permission card and a question card of one turn both survive', () {
      const permissionCall = 'tool-permission';
      const questionCall = 'tool-question';
      final permissionResult = ToolExecutionResult.text('moved permission');
      final questionResult = ToolExecutionResult.text('moved question');
      stageResult(permissionCall, permissionResult);
      stageResult(questionCall, questionResult);
      saveCard('permission-2', permissionCall, 'shell_execute');
      saveCard('question-2', questionCall, 'system_ask_user');

      expect(promote(permissionCall, permissionResult), isTrue);
      expect(promote(questionCall, questionResult), isTrue);

      expect(
        checkpoints.getSuspendedCheckpointByRequestId('permission-2'),
        isNotNull,
      );
      expect(
        checkpoints.getSuspendedCheckpointByRequestId('question-2'),
        isNotNull,
      );
    });
  });
}
