/// Plan 252e: the companion tool follows only its own conversation's tasks.
library;

import 'dart:async';

import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/background_task_tool.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/suspended_checkpoint_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadTestHome();

  late AgentStateDatabase state;
  late BackgroundToolTaskRepository records;
  late ToolBackgroundRegistry registry;
  late BackgroundTaskTool tool;
  late String ownSession;
  late String otherSession;

  setUp(() {
    state = AgentStateDatabase();
    records = PersistedRuntimeStateRepository.fromState(state).backgroundTasks;
    registry = ToolBackgroundRegistry(
      repository: records,
      moveAfter: const Duration(minutes: 10),
    );
    tool = BackgroundTaskTool(registry: registry, repository: records);
    ownSession = SessionManager().createSession('model-252e').sessionId;
    otherSession = SessionManager().createSession('model-252e').sessionId;
  });

  tearDown(() => state.dispose());

  ToolContext ownContext() =>
      ToolContext(sessionId: ownSession, toolCallId: 'call-companion');

  Future<String> run(Map<String, dynamic> args) async =>
      (await tool.executeResult(args, context: ownContext())).displayText;

  /// A live task with a gate, moved so it also has a durable record.
  Future<(BackgroundToolTask, Completer<ToolExecutionResult>)> movedTask({
    required String sessionId,
    required String toolCallId,
    String output = '',
  }) async {
    final task = registry.register(
      sessionId: sessionId,
      toolCall: ToolCall(
        id: toolCallId,
        name: 'shell_execute',
        arguments: const {'command': 'sleep 30'},
      ),
      runId: 'run-252e',
      generation: 1,
    );
    if (output.isNotEmpty) {
      registry.recordProgress(task.taskId, {'stdout': output, 'stderr': ''});
    }
    final gate = Completer<ToolExecutionResult>();
    registry.move(task, future: gate.future);
    return (task, gate);
  }

  test('list shows only the tasks of its own conversation', () async {
    final own = await movedTask(
      sessionId: ownSession,
      toolCallId: 'call-own',
      output: 'own output',
    );
    final other = await movedTask(
      sessionId: otherSession,
      toolCallId: 'call-other',
      output: 'other output',
    );

    final listed = await run({'action': 'list'});

    expect(listed, contains(own.$1.taskId));
    expect(listed, isNot(contains(other.$1.taskId)));

    own.$2.complete(ToolExecutionResult.text('done'));
    other.$2.complete(ToolExecutionResult.text('done'));
  });

  test('output reads its own task and repeats the self-arrival note', () async {
    final own = await movedTask(
      sessionId: ownSession,
      toolCallId: 'call-own',
      output: 'first line',
    );

    final first = await run({'action': 'output', 'task_id': own.$1.taskId});
    final second = await run({'action': 'output', 'task_id': own.$1.taskId});

    expect(first, contains('first line'));
    expect(first, isNot(contains('do not check again')));
    expect(second, contains('do not check again'));

    own.$2.complete(ToolExecutionResult.text('done'));
  });

  test('another conversation\'s task is never read or stopped', () async {
    final other = await movedTask(
      sessionId: otherSession,
      toolCallId: 'call-other',
      output: 'secret output',
    );

    final read = await run({'action': 'output', 'task_id': other.$1.taskId});
    final stopped = await run({'action': 'stop', 'task_id': other.$1.taskId});

    expect(read, contains('No background task'));
    expect(read, isNot(contains('secret output')));
    expect(stopped, contains('No background task'));
    expect(registry.task(other.$1.taskId), isNotNull);
    expect(
      records.findTask(other.$1.taskId)!.status,
      BackgroundToolTaskStatus.running,
    );

    other.$2.complete(ToolExecutionResult.text('done'));
  });

  test('stop cancels exactly its own task', () async {
    final own = await movedTask(sessionId: ownSession, toolCallId: 'call-own');
    final sibling = await movedTask(
      sessionId: ownSession,
      toolCallId: 'call-sibling',
    );
    own.$2.complete(ToolExecutionResult.text('done'));

    final stopped = await run({'action': 'stop', 'task_id': own.$1.taskId});

    expect(stopped, contains('stopped'));
    expect(
      own.$1.cancellationScope.reason,
      RunCancellationReason.assistantStop,
    );
    expect(registry.task(own.$1.taskId), isNull);
    expect(registry.task(sibling.$1.taskId), isNotNull);

    sibling.$2.complete(ToolExecutionResult.text('done'));
  });

  test('stop of an already answered wait does not cancel the call', () async {
    final own = await movedTask(sessionId: ownSession, toolCallId: 'call-own');
    registry.markAwaitingUserForCall(ownSession, 'call-own');
    registry.markWaitAnswered(ownSession, 'call-own', runsTool: false);

    final stopped = await run({'action': 'stop', 'task_id': own.$1.taskId});

    expect(stopped, contains('already answering'));
    expect(registry.task(own.$1.taskId), isNotNull);
    expect(
      records.findTask(own.$1.taskId)!.status,
      BackgroundToolTaskStatus.awaitingUser,
    );

    own.$2.complete(ToolExecutionResult.text('done'));
    await Future<void>.delayed(Duration.zero);
  });

  test('model stop resolves a restored wait by task id', () async {
    final now = DateTime.utc(2026, 12, 23);
    records.insertTask(BackgroundToolTaskRecord(
      taskId: 'restored-task', sessionId: ownSession, toolCallId: 'restored-call',
      toolName: 'system_ask_user', runId: 'run', generation: 1,
      status: BackgroundToolTaskStatus.awaitingUser,
      createdAt: now, updatedAt: now,
    ));
    final checkpoints = SuspendedCheckpointRepository(state);
    checkpoints.saveSuspendedCheckpoint(SuspendedCheckpoint(
      checkpointId: 'checkpoint', sessionId: ownSession, requestId: 'request',
      toolCallId: 'restored-call', toolName: 'system_ask_user',
      status: 'awaiting_permission', toolArguments: const {},
      permissionPayload: const {}, createdAt: now, updatedAt: now,
    ));

    expect(await run({'action': 'stop', 'task_id': 'restored-task'}),
        'Task restored-task stopped.');
    expect(records.findTask('restored-task')!.status,
        BackgroundToolTaskStatus.cancelled);
    expect(checkpoints.listSuspendedCheckpoints(), isEmpty);
  });

  /// Inserts one finished durable task with an increasing creation time.
  String finishedTask(int index) {
    final id = 'task-finished-$index';
    final at = DateTime.utc(2026, 12, 23, 10, index);
    records.insertTask(
      BackgroundToolTaskRecord(
        taskId: id,
        sessionId: ownSession,
        toolCallId: 'call-finished-$index',
        toolName: 'shell_execute',
        runId: 'run-252e',
        generation: 1,
        status: BackgroundToolTaskStatus.done,
        movedAt: at,
        createdAt: at,
        // The oldest-started task finished last.
        updatedAt: index == 1 ? DateTime.utc(2026, 12, 23, 12) : at,
      ),
    );
    return id;
  }

  test('list keeps every live task and the 5 most recent finished ones', () async {
    for (var index = 1; index <= 7; index++) {
      finishedTask(index);
    }
    final running = await movedTask(
      sessionId: ownSession,
      toolCallId: 'call-running',
    );
    final waitingAt = DateTime.utc(2026, 12, 23, 11);
    records.insertTask(
      BackgroundToolTaskRecord(
        taskId: 'task-waiting',
        sessionId: ownSession,
        toolCallId: 'call-waiting',
        toolName: 'system_ask_user',
        runId: 'run-252e',
        generation: 1,
        status: BackgroundToolTaskStatus.awaitingUser,
        createdAt: waitingAt,
        updatedAt: waitingAt,
      ),
    );

    final listed = await run({'action': 'list'});
    final lines = listed.split('\n');

    expect(lines, contains(contains(running.$1.taskId)));
    expect(lines, contains(contains('task-waiting')));
    expect(lines, contains(contains('task-finished-1')));
    for (var index = 4; index <= 7; index++) {
      expect(lines, contains(contains('task-finished-$index')));
    }
    expect(listed, isNot(contains('task-finished-2')));
    expect(listed, isNot(contains('task-finished-3')));
    expect(lines.last, contains('2 older finished tasks'));
    expect(
      listed.indexOf(running.$1.taskId),
      lessThan(listed.indexOf('task-finished-4')),
    );
    expect(
      listed.indexOf('task-waiting'),
      lessThan(listed.indexOf('task-finished-4')),
    );

    running.$2.complete(ToolExecutionResult.text('done'));
    await Future<void>.delayed(Duration.zero);
  });

  test('an older finished task still answers output and stop by id', () async {
    for (var index = 1; index <= 7; index++) {
      finishedTask(index);
    }

    final output = await run({
      'action': 'output',
      'task_id': 'task-finished-1',
    });
    final stopped = await run({'action': 'stop', 'task_id': 'task-finished-1'});

    expect(output, contains('already delivered'));
    expect(stopped, contains('is done; it is not running'));
  });

  test('an action outside the three is refused', () async {
    await expectLater(
      run({'action': 'wait', 'task_id': 'x'}),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      run({'action': 'output'}),
      throwsA(isA<FormatException>()),
    );
  });
}
