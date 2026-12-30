/// Plan 252e: the task record owns the move timer and the call deadline.
/// A timeout ends the call exactly once, in the foreground or in the
/// background, and a call without one is never ended by the runtime.
library;

import 'dart:async';

import 'package:sanad_agent/capabilities/tools/background_call_arguments.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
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
  late String sessionId;

  setUp(() {
    state = AgentStateDatabase();
    records = PersistedRuntimeStateRepository.fromState(state).backgroundTasks;
    sessionId = SessionManager().createSession('model-252e').sessionId;
  });

  tearDown(() => state.dispose());

  ToolBackgroundRegistry registryWith(
    Duration moveAfter, {
    DateTime Function()? clock,
  }) => ToolBackgroundRegistry(
    repository: records,
    moveAfter: moveAfter,
    clock: clock,
  );

  RunCancellationScope runScope() => RunCancellationScope(
    sessionId: sessionId,
    runId: 'run-1',
    workItemId: null,
    generation: 1,
  );

  ToolCall call(String id) =>
      ToolCall(id: id, name: 'shell_execute', arguments: const {});

  /// A call that never ends by itself but ends when its scope cleans up.
  Future<ToolExecutionResult> waitsForCleanup(
    RunCancellationScope scope,
    Completer<ToolExecutionResult> gate,
  ) {
    scope.register('process', () async {
      if (!gate.isCompleted) {
        gate.complete(
          ToolExecutionResult.text(
            'Command timed out.',
            isError: true,
            errorCode: ToolResultErrorCode.timedOut,
          ),
        );
      }
    });
    return gate.future;
  }

  test('the call moves at its own wait time, not the registry default',
      () async {
    final registry = registryWith(const Duration(minutes: 10));
    final gate = Completer<ToolExecutionResult>();
    final stopwatch = Stopwatch()..start();

    final outcome = await registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-t1'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        moveAfter: Duration(milliseconds: 1000),
        hasExplicitMoveAfter: true,
      ),
      run: (scope, _) => waitsForCleanup(scope, gate),
      onForegroundProgress: (_) {},
    );

    expect(outcome.moved, isNotNull);
    expect(
      outcome.result.displayText,
      contains('Still running in the background as task'),
    );
    expect(stopwatch.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 900)));
    expect(
      records.findTask(outcome.moved!.taskId)!.status,
      BackgroundToolTaskStatus.running,
    );

    await registry.cancel(outcome.moved!.taskId);
  });

  test('a given timeout ends the moved task with timedOut', () async {
    final registry = registryWith(const Duration(milliseconds: 30));
    final gate = Completer<ToolExecutionResult>();

    final outcome = await registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-timeout'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        timeout: Duration(milliseconds: 100),
      ),
      run: (scope, _) => waitsForCleanup(scope, gate),
      onForegroundProgress: (_) {},
    );
    final task = outcome.moved!;
    expect(task.deadlineAt, isNotNull);

    await task.settled.future.timeout(const Duration(seconds: 5));

    final record = records.findTask(task.taskId)!;
    expect(record.status, BackgroundToolTaskStatus.timedOut);
    expect(record.deadlineAt, isNotNull);
  });

  test('without a timeout nothing ends the call', () async {
    final registry = registryWith(const Duration(minutes: 10));
    final gate = Completer<ToolExecutionResult>();
    var settled = false;

    final execution = registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-open'),
      runScope: runScope(),
      run: (scope, _) => waitsForCleanup(scope, gate),
      onForegroundProgress: (_) {},
    )..whenComplete(() => settled = true);

    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(settled, isFalse, reason: 'no runtime limit ends an open call');
    expect(records.findTasksForSession(sessionId), isEmpty);

    await registry.cancelSession(sessionId);
    await execution;
  });

  test('a call that completes before the wait is unchanged', () async {
    final registry = registryWith(const Duration(seconds: 30));
    final stopwatch = Stopwatch()..start();

    final outcome = await registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-fast'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        timeout: Duration(seconds: 10),
      ),
      run: (_, _) async => ToolExecutionResult.text('instant'),
      onForegroundProgress: (_) {},
    );

    expect(outcome.moved, isNull);
    expect(outcome.result.displayText, 'instant');
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
    expect(records.findTasksForSession(sessionId), isEmpty);
  });

  test('a shorter timeout ends the call in the foreground', () async {
    final registry = registryWith(const Duration(minutes: 10));
    final gate = Completer<ToolExecutionResult>();
    final stopwatch = Stopwatch()..start();

    final outcome = await registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-short'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        timeout: Duration(milliseconds: 50),
      ),
      run: (taskScope, _) => waitsForCleanup(taskScope, gate),
      onForegroundProgress: (_) {},
    );

    expect(outcome.moved, isNull, reason: 'a shorter timeout never moves');
    expect(outcome.result.errorCode, ToolResultErrorCode.timedOut);
    expect(stopwatch.elapsed, greaterThanOrEqualTo(const Duration(milliseconds: 30)));
    expect(records.findTasksForSession(sessionId), isEmpty);
  });

  test('a tool-side timeout and the task deadline never both fire',
      () async {
    final registry = registryWith(const Duration(milliseconds: 20));
    final outcome = await registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-both'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        timeout: Duration(milliseconds: 80),
      ),
      run: (scope, _) async {
        // The tool's own limit fires first; the deadline must not fire after.
        await Future<void>.delayed(const Duration(milliseconds: 40));
        return ToolExecutionResult.text(
          'tool-side timeout',
          isError: true,
          errorCode: ToolResultErrorCode.timedOut,
        );
      },
      onForegroundProgress: (_) {},
    );
    final task = outcome.moved!;

    await task.settled.future.timeout(const Duration(seconds: 5));
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(task.cancellationScope.reason, isNull);
    expect(
      records.findTask(task.taskId)!.status,
      BackgroundToolTaskStatus.timedOut,
    );
  });

  test('waiting for an approval is not counted in the deadline', () async {
    final registry = registryWith(const Duration(minutes: 10));
    final gate = Completer<ToolExecutionResult>();
    final taskScope = Completer<RunCancellationScope>();

    final execution = registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-approval'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        timeout: Duration(milliseconds: 120),
      ),
      run: (scope, _) {
        taskScope.complete(scope);
        return waitsForCleanup(scope, gate);
      },
      onForegroundProgress: (_) {},
    );
    final scope = await taskScope.future;

    await Future<void>.delayed(const Duration(milliseconds: 30));
    registry.pauseDeadlineForApproval(sessionId, 'call-approval');
    // Longer than the whole original deadline: the paused time never counts.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(scope.reason, isNull);

    registry.resumeDeadlineAfterApproval(sessionId, 'call-approval');
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(scope.reason, RunCancellationReason.timeout);
    await execution;
  });

  test('a moved approval wait is awaiting_user and runs again after it',
      () async {
    final registry = registryWith(const Duration(milliseconds: 20));
    final gate = Completer<ToolExecutionResult>();

    final outcome = await registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-moved-approval'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        timeout: Duration(seconds: 5),
      ),
      run: (scope, _) => waitsForCleanup(scope, gate),
      onForegroundProgress: (_) {},
    );
    final task = outcome.moved!;
    addTearDown(() => registry.cancel(task.taskId));

    registry.pauseDeadlineForApproval(sessionId, 'call-moved-approval');

    expect(task.status, BackgroundToolTaskStatus.awaitingUser);
    expect(
      registry.hasRunningTasksFor(sessionId),
      isFalse,
      reason: 'a waiting card never holds the queue',
    );
    expect(
      records.findTask(task.taskId)!.status,
      BackgroundToolTaskStatus.awaitingUser,
    );

    registry.resumeDeadlineAfterApproval(sessionId, 'call-moved-approval');

    expect(task.status, BackgroundToolTaskStatus.running);
    expect(task.holdsQueue, isFalse, reason: 'a moved task never holds the queue again on its resume');
    expect(
      registry.hasRunningTasksFor(sessionId),
      isTrue,
      reason: 'resumed and running again, so the work has not ended',
    );
    expect(
      records.findTask(task.taskId)!.status,
      BackgroundToolTaskStatus.running,
    );
  });

  test('the stored deadline follows an approval pause and resume', () async {
    var wallClock = DateTime.utc(2026, 12, 23, 12);
    final registry = registryWith(
      const Duration(milliseconds: 20),
      clock: () => wallClock,
    );
    final gate = Completer<ToolExecutionResult>();

    final outcome = await registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-stored-deadline'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        timeout: Duration(milliseconds: 500),
      ),
      run: (scope, _) => waitsForCleanup(scope, gate),
      onForegroundProgress: (_) {},
    );
    final task = outcome.moved!;
    addTearDown(() => registry.cancel(task.taskId));
    final initial = records.findTask(task.taskId)!.deadlineAt!;
    expect(initial, wallClock.add(const Duration(milliseconds: 500)));

    await Future<void>.delayed(const Duration(milliseconds: 100));
    registry.pauseDeadlineForApproval(sessionId, 'call-stored-deadline');
    final paused = records.findTask(task.taskId)!.deadlineAt!;
    expect(
      paused.isBefore(initial),
      isTrue,
      reason: 'the stored deadline is rewritten from the remaining budget',
    );

    wallClock = wallClock.add(const Duration(hours: 1));
    registry.resumeDeadlineAfterApproval(sessionId, 'call-stored-deadline');
    final resumed = records.findTask(task.taskId)!.deadlineAt!;
    expect(
      resumed.isAfter(initial.add(const Duration(minutes: 30))),
      isTrue,
      reason: 'a restart reconciles from the resumed deadline, not the old one',
    );
  });

  test('a background:true call on a closed run scope releases its task',
      () async {
    final registry = registryWith(const Duration(minutes: 10));
    final scope = runScope();
    await scope.cancel();

    final outcome = await registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-closed-scope'),
      runScope: scope,
      options: const BackgroundCallArguments(
        startsInBackground: true,
        timeout: Duration(seconds: 30),
      ),
      run: (_, _) async => ToolExecutionResult.text('late'),
      onForegroundProgress: (_) {},
    );

    expect(outcome.moved, isNull);
    expect(registry.tasksFor(sessionId), isEmpty);
  });

  test('cancelling a moved task whose call throws still settles cancelled',
      () async {
    final registry = registryWith(const Duration(milliseconds: 10));
    final gate = Completer<ToolExecutionResult>();
    final outcome = await registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-throwing-card'),
      runScope: runScope(),
      run: (scope, _) {
        scope.register('card', () async {
          if (!gate.isCompleted) {
            gate.completeError(StateError('The request was cancelled.'));
          }
        });
        return gate.future;
      },
      onForegroundProgress: (_) {},
    );
    final task = outcome.moved!;

    await registry.cancel(task.taskId).timeout(const Duration(seconds: 2));

    expect(
      records.findTask(task.taskId)!.status,
      BackgroundToolTaskStatus.cancelled,
    );
  });

  test('a wall-clock step forward never shortens the deadline', () async {
    var wallClock = DateTime.utc(2026, 12, 23, 12);
    final registry = registryWith(
      const Duration(minutes: 10),
      clock: () => wallClock,
    );
    final gate = Completer<ToolExecutionResult>();

    final execution = registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-jump-forward'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        timeout: Duration(milliseconds: 300),
      ),
      run: (scope, _) => waitsForCleanup(scope, gate),
      onForegroundProgress: (_) {},
    );
    final task = registry.taskForToolCall(sessionId, 'call-jump-forward')!;
    addTearDown(() => registry.cancelSession(sessionId));

    await Future<void>.delayed(const Duration(milliseconds: 50));
    // The clock jumps an hour ahead just before the approval starts.
    wallClock = wallClock.add(const Duration(hours: 1));
    registry.pauseDeadlineForApproval(sessionId, 'call-jump-forward');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    registry.resumeDeadlineAfterApproval(sessionId, 'call-jump-forward');

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(
      task.cancellationScope.reason,
      isNull,
      reason: 'the clock step must not spend the remaining budget',
    );

    await execution.timeout(const Duration(seconds: 5));
    expect(task.cancellationScope.reason, RunCancellationReason.timeout);
    expect(
      task.deadlineAt!.isBefore(
        task.startedAt.add(const Duration(milliseconds: 300)),
      ),
      isFalse,
      reason: 'a forward clock step never shortens the recorded deadline',
    );
  });

  test('a wall-clock step back never extends the deadline', () async {
    var wallClock = DateTime.utc(2026, 12, 23, 12);
    final registry = registryWith(
      const Duration(minutes: 10),
      clock: () => wallClock,
    );
    final gate = Completer<ToolExecutionResult>();

    final execution = registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-jump-back'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        timeout: Duration(milliseconds: 200),
      ),
      run: (scope, _) => waitsForCleanup(scope, gate),
      onForegroundProgress: (_) {},
    );
    final task = registry.taskForToolCall(sessionId, 'call-jump-back')!;
    addTearDown(() => registry.cancelSession(sessionId));

    await Future<void>.delayed(const Duration(milliseconds: 50));
    // Two hours back: a wall-clock deadline would now be two hours away.
    wallClock = wallClock.subtract(const Duration(hours: 2));
    registry.pauseDeadlineForApproval(sessionId, 'call-jump-back');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    registry.resumeDeadlineAfterApproval(sessionId, 'call-jump-back');

    await execution.timeout(const Duration(seconds: 3));
    expect(task.cancellationScope.reason, RunCancellationReason.timeout);
  });

  test('a wall-clock step during an approval pause spends no budget',
      () async {
    var wallClock = DateTime.utc(2026, 12, 23, 12);
    final registry = registryWith(
      const Duration(minutes: 10),
      clock: () => wallClock,
    );
    final gate = Completer<ToolExecutionResult>();

    final execution = registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-jump-paused'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        timeout: Duration(milliseconds: 300),
      ),
      run: (scope, _) => waitsForCleanup(scope, gate),
      onForegroundProgress: (_) {},
    );
    final task = registry.taskForToolCall(sessionId, 'call-jump-paused')!;
    addTearDown(() => registry.cancelSession(sessionId));

    await Future<void>.delayed(const Duration(milliseconds: 100));
    registry.pauseDeadlineForApproval(sessionId, 'call-jump-paused');
    wallClock = wallClock.add(const Duration(hours: 1));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    wallClock = wallClock.subtract(const Duration(hours: 2));
    registry.resumeDeadlineAfterApproval(sessionId, 'call-jump-paused');

    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(task.cancellationScope.reason, isNull);
    await execution.timeout(const Duration(seconds: 3));
    expect(task.cancellationScope.reason, RunCancellationReason.timeout);
  });

  test('the move follows the real wait, not the wall clock', () async {
    var wallClock = DateTime.utc(2026, 12, 23, 12);
    final registry = registryWith(
      const Duration(seconds: 30),
      clock: () => wallClock,
    );
    final gate = Completer<ToolExecutionResult>();
    final stopwatch = Stopwatch()..start();

    final execution = registry.runOrMove(
      sessionId: sessionId,
      toolCall: call('call-move-jump'),
      runScope: runScope(),
      options: const BackgroundCallArguments(
        moveAfter: Duration(milliseconds: 200),
        hasExplicitMoveAfter: true,
      ),
      run: (scope, _) => waitsForCleanup(scope, gate),
      onForegroundProgress: (_) {},
    );
    // An hour ahead while the move wait is pending.
    wallClock = wallClock.add(const Duration(hours: 1));

    final outcome = await execution;
    expect(outcome.moved, isNotNull);
    expect(
      stopwatch.elapsed,
      greaterThanOrEqualTo(const Duration(milliseconds: 150)),
    );
    await registry.cancel(outcome.moved!.taskId);
  });
}
