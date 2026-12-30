/// Plan 252ab: `background_tool_tasks` is the session-scoped durable record of
/// tool calls that moved to the background. It is additive to the agent-state
/// schema, its id is the primary key, and its status vocabulary is validated by
/// one transition graph in the owning repository.
library;

import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/suspended_checkpoint_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadTestHome();

  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late BackgroundToolTaskRepository tasks;
  late SuspendedCheckpointRepository checkpoints;
  late String sessionId;

  setUp(() {
    state = AgentStateDatabase();
    runtime = PersistedRuntimeStateRepository.fromState(state);
    tasks = runtime.backgroundTasks;
    checkpoints = SuspendedCheckpointRepository(state);
    sessionId = SessionManager().createSession('model-252').sessionId;
  });

  tearDown(() => state.dispose());

  var sequence = 0;

  BackgroundToolTaskRecord record({
    String? taskId,
    String toolCallId = 'call-1',
    BackgroundToolTaskStatus status = BackgroundToolTaskStatus.running,
    Map<String, dynamic>? fingerprint,
    String? forSession,
    WorkNotificationAttribution? attribution,
  }) {
    final now = DateTime.utc(2026, 12, 23, 10, sequence++);
    return BackgroundToolTaskRecord(
      taskId: taskId ?? 'task-$sequence',
      sessionId: forSession ?? sessionId,
      toolCallId: toolCallId,
      toolName: 'shell_execute',
      runId: 'run-1',
      generation: 3,
      status: status,
      movedAt: now,
      processFingerprint: fingerprint,
      attribution: attribution,
      createdAt: now,
      updatedAt: now,
    );
  }

  test('a record round-trips every column', () {
    final written = record(
      taskId: 'task-round-trip',
      fingerprint: const {
        'pid': 42,
        'start_identity': 'start-42',
        'uses_process_group': true,
      },
    );
    tasks.insertTask(written);

    final read = tasks.findTask('task-round-trip');
    expect(read, isNotNull);
    expect(read!.taskId, written.taskId);
    expect(read.sessionId, written.sessionId);
    expect(read.toolCallId, written.toolCallId);
    expect(read.toolName, written.toolName);
    expect(read.runId, written.runId);
    expect(read.generation, written.generation);
    expect(read.status, BackgroundToolTaskStatus.running);
    expect(read.movedAt, written.movedAt);
    expect(read.deadlineAt, isNull);
    expect(read.processFingerprint, written.processFingerprint);
    expect(read.resultMessageId, isNull);
    expect(read.createdAt, written.createdAt);
    expect(read.updatedAt, written.updatedAt);
  });

  test('the originating work attribution round-trips', () {
    tasks.insertTask(
      record(
        taskId: 'task-attributed',
        attribution: WorkNotificationAttribution.scheduled(
          scheduleId: 'sch-9',
          scheduleRunId: 'run-9',
        ),
      ),
    );

    final read = tasks.findTask('task-attributed')!;
    expect(read.attribution?.isScheduled, isTrue);
    expect(read.attribution?.scheduleId, 'sch-9');
    expect(read.attribution?.scheduleRunId, 'run-9');
    expect(read.attribution?.suppressesNotifications, isTrue);

    tasks.insertTask(record(taskId: 'task-ordinary', toolCallId: 'call-2'));
    expect(tasks.findTask('task-ordinary')!.attribution, isNull);
  });

  test('a legacy table without work_attribution migrates and reads null', () {
    state.db.execute('DROP TABLE IF EXISTS background_tool_tasks');
    state.db.execute('''
      CREATE TABLE background_tool_tasks (
        task_id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        tool_call_id TEXT NOT NULL,
        tool_name TEXT NOT NULL,
        run_id TEXT NOT NULL,
        generation INTEGER NOT NULL,
        status TEXT NOT NULL,
        moved_at TEXT,
        deadline_at TEXT,
        process_fingerprint TEXT,
        result_message_id TEXT,
        cancel_reason TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE
      )
    ''');
    state.db.execute(
      '''
      INSERT INTO background_tool_tasks (
        task_id, session_id, tool_call_id, tool_name, run_id, generation,
        status, moved_at, created_at, updated_at
      ) VALUES ('task-legacy', ?, 'call-legacy', 'shell_execute', 'run-0', 1,
        'running', '2026-01-01T00:00:00.000Z', '2026-01-01T00:00:00.000Z',
        '2026-01-01T00:00:00.000Z')
      ''',
      [sessionId],
    );

    final migrated = PersistedRuntimeStateRepository.fromState(
      AgentStateDatabase.fromConnection(state.db),
    ).backgroundTasks;

    final legacy = migrated.findTask('task-legacy')!;
    expect(legacy.attribution, isNull);
    migrated.insertTask(
      record(
        taskId: 'task-after-migration',
        toolCallId: 'call-2',
        attribution: WorkNotificationAttribution.cli,
      ),
    );
    expect(
      migrated.findTask('task-after-migration')!.attribution?.isCli,
      isTrue,
    );
  });

  test('a cancelled transition records who stopped the task', () {
    tasks.insertTask(record(taskId: 'task-user-stop'));
    tasks.transition(
      taskId: 'task-user-stop',
      to: BackgroundToolTaskStatus.cancelled,
      cancelReason: 'userStop',
    );
    final userStop = tasks.findTask('task-user-stop')!;
    expect(userStop.cancelReason, 'userStop');
    expect(userStop.stoppedByUser, isTrue);

    tasks.insertTask(record(taskId: 'task-model-stop', toolCallId: 'call-2'));
    tasks.transition(
      taskId: 'task-model-stop',
      to: BackgroundToolTaskStatus.cancelled,
      cancelReason: 'assistantStop',
    );
    final modelStop = tasks.findTask('task-model-stop')!;
    expect(modelStop.cancelReason, 'assistantStop');
    expect(modelStop.stoppedByUser, isFalse);
  });

  test('the task id is unique: a repeated id never overwrites', () {
    final first = record(taskId: 'task-unique');
    tasks.insertTask(first);
    tasks.transition(
      taskId: 'task-unique',
      to: BackgroundToolTaskStatus.done,
    );

    expect(
      () => tasks.insertTask(record(taskId: 'task-unique', toolCallId: 'other')),
      throwsA(isA<SqliteException>()),
    );
    expect(tasks.findTask('task-unique')!.status, BackgroundToolTaskStatus.done);
  });

  test('one session owns several tasks and another session sees none', () {
    tasks.insertTask(record(taskId: 'task-a', toolCallId: 'call-a'));
    tasks.insertTask(record(taskId: 'task-b', toolCallId: 'call-b'));
    final other = SessionManager().createSession('model-252-other');

    expect(
      tasks.findTasksForSession(sessionId).map((task) => task.taskId),
      ['task-a', 'task-b'],
    );
    expect(tasks.findTasksForSession(other.sessionId), isEmpty);
  });

  test('a legal transition moves the status, fingerprint, and result id', () {
    tasks.insertTask(record(taskId: 'task-move'));

    final moved = tasks.transition(
      taskId: 'task-move',
      to: BackgroundToolTaskStatus.done,
      processFingerprint: const {'pid': 7},
    );
    expect(moved!.status, BackgroundToolTaskStatus.done);
    expect(moved.resultMessageId, isNull);

    final delivered = tasks.transition(
      taskId: 'task-move',
      to: BackgroundToolTaskStatus.delivered,
      resultMessageId: 'background:task-move',
    );
    expect(delivered!.status, BackgroundToolTaskStatus.delivered);
    expect(delivered.resultMessageId, 'background:task-move');
    expect(delivered.processFingerprint, const {'pid': 7});
  });

  test('an illegal transition throws and writes nothing', () {
    tasks.insertTask(record(taskId: 'task-illegal'));

    expect(
      () => tasks.transition(
        taskId: 'task-illegal',
        to: BackgroundToolTaskStatus.delivered,
      ),
      throwsA(isA<StateError>()),
    );
    expect(
      tasks.findTask('task-illegal')!.status,
      BackgroundToolTaskStatus.running,
    );
  });

  test('a same-state write is an idempotent metadata update', () {
    tasks.insertTask(record(taskId: 'task-idem'));

    final same = tasks.transition(
      taskId: 'task-idem',
      to: BackgroundToolTaskStatus.running,
      processFingerprint: const {'pid': 9},
    );
    expect(same!.status, BackgroundToolTaskStatus.running);
    expect(same.processFingerprint, const {'pid': 9});
  });

  void saveCheckpoint(
    String toolCallId, {
    String? forSession,
    String? requestId,
    String status = 'decision_ready',
    Map<String, dynamic>? resolvedDecision,
  }) {
    final owner = forSession ?? sessionId;
    final now = DateTime.utc(2026, 12, 23, 9);
    checkpoints.saveSuspendedCheckpoint(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-$owner-$toolCallId',
        sessionId: owner,
        requestId: requestId ?? 'request-$owner-$toolCallId',
        toolCallId: toolCallId,
        toolName: 'shell_execute',
        status: status,
        toolArguments: const {},
        permissionPayload: const {},
        resolvedDecision: resolvedDecision,
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  bool hasCheckpoint(String toolCallId, {String? forSession}) {
    final owner = forSession ?? sessionId;
    return checkpoints.listSuspendedCheckpoints().any(
      (checkpoint) =>
          checkpoint.toolCallId == toolCallId && checkpoint.sessionId == owner,
    );
  }

  test('a terminal transition deletes the task-owned checkpoint', () {
    tasks.insertTask(record(taskId: 'task-terminal', toolCallId: 'call-t'));
    saveCheckpoint('call-t');

    tasks.transition(taskId: 'task-terminal', to: BackgroundToolTaskStatus.done);

    expect(hasCheckpoint('call-t'), isFalse);
  });

  test('a checkpoint its work item still executes survives settlement', () {
    tasks.insertTask(record(taskId: 'task-owned', toolCallId: 'call-o'));
    saveCheckpoint('call-o');
    runtime.workItems.enqueueWorkItem(
      workItemId: 'work-owned',
      sessionId: sessionId,
      state: SessionWorkState.running,
      continuationMetadata: const {
        'currently_executing_tools': ['call-o'],
      },
    );

    tasks.transition(taskId: 'task-owned', to: BackgroundToolTaskStatus.done);

    expect(hasCheckpoint('call-o'), isTrue);
  });

  test('deleting a task deletes its checkpoint in the same write', () {
    tasks.insertTask(record(taskId: 'task-del', toolCallId: 'call-d'));
    saveCheckpoint('call-d');

    tasks.deleteTask('task-del');

    expect(tasks.findTask('task-del'), isNull);
    expect(hasCheckpoint('call-d'), isFalse);
  });

  test('a live task in another session does not protect a checkpoint', () {
    final sibling = SessionManager().createSession('model-252-sibling');
    tasks.insertTask(
      record(taskId: 'task-live', toolCallId: 'call-s', forSession: sibling.sessionId),
    );
    saveCheckpoint('call-s');
    saveCheckpoint('call-s', forSession: sibling.sessionId);

    checkpoints.deleteSuspendedCheckpointByToolCallId('call-s');

    expect(hasCheckpoint('call-s'), isFalse);
    expect(hasCheckpoint('call-s', forSession: sibling.sessionId), isTrue);
  });

  group('a claim and a list Cancel exclude each other', () {
    const decisions = <String, Map<String, dynamic>>{
      'allow': {'allowed': true},
      'deny': {'allowed': false, 'comment': 'not now'},
      'answer': {'answer': 'Cairo'},
      'skip': {'allowed': false, SecretAcquisition.outcomeKey: 'skipped'},
    };

    SuspendedCheckpoint readCheckpoint(String requestId) =>
        checkpoints.getSuspendedCheckpointByRequestId(requestId)!;

    for (final entry in decisions.entries) {
      final kind = entry.key;
      final decision = entry.value;

      test('a $kind claim first makes the later Cancel a no-op', () {
        const call = 'call-claim-first';
        const request = 'request-claim-first';
        tasks.insertTask(
          record(
            taskId: 'task-claim-first',
            toolCallId: call,
            status: BackgroundToolTaskStatus.awaitingUser,
          ),
        );
        saveCheckpoint(call, requestId: request, status: 'awaiting_permission');

        final claim = runtime.claimBackgroundSuspendedDecision(
          checkpoint: readCheckpoint(request),
          decision: decision,
        );

        expect(claim, isNotNull);
        expect(claim!.checkpoint.status, 'decision_ready');
        expect(claim.checkpoint.resolvedDecision, decision);

        expect(tasks.cancelWaitingTask(sessionId, call), isNull);
        expect(
          tasks.findTask('task-claim-first')!.status,
          BackgroundToolTaskStatus.awaitingUser,
          reason: 'the losing Cancel writes no terminal task',
        );
        expect(readCheckpoint(request).resolvedDecision, decision);
      });

      test('Cancel first makes the $kind claim a no-op', () {
        const call = 'call-cancel-first';
        const request = 'request-cancel-first';
        tasks.insertTask(
          record(
            taskId: 'task-cancel-first',
            toolCallId: call,
            status: BackgroundToolTaskStatus.awaitingUser,
          ),
        );
        saveCheckpoint(call, requestId: request, status: 'awaiting_permission');
        final waiting = readCheckpoint(request);

        final cancelled = tasks.cancelWaitingTask(sessionId, call);

        expect(cancelled, isNotNull);
        expect(cancelled!.status, BackgroundToolTaskStatus.cancelled);
        expect(checkpoints.getSuspendedCheckpointByRequestId(request), isNull);
        expect(
          runtime.claimBackgroundSuspendedDecision(
            checkpoint: waiting,
            decision: decision,
          ),
          isNull,
        );
      });
    }

    test('a decision persisted before startup reclaim wins over Cancel', () {
      const call = 'call-reclaim';
      const request = 'request-reclaim';
      const decision = {'answer': 'persisted before the restart'};
      tasks.insertTask(
        record(
          taskId: 'task-reclaim',
          toolCallId: call,
          status: BackgroundToolTaskStatus.awaitingUser,
        ),
      );
      saveCheckpoint(
        call,
        requestId: request,
        status: 'decision_ready',
        resolvedDecision: decision,
      );

      expect(tasks.cancelWaitingTask(sessionId, call), isNull);
      expect(
        tasks.findTask('task-reclaim')!.status,
        BackgroundToolTaskStatus.awaitingUser,
      );

      final reclaimed = runtime.claimBackgroundSuspendedDecision(
        checkpoint: readCheckpoint(request),
        reclaimPersistedDecision: true,
      );
      expect(reclaimed, isNotNull);
      expect(reclaimed!.checkpoint.resolvedDecision, decision);
    });
  });

  group('live wait admission', () {
    test('Cancel removes an unresolved checkpoint and reports its request', () {
      saveCheckpoint('call-live', status: 'awaiting_permission');

      final result = tasks.cancelUnresolvedWait(sessionId, 'call-live');

      expect(result.outcome, WaitCancellationOutcome.cancelled);
      expect(result.requestId, 'request-$sessionId-call-live');
      expect(hasCheckpoint('call-live'), isFalse);
    });

    test('Cancel keeps a claimed or answered checkpoint and reports it', () {
      for (final status in [
        'decision_ready',
        'executing_tool',
        'resuming',
      ]) {
        saveCheckpoint(
          'call-$status',
          status: status,
          resolvedDecision: const {'allowed': true},
        );

        final result = tasks.cancelUnresolvedWait(sessionId, 'call-$status');

        expect(
          result.outcome,
          WaitCancellationOutcome.alreadyResolved,
          reason: status,
        );
        expect(result.requestId, isNotNull, reason: status);
        expect(hasCheckpoint('call-$status'), isTrue, reason: status);
      }
    });

    test('Cancel reports no wait when the call has no checkpoint', () {
      final result = tasks.cancelUnresolvedWait(sessionId, 'call-none');

      expect(result.outcome, WaitCancellationOutcome.noWait);
      expect(result.requestId, isNull);
    });

    test('a restored Cancel reports the request id it ended', () {
      tasks.insertTask(
        record(
          taskId: 'task-restored-request',
          toolCallId: 'call-restored-request',
          status: BackgroundToolTaskStatus.awaitingUser,
        ),
      );
      saveCheckpoint(
        'call-restored-request',
        requestId: 'request-restored-request',
        status: 'awaiting_permission',
      );

      final cancelled = tasks.cancelWaitingTaskWithRequest(
        sessionId,
        'call-restored-request',
      );

      expect(cancelled, isNotNull);
      expect(cancelled!.record.status, BackgroundToolTaskStatus.cancelled);
      expect(cancelled.requestId, 'request-restored-request');
      expect(hasCheckpoint('call-restored-request'), isFalse);
    });
  });

  test('the session foreign key removes its tasks with the session', () {
    tasks.insertTask(record(taskId: 'task-cascade'));

    state.db.execute('DELETE FROM sessions WHERE session_id = ?', [sessionId]);

    expect(tasks.findTask('task-cascade'), isNull);
  });

  group('the Client task source reads', () {
    test('live counts count running and awaiting rows only, per session', () {
      final otherSession = SessionManager().createSession('model-252').sessionId;
      tasks.insertTask(record(taskId: 'task-run'));
      tasks.insertTask(
        record(
          taskId: 'task-wait',
          toolCallId: 'call-wait',
          status: BackgroundToolTaskStatus.awaitingUser,
        ),
      );
      tasks.insertTask(
        record(taskId: 'task-done', status: BackgroundToolTaskStatus.done),
      );
      tasks.insertTask(record(taskId: 'task-other', forSession: otherSession));

      expect(
        tasks.unfinishedCountsForSession(sessionId),
        (running: 1, awaiting: 1),
      );
      expect(tasks.unfinishedCountsBySession([sessionId, otherSession, 'nobody']), {
        sessionId: (running: 1, awaiting: 1),
        otherSession: (running: 1, awaiting: 0),
      });
      final summary = tasks.unfinishedSummaryForSession(sessionId);
      expect(summary.running, 1);
      expect(summary.awaiting, 1);
      expect(summary.awaitingToolCallIds, equals(['call-wait']));
      expect(
        tasks.unfinishedAwaitingToolCallIdsBySession([
          sessionId,
          otherSession,
          'nobody',
        ]),
        {
          sessionId: ['call-wait'],
        },
      );
      expect(
        tasks.findUnfinishedTasksForSession(sessionId).map((task) => task.taskId),
        ['task-run', 'task-wait'],
      );
    });

    test('a finished page walks every delivered row newest first, once', () {
      final otherSession = SessionManager().createSession('model-252').sessionId;
      final base = DateTime.utc(2026, 12, 28, 8);
      BackgroundToolTaskRecord finishedAt(
        String taskId,
        DateTime at, {
        String? forSession,
      }) => BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: forSession ?? sessionId,
        toolCallId: 'call-$taskId',
        toolName: 'shell_execute',
        runId: 'run-1',
        generation: 3,
        status: BackgroundToolTaskStatus.delivered,
        movedAt: at,
        resultMessageId: 'background:$taskId',
        createdAt: at.subtract(const Duration(minutes: 1)),
        updatedAt: at,
      );
      for (var index = 0; index < 25; index++) {
        tasks.insertTask(
          finishedAt('task-page-$index', base.add(Duration(minutes: index))),
        );
      }
      tasks.insertTask(record(taskId: 'task-live'));
      tasks.insertTask(
        finishedAt('task-foreign', base, forSession: otherSession),
      );

      final seen = <String>[];
      DateTime? beforeAt;
      String? beforeId;
      var hasMore = true;
      while (hasMore) {
        final page = tasks.findFinishedPage(
          sessionId,
          limit: 10,
          beforeUpdatedAt: beforeAt,
          beforeTaskId: beforeId,
        );
        hasMore = page.hasMore;
        seen.addAll(page.records.map((task) => task.taskId));
        if (page.records.isEmpty) break;
        beforeAt = page.records.last.updatedAt;
        beforeId = page.records.last.taskId;
      }

      expect(seen, hasLength(25));
      expect(seen.toSet(), hasLength(25));
      expect(
        seen,
        [for (var index = 24; index >= 0; index--) 'task-page-$index'],
      );
    });

    test('a commands-only page filters tool names without changing the model list', () {
      final base = DateTime.utc(2026, 12, 28, 8);
      BackgroundToolTaskRecord finished(
        String taskId,
        int minute,
        String toolName,
      ) => BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: sessionId,
        toolCallId: 'call-$taskId',
        toolName: toolName,
        runId: 'run-1',
        generation: 3,
        status: BackgroundToolTaskStatus.delivered,
        movedAt: base,
        createdAt: base,
        updatedAt: base.add(Duration(minutes: minute)),
      );
      tasks.insertTask(finished('task-shell-a', 0, 'shell_execute'));
      tasks.insertTask(finished('task-asked', 1, 'system_ask_user'));
      tasks.insertTask(finished('task-secret', 2, 'system_request_secret'));
      tasks.insertTask(finished('task-shell-b', 3, 'shell_execute'));
      tasks.insertTask(finished('task-other', 4, 'other_tool'));

      final first = tasks.findFinishedPage(
        sessionId,
        limit: 1,
        commandsOnly: true,
      );
      expect(first.records.single.taskId, 'task-shell-b');
      expect(first.hasMore, isTrue);
      final rest = tasks.findFinishedPage(
        sessionId,
        limit: 10,
        beforeUpdatedAt: first.records.single.updatedAt,
        beforeTaskId: first.records.single.taskId,
        commandsOnly: true,
      );
      expect(rest.records.map((task) => task.taskId), ['task-shell-a']);
      expect(rest.hasMore, isFalse);

      final modelList = tasks.findListForSession(sessionId);
      expect(
        modelList.recentFinished.map((task) => task.taskId),
        ['task-shell-a', 'task-asked', 'task-secret', 'task-shell-b', 'task-other'],
      );
      expect(modelList.olderFinishedCount, 0);
    });

    test('delivery keeps the finish place and the list view reads the same rows', () {
      final base = DateTime.utc(2026, 12, 28, 9);
      BackgroundToolTaskRecord finished(String taskId, int minute) =>
          BackgroundToolTaskRecord(
            taskId: taskId,
            sessionId: sessionId,
            toolCallId: 'call-$taskId',
            toolName: 'shell_execute',
            runId: 'run-1',
            generation: 3,
            status: BackgroundToolTaskStatus.done,
            movedAt: base,
            createdAt: base,
            updatedAt: base.add(Duration(minutes: minute)),
          );
      tasks.insertTask(finished('task-a', 0));
      tasks.insertTask(finished('task-b', 1));
      tasks.insertTask(finished('task-c', 2));
      tasks.insertTask(record(taskId: 'task-live'));

      // A page read before delivery keeps its cursor: delivery changes the
      // bookkeeping state, not the finish instant.
      final firstPage = tasks.findFinishedPage(sessionId, limit: 1);
      expect(firstPage.records.single.taskId, 'task-c');
      tasks.transition(
        taskId: 'task-c',
        to: BackgroundToolTaskStatus.delivered,
        at: base.add(const Duration(hours: 1)),
      );
      final rest = tasks.findFinishedPage(
        sessionId,
        limit: 10,
        beforeUpdatedAt: firstPage.records.single.updatedAt,
        beforeTaskId: firstPage.records.single.taskId,
      );
      expect(rest.records.map((task) => task.taskId), ['task-b', 'task-a']);
      expect(rest.hasMore, isFalse);

      final list = tasks.findListForSession(sessionId, recentFinishedLimit: 2);
      expect(list.live.map((task) => task.taskId), ['task-live']);
      expect(
        list.recentFinished.map((task) => task.taskId),
        ['task-b', 'task-c'],
      );
      expect(list.olderFinishedCount, 1);
    });

    test('every committed change reports its session exactly once per write', () {
      final changed = <String>[];
      final watched = BackgroundToolTaskRepository(
        state,
        onSessionChanged: changed.add,
      );
      watched.insertTask(record(taskId: 'task-notify'));
      watched.transition(
        taskId: 'task-notify',
        to: BackgroundToolTaskStatus.awaitingUser,
      );
      watched.transition(
        taskId: 'task-missing',
        to: BackgroundToolTaskStatus.done,
      );
      watched.deleteTask('task-notify');
      watched.deleteTask('task-notify');

      expect(changed, [sessionId, sessionId, sessionId]);
    });
  });
}
