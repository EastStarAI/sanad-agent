/// Plan 252cd: the second entry is delivered exactly once, into the running
/// turn or by waking an idle session, and never into a compaction.
library;

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:test/test.dart';

/// Records what the delivery appended, with the same message_id idempotency
/// the real runner has.
class _RecordingAppender implements MachineEntryAppender {
  final List<Message> rows = [];

  @override
  Future<void> appendMachineEntry(Message message) async {
    final id = message.metadata?['message_id'];
    if (rows.any((row) => row.metadata?['message_id'] == id)) return;
    rows.add(message);
  }
}

Future<T> _direct<T>(String sessionId, Future<T> Function() action) => action();

void main() {
  const sessionId = 'session-252cd';
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late _RecordingAppender active;
  late _RecordingAppender fresh;
  late bool compacting;
  late bool busy;
  late bool queued;
  late List<String> drains;
  late List<String> wakes;
  late Map<String, void Function()> compactionRetries;
  late BackgroundResultDeliveryService delivery;
  void Function()? onWake;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    state.db.execute(
      "INSERT INTO sessions (session_id, model, created_at, updated_at) "
      "VALUES ('$sessionId', 'gpt-4o', '2026-12-23', '2026-12-23')",
    );
    active = _RecordingAppender();
    fresh = _RecordingAppender();
    compacting = false;
    busy = false;
    queued = false;
    drains = [];
    wakes = [];
    compactionRetries = {};
    onWake = null;
    delivery = BackgroundResultDeliveryService(
      repository: () => persisted.backgroundTasks,
      serializeOperation: _direct,
      runnerFor: (_) => fresh,
      activeRunnerFor: (_) => busy ? active : null,
      isSessionBusy: (_) => busy,
      isCompacting: (_) => compacting,
      hasQueued: (_) => queued,
      drainQueue: drains.add,
      startWake: (session, wakeId) async {
        onWake?.call();
        wakes.add(wakeId);
      },
      retryAfterCompaction: (session, retry) =>
          compactionRetries[session] = retry,
    );
  });

  tearDown(() => state.dispose());

  BackgroundToolTask task(String taskId) => BackgroundToolTask(
    taskId: taskId,
    sessionId: sessionId,
    toolCallId: 'call-$taskId',
    toolName: 'shell',
    runId: 'run-1',
    generation: 1,
    cancellationScope: RunCancellationScope(
      sessionId: sessionId,
      runId: 'run-1',
      workItemId: 'work-1',
      generation: 1,
    ),
    startedAt: DateTime.utc(2026, 12, 23),
    arguments: const {'command': 'echo hi'},
  );

  void insertTask(
    String taskId, {
    BackgroundToolTaskStatus status = BackgroundToolTaskStatus.done,
  }) {
    persisted.backgroundTasks.insertTask(
      BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: sessionId,
        toolCallId: 'call-$taskId',
        toolName: 'shell',
        runId: 'run-1',
        generation: 1,
        status: status,
        movedAt: DateTime.utc(2026, 12, 23),
        createdAt: DateTime.utc(2026, 12, 23),
        updatedAt: DateTime.utc(2026, 12, 23),
      ),
    );
  }

  test('a running turn gets the entry appended, then the task is delivered',
      () async {
    insertTask('task-1');
    busy = true;
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('server ready'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(active.rows, hasLength(1));
    expect(fresh.rows, isEmpty);
    final entry = active.rows.single;
    expect(entry.metadata?['message_id'], 'background:task-1');
    expect(
      entry.metadata?[MessageHistoryIdentity.originKindKey],
      MessageHistoryIdentity.backgroundResultOriginKind,
    );
    expect(MessageHistoryIdentity.isRootUser(entry), isFalse);
    expect(entry.content, contains('server ready'));
    final record = persisted.backgroundTasks.findTask('task-1')!;
    expect(record.status, BackgroundToolTaskStatus.delivered);
    expect(record.resultMessageId, 'background:task-1');
    expect(wakes, isEmpty);
    expect(drains, [sessionId]);
  });

  test('an idle session is woken with the entry already in history', () async {
    insertTask('task-1');
    onWake = () => expect(fresh.rows, hasLength(1));
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, hasLength(1));
    expect(wakes, ['background-wake:task-1']);
    expect(drains, isEmpty);
  });

  test('a queued message is drained instead of starting a second wake',
      () async {
    insertTask('task-1');
    queued = true;
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, hasLength(1));
    expect(drains, [sessionId]);
    expect(wakes, isEmpty);
  });

  test('a task waiting for the user is delivered only with its real outcome',
      () async {
    insertTask('task-1', status: BackgroundToolTaskStatus.awaitingUser);
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('which file?'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(active.rows, isEmpty);
    expect(fresh.rows, isEmpty);
    expect(wakes, isEmpty);

    persisted.backgroundTasks.transition(
      taskId: 'task-1',
      to: BackgroundToolTaskStatus.done,
    );
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('file edited'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows.single.content, contains('file edited'));
    expect(fresh.rows.single.content, isNot(contains('which file?')));
  });

  test('two finished tasks produce two entries and one wake', () async {
    insertTask('task-1');
    insertTask('task-2');
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('one'),
      BackgroundToolTaskStatus.done,
    );
    delivery.onTaskSettled(
      task('task-2'),
      ToolExecutionResult.text('two'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows.map((row) => row.metadata?['message_id']),
        ['background:task-1', 'background:task-2']);
    expect(wakes, ['background-wake:task-1']);
  });

  test('a delivered task is never delivered again', () async {
    insertTask('task-1');
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, hasLength(1));
    expect(wakes, hasLength(1));
  });

  test('an entry is deferred while compacting and retried after it', () async {
    insertTask('task-1');
    compacting = true;
    delivery.onTaskSettled(
      task('task-1'),
      ToolExecutionResult.text('done'),
      BackgroundToolTaskStatus.done,
    );
    await delivery.retry(sessionId);

    expect(fresh.rows, isEmpty);
    expect(wakes, isEmpty);
    expect(compactionRetries[sessionId], isNotNull);

    compacting = false;
    compactionRetries[sessionId]!();
    await delivery.retry(sessionId);

    expect(fresh.rows, hasLength(1));
    expect(wakes, hasLength(1));
  });
}
