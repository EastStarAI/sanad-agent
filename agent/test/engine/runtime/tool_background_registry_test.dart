/// Plan 252ab: the daemon-wide registry owns each moved call's future, its own
/// cancellation scope, and the session hold, so Stop (the run scope) and the
/// task's x (the task scope) stay separate owners.
library;

import 'dart:async';

import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/engine/runtime/tool_terminal_record.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:test/test.dart';

import '../../support/isolated_sanad_test_home.dart';

void main() {
  useIsolatedSanadTestHome();

  late AgentStateDatabase state;
  late BackgroundToolTaskRepository records;
  late Set<String> busySessions;
  late ToolBackgroundRegistry registry;
  late String sessionId;

  setUp(() {
    state = AgentStateDatabase();
    records = PersistedRuntimeStateRepository.fromState(state).backgroundTasks;
    busySessions = <String>{};
    registry = ToolBackgroundRegistry(
      repository: records,
      busySessions: busySessions,
    );
    sessionId = SessionManager().createSession('model-252').sessionId;
  });

  tearDown(() => state.dispose());

  BackgroundToolTask register({String toolCallId = 'call-1'}) =>
      registry.register(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: toolCallId,
          name: 'shell_execute',
          arguments: const {},
        ),
        runId: 'run-1',
        generation: 1,
      );

  test('a registered task holds the session busy set until released', () {
    final task = register();
    expect(busySessions, contains(sessionId));
    expect(registry.hasRunningTasksFor(sessionId), isTrue);

    registry.release(task);
    expect(busySessions, isNot(contains(sessionId)));
    expect(registry.hasRunningTasksFor(sessionId), isFalse);
  });

  test('the last task of a session releases the hold, an earlier one does not',
      () {
    final first = register(toolCallId: 'call-a');
    final second = register(toolCallId: 'call-b');

    registry.release(first);
    expect(busySessions, contains(sessionId));

    registry.release(second);
    expect(busySessions, isNot(contains(sessionId)));
  });

  test('a moved task persists running then records its terminal outcome', () async {
    final task = register();
    registry.recordProgress(task.taskId, {
      'process': {'pid': 11, 'start_identity': 'start-11'},
    });
    final result = Completer<ToolExecutionResult>();
    registry.move(task, future: result.future);

    final running = records.findTask(task.taskId)!;
    expect(running.status, BackgroundToolTaskStatus.running);
    expect(running.processFingerprint, {'pid': 11, 'start_identity': 'start-11'});
    expect(running.movedAt, isNotNull);
    expect(busySessions, contains(sessionId));

    result.complete(ToolExecutionResult.text('done in background'));
    await task.settled.future;

    expect(
      records.findTask(task.taskId)!.status,
      BackgroundToolTaskStatus.done,
    );
    expect(busySessions, isNot(contains(sessionId)));
  });

  test('a failed moved task is recorded as an error', () async {
    final task = register();
    final result = Completer<ToolExecutionResult>();
    registry.move(task, future: result.future);

    result.complete(
      ToolExecutionResult.text('boom', isError: true),
    );
    await task.settled.future;

    expect(
      records.findTask(task.taskId)!.status,
      BackgroundToolTaskStatus.error,
    );
  });

  test('cancelling a task runs its registered cleanup', () async {
    final task = register();
    var cleaned = 0;
    task.cancellationScope.register('process', () async => cleaned++);
    final result = Completer<ToolExecutionResult>();
    registry.move(task, future: result.future);

    final cancelled = registry.cancel(task.taskId);
    result.complete(
      ToolExecutionResult.text('Command cancelled by user.', isError: true),
    );
    await cancelled;

    expect(cleaned, 1);
    expect(
      records.findTask(task.taskId)!.status,
      BackgroundToolTaskStatus.cancelled,
    );
  });

  test('releasing the cleanup handle skips it on cancel', () async {
    final task = register();
    var cleaned = 0;
    final handle = task.cancellationScope.register(
      'process',
      () async => cleaned++,
    );
    handle.release();
    final result = Completer<ToolExecutionResult>();
    registry.move(task, future: result.future);

    final cancelled = registry.cancel(task.taskId);
    result.complete(
      ToolExecutionResult.text('Command cancelled by user.', isError: true),
    );
    await cancelled;

    expect(cleaned, 0);
  });

  test('cancelling before the move runs cleanup and releases the session',
      () async {
    final task = register();
    var cleaned = 0;
    task.cancellationScope.register('process', () async => cleaned++);

    await registry.cancel(task.taskId);

    expect(cleaned, 1);
    expect(busySessions, isNot(contains(sessionId)));
    expect(records.findTask(task.taskId), isNull);
  });

  test('the first entry carries the partial output and names the task', () {
    final task = register();
    registry.recordProgress(task.taskId, {'stdout': 'line one\n', 'stderr': ''});

    final text = task.firstEntryText();
    expect(text, startsWith('line one\n'));
    expect(text, contains('Still running in the background as task '));
    expect(text, contains(task.taskId));
    expect(text, contains('Do not wait, sleep or check for it.'));
  });

  test('every tool terminal status keeps its name in the task vocabulary', () {
    for (final status in ToolTerminalStatus.values) {
      final stored = BackgroundToolTaskStatus.fromStorage(status.name);
      expect(stored.storageName, status.name, reason: status.name);
    }
  });
}
