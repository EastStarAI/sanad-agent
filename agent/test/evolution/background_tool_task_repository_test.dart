/// Plan 252ab: `background_tool_tasks` is the session-scoped durable record of
/// tool calls that moved to the background. It is additive to the agent-state
/// schema, its id is the primary key, and its status vocabulary is validated by
/// one transition graph in the owning repository.
library;

import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadTestHome();

  late AgentStateDatabase state;
  late BackgroundToolTaskRepository tasks;
  late String sessionId;

  setUp(() {
    state = AgentStateDatabase();
    final runtime = PersistedRuntimeStateRepository.fromState(state);
    tasks = runtime.backgroundTasks;
    sessionId = SessionManager().createSession('model-252').sessionId;
  });

  tearDown(() => state.dispose());

  var sequence = 0;

  BackgroundToolTaskRecord record({
    String? taskId,
    String toolCallId = 'call-1',
    BackgroundToolTaskStatus status = BackgroundToolTaskStatus.running,
    Map<String, dynamic>? fingerprint,
  }) {
    final now = DateTime.utc(2026, 12, 23, 10, sequence++);
    return BackgroundToolTaskRecord(
      taskId: taskId ?? 'task-$sequence',
      sessionId: sessionId,
      toolCallId: toolCallId,
      toolName: 'shell_execute',
      runId: 'run-1',
      generation: 3,
      status: status,
      movedAt: now,
      processFingerprint: fingerprint,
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

  test('the session foreign key removes its tasks with the session', () {
    tasks.insertTask(record(taskId: 'task-cascade'));

    state.db.execute('DELETE FROM sessions WHERE session_id = ?', [sessionId]);

    expect(tasks.findTask('task-cascade'), isNull);
  });
}
