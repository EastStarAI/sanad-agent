/// Plan 252ab: the daemon-wide registry owns each moved call's future, its own
/// cancellation scope, and the session hold, so Stop (the run scope) and the
/// task's x (the task scope) stay separate owners.
library;

import 'dart:async';

import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_request_answer.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/machine_entry_appender.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/session_busy_projection.dart';
import 'package:sanad_agent/engine/runtime/background_entry_handoff.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/engine/runtime/tool_terminal_record.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/suspended_checkpoint_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:test/test.dart';

import '../../support/isolated_sanad_test_home.dart';

/// Records the second entry the delivery appends.
class _RecordingAppender implements MachineEntryAppender {
  final List<Message> rows = [];

  @override
  Future<void> appendMachineEntry(Message message) async => rows.add(message);
}

void main() {
  useIsolatedSanadTestHome();

  late AgentStateDatabase state;
  late BackgroundToolTaskRepository records;
  late SessionBusyProjection busySessions;
  late ToolBackgroundRegistry registry;
  late String sessionId;

  setUp(() {
    state = AgentStateDatabase();
    records = PersistedRuntimeStateRepository.fromState(state).backgroundTasks;
    busySessions = SessionBusyProjection();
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

  test('a turn release never erases a task hold', () {
    register();
    // Stop, turn completion or Send now releases its own turn entry.
    expect(busySessions.add(sessionId), isTrue);
    expect(busySessions.remove(sessionId), isTrue);
    expect(
      busySessions,
      contains(sessionId),
      reason: 'the live background task still holds the session',
    );
  });

  test('the last hold re-drives the queue once, an earlier one does not', () {
    final reDriven = <String>[];
    busySessions = SessionBusyProjection(onLastRelease: reDriven.add);
    registry = ToolBackgroundRegistry(
      repository: records,
      busySessions: busySessions,
    );
    final first = register(toolCallId: 'call-a');
    final second = register(toolCallId: 'call-b');
    // A turn holds beside the tasks and releases its own entry.
    busySessions.add(sessionId);
    busySessions.remove(sessionId);

    registry.release(first);
    registry.release(first);
    expect(reDriven, isEmpty, reason: 'a repeated release cannot end the sibling hold');
    expect(busySessions, contains(sessionId));

    registry.release(second);
    expect(reDriven, [sessionId]);
  });

  test(
    'the last task of a session releases the hold, an earlier one does not',
    () {
      final first = register(toolCallId: 'call-a');
      final second = register(toolCallId: 'call-b');

      registry.release(first);
      expect(busySessions, contains(sessionId));

      registry.release(second);
      expect(busySessions, isNot(contains(sessionId)));
    },
  );

  test(
    'a move releases only its own hold and a foreground sibling stays held',
    () async {
      final moved = register(toolCallId: 'call-moved');
      final sibling = register(toolCallId: 'call-sibling');
      final pending = Completer<ToolExecutionResult>();
      registry.move(moved, future: pending.future);

      expect(
        busySessions,
        contains(sessionId),
        reason: 'the sibling still runs in the foreground of its turn',
      );

      registry.release(sibling);
      expect(busySessions, isNot(contains(sessionId)));

      pending.complete(ToolExecutionResult.text('done'));
      await moved.settled.future;
    },
  );

  test('moving every command of a session leaves no queue hold behind',
      () async {
    final first = register(toolCallId: 'call-a');
    final second = register(toolCallId: 'call-b');
    final pending = Completer<ToolExecutionResult>();

    registry.move(first, future: pending.future);
    expect(busySessions, contains(sessionId));

    registry.move(second, future: pending.future);
    expect(busySessions, isNot(contains(sessionId)));

    pending.complete(ToolExecutionResult.text('done'));
    await Future.wait([first.settled.future, second.settled.future]);
  });

  test(
    'a moved task persists running then records its terminal outcome',
    () async {
      final task = register();
      registry.recordProgress(task.taskId, {
        'process': {'pid': 11, 'start_identity': 'start-11'},
      });
      final result = Completer<ToolExecutionResult>();
      registry.move(task, future: result.future);

      final running = records.findTask(task.taskId)!;
      expect(running.status, BackgroundToolTaskStatus.running);
      expect(running.processFingerprint, {
        'pid': 11,
        'start_identity': 'start-11',
      });
      expect(running.movedAt, isNotNull);
      expect(
        busySessions,
        isNot(contains(sessionId)),
        reason: 'a move releases the hold: a moved call no longer blocks the '
            'queue, the same as a background start',
      );

      result.complete(ToolExecutionResult.text('done in background'));
      await task.settled.future;

      expect(
        records.findTask(task.taskId)!.status,
        BackgroundToolTaskStatus.done,
      );
      expect(busySessions, isNot(contains(sessionId)));
    },
  );

  test(
    'a process started after move persists its fingerprint once while running',
    () async {
      state.db.execute('''
        CREATE TABLE fp_writes (n INTEGER);
        CREATE TRIGGER count_fp_writes
        AFTER UPDATE OF process_fingerprint ON background_tool_tasks
        BEGIN INSERT INTO fp_writes (n) VALUES (1); END;
      ''');
      registry = ToolBackgroundRegistry(
        repository: records,
        busySessions: busySessions,
        moveAfter: Duration.zero,
      );
      final scope = RunCancellationScope(
        sessionId: sessionId,
        workItemId: null,
        runId: 'run-late-fp',
        generation: 1,
      );
      final result = Completer<ToolExecutionResult>();
      void Function(Map<String, dynamic>)? emitProgress;
      final execution = registry.runOrMove(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: 'call-late-fp',
          name: 'shell_execute',
          arguments: const {},
        ),
        runScope: scope,
        run: (_, onProgress) {
          emitProgress = onProgress;
          return result.future;
        },
        onForegroundProgress: (_) {},
      );

      final outcome = await execution;
      final task = outcome.moved!;
      expect(records.findTask(task.taskId)!.processFingerprint, isNull);

      emitProgress!({'stdout': 'waiting'});
      expect(records.findTask(task.taskId)!.processFingerprint, isNull);
      expect(
        state.db.select('SELECT COUNT(*) AS n FROM fp_writes').first['n'],
        0,
      );

      final fp = {'pid': 77, 'start_identity': 'start-77'};
      emitProgress!({'process': fp, 'stdout': 'started'});
      expect(records.findTask(task.taskId)!.processFingerprint, fp);
      expect(
        records.findTask(task.taskId)!.status,
        BackgroundToolTaskStatus.running,
      );

      // Output chunks carrying the same fingerprint do not rewrite the row.
      emitProgress!({'process': fp, 'stdout': 'more output'});
      expect(
        state.db.select('SELECT COUNT(*) AS n FROM fp_writes').first['n'],
        1,
      );

      // Direct recordProgress persists a new fingerprint after move as well.
      final fp2 = {'pid': 88, 'start_identity': 'start-88'};
      registry.recordProgress(task.taskId, {'process': fp2});
      expect(records.findTask(task.taskId)!.processFingerprint, fp2);
      expect(
        state.db.select('SELECT COUNT(*) AS n FROM fp_writes').first['n'],
        2,
      );

      result.complete(ToolExecutionResult.text('done'));
      await task.settled.future;
    },
  );

  test(
    'a failed terminal write releases the hold and answers the waiter',
    () async {
      state.db.execute('''
      CREATE TRIGGER reject_background_terminal
      BEFORE UPDATE ON background_tool_tasks
      BEGIN SELECT RAISE(ABORT, 'test terminal failure'); END;
    ''');
      final task = register();
      final result = Completer<ToolExecutionResult>();
      registry.move(task, future: result.future);

      result.complete(ToolExecutionResult.text('done in background'));
      // A failed UPDATE must never leave the cancel waiter hanging.
      await task.settled.future.timeout(const Duration(seconds: 2));

      expect(busySessions, isNot(contains(sessionId)));
      expect(registry.hasRunningTasksFor(sessionId), isFalse);
      expect(
        records.findTask(task.taskId)!.status,
        BackgroundToolTaskStatus.running,
        reason: 'the durable row is left for startup reconciliation',
      );
    },
  );

  test(
    'a failed terminal write stays pending and persists when storage recovers',
    () async {
      final reDriven = <String>[];
      busySessions = SessionBusyProjection(onLastRelease: reDriven.add);
      registry = ToolBackgroundRegistry(
        repository: records,
        busySessions: busySessions,
      );
      state.db.execute('''
      CREATE TABLE terminal_fault (id INTEGER PRIMARY KEY);
      INSERT INTO terminal_fault (id) VALUES (1);
      CREATE TABLE terminal_writes (n INTEGER);
      CREATE TRIGGER reject_background_terminal
      BEFORE UPDATE ON background_tool_tasks
      WHEN (SELECT COUNT(*) FROM terminal_fault) > 0
      BEGIN SELECT RAISE(ABORT, 'test terminal failure'); END;
    ''');
      final task = register();
      // Counts only this task's successful terminal write.
      state.db.execute('''
      CREATE TRIGGER count_background_terminal
      AFTER UPDATE ON background_tool_tasks
      WHEN NEW.task_id = '${task.taskId}'
      BEGIN INSERT INTO terminal_writes (n) VALUES (1); END;
    ''');
      final result = Completer<ToolExecutionResult>();
      registry.move(task, future: result.future);

      result.complete(ToolExecutionResult.text('done in background'));
      await task.settled.future.timeout(const Duration(seconds: 2));
      expect(
        records.findTask(task.taskId)!.status,
        BackgroundToolTaskStatus.running,
      );
      expect(reDriven, [sessionId], reason: 'the hold ended exactly once');

      // Storage recovers; the next registry write retries the pending record.
      // The next task lives in another session so its own release cannot
      // explain a re-drive of the first one.
      state.db.execute('DELETE FROM terminal_fault');
      final next = registry.register(
        sessionId: SessionManager().createSession('model-252').sessionId,
        toolCall: ToolCall(
          id: 'call-next',
          name: 'shell_execute',
          arguments: const {},
        ),
        runId: 'run-next',
        generation: 1,
      );
      final nextResult = Completer<ToolExecutionResult>();
      registry.move(next, future: nextResult.future);
      nextResult.complete(ToolExecutionResult.text('next'));
      await next.settled.future.timeout(const Duration(seconds: 2));

      expect(
        records.findTask(task.taskId)!.status,
        BackgroundToolTaskStatus.done,
        reason: 'the original status is persisted once storage works',
      );
      expect(
        state.db.select('SELECT COUNT(*) AS n FROM terminal_writes').first['n'],
        1,
        reason: 'exactly one terminal write',
      );
      expect(busySessions, isNot(contains(sessionId)));
      expect(
        reDriven.where((id) => id == sessionId),
        [sessionId],
        reason: 'the queue is never blocked again',
      );
    },
  );

  test('exit flushes pending records without constructing an unused registry', () async {
    var created = false;
    getIt.registerLazySingleton<ToolBackgroundRegistry>(() {
      created = true;
      return registry;
    });
    addTearDown(() => getIt.unregister<ToolBackgroundRegistry>());
    flushBackgroundToolTerminalWritesOnExit();
    expect(created, isFalse);

    final registered = getIt<ToolBackgroundRegistry>();
    state.db.execute('''
      CREATE TRIGGER reject_exit_terminal BEFORE UPDATE ON background_tool_tasks
      BEGIN SELECT RAISE(ABORT, 'test exit failure'); END;
    ''');
    final task = register();
    registered.move(task, future: Future.value(ToolExecutionResult.text('done')));
    await task.settled.future;
    expect(records.findTask(task.taskId)!.status, BackgroundToolTaskStatus.running);

    state.db.execute('DROP TRIGGER reject_exit_terminal');
    flushBackgroundToolTerminalWritesOnExit();
    expect(records.findTask(task.taskId)!.status, BackgroundToolTaskStatus.done);
  });

  test('a terminal write failure is retried once before it is contained',
      () async {
    final failing = _CountingFailureRepository(state);
    registry = ToolBackgroundRegistry(
      repository: failing,
      busySessions: busySessions,
    );
    final task = register();
    final result = Completer<ToolExecutionResult>();
    registry.move(task, future: result.future);

    result.complete(ToolExecutionResult.text('done in background'));
    await task.settled.future.timeout(const Duration(seconds: 2));

    expect(failing.attempts, 2, reason: 'one bounded retry');
    expect(busySessions, isNot(contains(sessionId)));
  });

  test('a terminal record retried later still delivers its second entry',
      () async {
    final failing = _FailThenRecoverRepository(state);
    final delivery = _RecordingDelivery();
    final recovering = ToolBackgroundRegistry(
      repository: failing,
      busySessions: busySessions,
      delivery: delivery,
    );
    final first = recovering.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-first', name: 'shell_execute', arguments: const {}),
      runId: 'run-1',
      generation: 1,
    );
    recovering.move(first, future: Future.value(ToolExecutionResult.text('done')));
    await first.settled.future;
    expect(delivery.settled, isEmpty, reason: 'both terminal writes failed');

    // The next registry write retries the pending terminal record.
    final pending = Completer<ToolExecutionResult>();
    final second = recovering.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-second', name: 'shell_execute', arguments: const {}),
      runId: 'run-1',
      generation: 1,
    );
    recovering.move(second, future: pending.future);

    expect(delivery.settled.map((entry) => entry.taskId), [first.taskId]);
    // The settlement's runtime is kept with the owed outcome, so the retried
    // delivery reports the call's run instead of the retry time.
    expect(delivery.settled.single.runtime, isNotNull);
    pending.complete(ToolExecutionResult.text('done'));
    await second.settled.future;
  });

  test('the settlement hands over the whole run from the call start', () async {
    final delivery = _RecordingDelivery();
    final settling = ToolBackgroundRegistry(
      repository: records,
      busySessions: busySessions,
      delivery: delivery,
    );
    final started = DateTime.now().toUtc().subtract(const Duration(seconds: 4));
    final moved = settling.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-runtime', name: 'shell_execute', arguments: const {}),
      runId: 'run-1',
      generation: 1,
      startedAt: started,
    );
    final pending = Completer<ToolExecutionResult>();
    settling.move(moved, future: pending.future);
    pending.complete(ToolExecutionResult.text('done'));
    await moved.settled.future;

    // Measured from the call's start to its settlement, not from the move.
    expect(
      delivery.settled.single.runtime,
      greaterThanOrEqualTo(const Duration(seconds: 4)),
    );
  });

  test(
    'a rejected move returns the original result without detaching',
    () async {
      state.db.execute('''
      CREATE TRIGGER reject_background_move BEFORE INSERT ON background_tool_tasks
      BEGIN SELECT RAISE(ABORT, 'test move failure'); END;
    ''');
      registry = ToolBackgroundRegistry(
        repository: records,
        busySessions: busySessions,
        moveAfter: Duration.zero,
      );
      final scope = RunCancellationScope(
        sessionId: sessionId,
        workItemId: null,
        runId: 'run-1',
        generation: 1,
      );
      final result = Completer<ToolExecutionResult>();
      final execution = registry.runOrMove(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: 'call-1',
          name: 'shell_execute',
          arguments: const {},
        ),
        runScope: scope,
        run: (_, _) => result.future,
        onForegroundProgress: (_) {},
      );
      Timer.run(
        () => result.complete(ToolExecutionResult.text('original result')),
      );

      final outcome = await execution;
      expect(outcome.moved, isNull);
      expect(outcome.result.displayText, 'original result');
      expect(records.findTasksForSession(sessionId), isEmpty);
      expect(registry.hasRunningTasksFor(sessionId), isFalse);
    },
  );

  test('Stop before the move timer cannot detach a cancelling call', () async {
    registry = ToolBackgroundRegistry(
      repository: records,
      busySessions: busySessions,
      moveAfter: Duration.zero,
    );
    final scope = RunCancellationScope(
      sessionId: sessionId,
      workItemId: null,
      runId: 'run-1',
      generation: 1,
    );
    final cleanup = Completer<void>();
    final execution = registry.runOrMove(
      sessionId: sessionId,
      toolCall: ToolCall(
        id: 'call-1',
        name: 'shell_execute',
        arguments: const {},
      ),
      runScope: scope,
      run: (taskScope, _) async {
        taskScope.register('process', () => cleanup.future);
        await cleanup.future;
        return ToolExecutionResult.text('cancelled', isError: true);
      },
      onForegroundProgress: (_) {},
    );
    final stopped = scope.cancel(reason: RunCancellationReason.userStop);
    Timer.run(cleanup.complete);

    final outcome = await execution;
    await stopped;
    expect(outcome.moved, isNull);
    expect(outcome.result.displayText, 'cancelled');
    expect(records.findTasksForSession(sessionId), isEmpty);
  });

  test('a failed moved task is recorded as an error', () async {
    final task = register();
    final result = Completer<ToolExecutionResult>();
    registry.move(task, future: result.future);

    result.complete(ToolExecutionResult.text('boom', isError: true));
    await task.settled.future;

    expect(
      records.findTask(task.taskId)!.status,
      BackgroundToolTaskStatus.error,
    );
  });

  test('a moved permission refusal keeps the immediate answer', () async {
    final appender = _RecordingAppender();
    final delivery = BackgroundResultDeliveryService(
      repository: () => records,
      serializeOperation: <T>(String session, Future<T> Function() action) =>
          action(),
      runnerFor: (_) => appender,
      activeRunnerFor: (_) => null,
      isSessionBusy: (_) => false,
      isCompacting: (_) => false,
      hasQueued: (_) => false,
      drainQueue: (_) {},
      startWake: (_, _, _) async {},
      retryAfterCompaction: (_, _) {},
    );
    registry = ToolBackgroundRegistry(
      repository: records,
      busySessions: busySessions,
      delivery: delivery,
    );
    const command = 'rm -rf build';
    final task = registry.register(
      sessionId: sessionId,
      toolCall: ToolCall(
        id: 'call-refused',
        name: 'shell_execute',
        arguments: const {'command': command},
      ),
      runId: 'run-1',
      generation: 1,
    );
    // The real error the permission manager throws, not a hand-made code.
    final refusal = ToolPermissionDeniedException(
      InteractiveRequestAnswer.forDecision(
        toolName: 'shell_execute',
        arguments: const {'command': command},
        decision: const {'allowed': false},
      ).text,
    );
    registry.move(task, future: Future<ToolExecutionResult>.error(refusal));
    await task.settled.future;
    await delivery.retry(sessionId);

    expect(
      appender.rows.single.content,
      'Error executing tool: $refusal',
      reason: 'the immediate refusal text, byte for byte',
    );
    expect(command.allMatches(appender.rows.single.content!), hasLength(1));

    final failedTask = register(toolCallId: 'call-failed');
    registry.move(
      failedTask,
      future: Future<ToolExecutionResult>.error(StateError('execution failed')),
    );
    await failedTask.settled.future;
    await delivery.retry(sessionId);

    expect(appender.rows, hasLength(2));
    expect(appender.rows.last.content, contains('failed.'));
    expect(appender.rows.last.content, contains('Error: execution_failed'));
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
    expect(
      records.findTask(task.taskId)!.cancelReason,
      'userStop',
      reason: 'the stop cause is durable before the delivery wakes anything',
    );
  });

  test(
    'a command that exited before Stop keeps its result, label, and wake',
    () async {
      final appender = _RecordingAppender();
      final wakes = <String>[];
      final delivery = BackgroundResultDeliveryService(
        repository: () => records,
        serializeOperation: <T>(String _, Future<T> Function() action) =>
            action(),
        runnerFor: (_) => appender,
        activeRunnerFor: (_) => null,
        isSessionBusy: (_) => false,
        isCompacting: (_) => false,
        hasQueued: (_) => false,
        drainQueue: (_) {},
        startWake: (_, id, _) async {
          wakes.add(id);
        },
        retryAfterCompaction: (_, _) {},
      );
      registry = ToolBackgroundRegistry(
        repository: records,
        busySessions: busySessions,
        delivery: delivery,
      );
      final task = register();
      final result = Completer<ToolExecutionResult>();
      registry.move(task, future: result.future);

      // The backend observed exit before Stop, but has not returned output.
      final stop = registry.cancelToolCall(sessionId, task.toolCallId);
      const output = '{"output":"complete output","duration_ms":3,"exit_code":0}';
      result.complete(ToolExecutionResult.text(output));
      expect(await stop, isTrue);
      await delivery.retry(sessionId);

      final record = records.findTask(task.taskId)!;
      expect(record.cancelReason, isNull);
      final entry = appender.rows.single;
      expect(
        entry.content,
        contains('Background task ${task.taskId} finished.'),
      );
      expect(entry.content, endsWith(output));
      expect(wakes, ['background-wake:${task.taskId}']);
    },
  );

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

  test(
    'cancelling before the move runs cleanup and releases the session',
    () async {
      final task = register();
      var cleaned = 0;
      task.cancellationScope.register('process', () async => cleaned++);

      await registry.cancel(task.taskId);

      expect(cleaned, 1);
      expect(busySessions, isNot(contains(sessionId)));
      expect(records.findTask(task.taskId), isNull);
    },
  );

  test('the first entry carries the partial output and names the task', () {
    final task = register();
    registry.recordProgress(task.taskId, {
      'stdout': 'line one\n',
      'stderr': '',
    });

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

  test('a Client move request detaches the call now, not at the timer', () async {
    registry = ToolBackgroundRegistry(
      repository: records,
      busySessions: busySessions,
      moveAfter: const Duration(minutes: 10),
    );
    final scope = RunCancellationScope(
      sessionId: sessionId,
      workItemId: null,
      runId: 'run-1',
      generation: 1,
    );
    final result = Completer<ToolExecutionResult>();
    final execution = registry.runOrMove(
      sessionId: sessionId,
      toolCall: ToolCall(
        id: 'call-manual',
        name: 'shell_execute',
        arguments: const {},
      ),
      runScope: scope,
      run: (_, _) => result.future,
      onForegroundProgress: (_) {},
    );
    await Future<void>.delayed(Duration.zero);

    expect(registry.requestMove(sessionId, 'call-manual'), isTrue);
    final outcome = await execution;

    expect(outcome.moved, isNotNull);
    expect(
      outcome.result.displayText,
      contains('Still running in the background as task'),
    );
    expect(
      records.findTask(outcome.moved!.taskId)!.status,
      BackgroundToolTaskStatus.running,
    );
    // An already moved call and an unknown one change nothing.
    expect(registry.requestMove(sessionId, 'call-manual'), isFalse);
    expect(registry.requestMove(sessionId, 'call-missing'), isFalse);

    result.complete(ToolExecutionResult.text('done'));
    await outcome.moved!.settled.future;
  });

  test('list Cancel ends a durable waiting task after a restart', () async {
    final delivery = _RecordingDelivery();
    registry = ToolBackgroundRegistry(
      repository: records,
      busySessions: busySessions,
      delivery: delivery,
    );
    final now = DateTime.utc(2026, 12, 23, 10);
    records.insertTask(
      BackgroundToolTaskRecord(
        taskId: 'task-waiting',
        sessionId: sessionId,
        toolCallId: 'call-waiting',
        toolName: 'shell_execute',
        runId: 'run-1',
        generation: 1,
        status: BackgroundToolTaskStatus.awaitingUser,
        createdAt: now,
        updatedAt: now,
      ),
    );
    final checkpoints = SuspendedCheckpointRepository(state);
    checkpoints.saveSuspendedCheckpoint(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-waiting',
        sessionId: sessionId,
        requestId: 'request-waiting',
        toolCallId: 'call-waiting',
        toolName: 'shell_execute',
        status: 'awaiting_permission',
        toolArguments: const {},
        permissionPayload: const {},
        createdAt: now,
        updatedAt: now,
      ),
    );

    expect(await registry.cancelToolCall(sessionId, 'call-waiting'), isTrue);

    expect(
      records.findTask('task-waiting')!.status,
      BackgroundToolTaskStatus.cancelled,
    );
    expect(checkpoints.listSuspendedCheckpoints(), isEmpty);
    expect(delivery.settled, hasLength(1));
    expect(delivery.settled.single.taskId, 'task-waiting');
    expect(
      delivery.settled.single.status,
      BackgroundToolTaskStatus.cancelled,
    );

    // A second Cancel has nothing left to end and delivers nothing more.
    expect(await registry.cancelToolCall(sessionId, 'call-waiting'), isFalse);
    expect(delivery.settled, hasLength(1));
  });

  test('list Cancel leaves a claimed card to its decision', () async {
    final delivery = _RecordingDelivery();
    registry = ToolBackgroundRegistry(
      repository: records,
      busySessions: busySessions,
      delivery: delivery,
    );
    final now = DateTime.utc(2026, 12, 23, 10);
    records.insertTask(
      BackgroundToolTaskRecord(
        taskId: 'task-claimed',
        sessionId: sessionId,
        toolCallId: 'call-claimed',
        toolName: 'shell_execute',
        runId: 'run-1',
        generation: 1,
        status: BackgroundToolTaskStatus.awaitingUser,
        createdAt: now,
        updatedAt: now,
      ),
    );
    final checkpoints = SuspendedCheckpointRepository(state);
    checkpoints.saveSuspendedCheckpoint(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-claimed',
        sessionId: sessionId,
        requestId: 'request-claimed',
        toolCallId: 'call-claimed',
        toolName: 'shell_execute',
        status: 'decision_ready',
        resolvedDecision: const {'allowed': true},
        toolArguments: const {},
        permissionPayload: const {},
        createdAt: now,
        updatedAt: now,
      ),
    );

    expect(await registry.cancelToolCall(sessionId, 'call-claimed'), isFalse);

    expect(
      records.findTask('task-claimed')!.status,
      BackgroundToolTaskStatus.awaitingUser,
      reason: 'the persisted decision owns the wait, so Cancel writes nothing',
    );
    expect(
      checkpoints.getSuspendedCheckpointByRequestId('request-claimed'),
      isNotNull,
    );
    expect(delivery.settled, isEmpty);
  });

  test('list Cancel is scoped to the named session', () async {
    final delivery = _RecordingDelivery();
    registry = ToolBackgroundRegistry(
      repository: records,
      busySessions: busySessions,
      delivery: delivery,
    );
    final other = SessionManager().createSession('model-252-other').sessionId;
    final now = DateTime.utc(2026, 12, 23, 10);
    records.insertTask(
      BackgroundToolTaskRecord(
        taskId: 'task-other',
        sessionId: other,
        toolCallId: 'call-shared',
        toolName: 'shell_execute',
        runId: 'run-1',
        generation: 1,
        status: BackgroundToolTaskStatus.awaitingUser,
        createdAt: now,
        updatedAt: now,
      ),
    );

    expect(await registry.cancelToolCall(sessionId, 'call-shared'), isFalse);

    expect(
      records.findTask('task-other')!.status,
      BackgroundToolTaskStatus.awaitingUser,
    );
    expect(delivery.settled, isEmpty);
  });

  test('the tool-row x cancels exactly the named call', () async {
    final first = register(toolCallId: 'call-a');
    final second = register(toolCallId: 'call-b');
    var cleaned = 0;
    first.cancellationScope.register('process', () async => cleaned++);

    expect(await registry.cancelToolCall(sessionId, 'call-a'), isTrue);

    expect(cleaned, 1);
    expect(first.cancellationScope.reason, RunCancellationReason.userStop);
    expect(registry.task(first.taskId), isNull);
    expect(
      registry.task(second.taskId),
      isNotNull,
      reason: 'a sibling call keeps running',
    );
    expect(await registry.cancelToolCall(sessionId, 'call-missing'), isFalse);
    registry.release(second);
  });

  test('a model stop reaches the task scope with its own reason', () async {
    final task = register(toolCallId: 'call-assistant');
    final gate = Completer<ToolExecutionResult>();
    registry.move(task, future: gate.future);

    final stopping = registry.cancelToolCall(
      sessionId,
      'call-assistant',
      reason: RunCancellationReason.assistantStop,
    );
    expect(task.cancellationScope.reason, RunCancellationReason.assistantStop);
    gate.complete(
      ToolExecutionResult.text(
        'Command stopped by the assistant.',
        isError: true,
      ),
    );

    expect(await stopping, isTrue);
    expect(
      records.findTask(task.taskId)!.status,
      BackgroundToolTaskStatus.cancelled,
    );
  });

  test('a claimed call stopped by the model reports the model wording',
      () async {
    final task = register(toolCallId: 'call-claimed-assistant');
    await task.cancellationScope.cancel(
      reason: RunCancellationReason.assistantStop,
    );

    final outcome = registry.claimedCancellationOutcome(task);

    expect(
      outcome.result.displayText,
      'Error: Command stopped by the assistant.',
    );
    expect(outcome.block['state'], 'cancelled');
  });

  test('failed fingerprint writes stop retrying after the bound without '
      'dropping the live task', () async {
    final failing = _CountingFailureRepository(state);
    final failingRegistry = ToolBackgroundRegistry(repository: failing);
    final task = failingRegistry.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-fp-fail', name: 'shell_execute', arguments: const {}),
      runId: 'run-fp-fail',
      generation: 1,
    );
    final pending = Completer<ToolExecutionResult>();
    failingRegistry.move(task, future: pending.future);

    final fp1 = {'pid': 91, 'start_identity': 's-91'};
    for (var i = 0; i < 5; i++) {
      failingRegistry.recordProgress(task.taskId, {'process': fp1, 'stdout': '$i'});
    }
    expect(failing.attempts, 3);
    expect(failingRegistry.task(task.taskId), isNotNull);

    failingRegistry.recordProgress(
      task.taskId,
      {'process': {'pid': 92, 'start_identity': 's-92'}},
    );
    expect(failing.attempts, 4);

    pending.complete(ToolExecutionResult.text('done'));
    await task.settled.future;
  });
}

/// Records what the registry hands the second-entry owner.
class _RecordingDelivery implements BackgroundEntryDelivery {
  final List<
    ({String taskId, BackgroundToolTaskStatus status, Duration? runtime})
  >
  settled = [];

  @override
  void onTaskSettled(
    BackgroundToolTask task,
    ToolExecutionResult result,
    BackgroundToolTaskStatus status, {
    Duration? runtime,
  }) {
    settled.add((taskId: task.taskId, status: status, runtime: runtime));
  }
}

/// Counts terminal writes and fails every one, so a test can prove the
/// registry's bounded retry without a storage side effect that a rolled-back
/// transaction would discard.
class _CountingFailureRepository extends BackgroundToolTaskRepository {
  _CountingFailureRepository(super.state);

  int attempts = 0;

  @override
  BackgroundToolTaskRecord? transition({
    required String taskId,
    required BackgroundToolTaskStatus to,
    Map<String, dynamic>? processFingerprint,
    String? resultMessageId,
    String? cancelReason,
    DateTime? deadlineAt,
    DateTime? at,
  }) {
    attempts++;
    throw StateError('terminal storage failure');
  }
}

/// Fails the first two terminal writes, then stores them like the real owner.
class _FailThenRecoverRepository extends BackgroundToolTaskRepository {
  _FailThenRecoverRepository(super.state);

  int failuresRemaining = 2;

  @override
  BackgroundToolTaskRecord? transition({
    required String taskId,
    required BackgroundToolTaskStatus to,
    Map<String, dynamic>? processFingerprint,
    String? resultMessageId,
    String? cancelReason,
    DateTime? deadlineAt,
    DateTime? at,
  }) {
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw StateError('terminal storage failure');
    }
    return super.transition(
      taskId: taskId,
      to: to,
      processFingerprint: processFingerprint,
      resultMessageId: resultMessageId,
      cancelReason: cancelReason,
      deadlineAt: deadlineAt,
      at: at,
    );
  }
}
