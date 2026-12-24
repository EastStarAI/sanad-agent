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
import 'package:sanad_agent/evolution/session_manager.dart';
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
