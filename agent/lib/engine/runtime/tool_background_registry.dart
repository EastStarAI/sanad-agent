import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../../capabilities/tools/background_call_arguments.dart';
import '../../core/models/tool_call.dart';
import '../../core/models/tool_execution_result.dart';
import '../../evolution/db/runtime/background_tool_task_repository.dart';
import 'run_cancellation_scope.dart';
import 'session_busy_projection.dart';

/// One live background tool task.
///
/// It owns the still-running call's future, the task's own
/// [RunCancellationScope] (the execution backend registers its process cleanup
/// there), the move/deadline times, and the last execution progress, which
/// carries the process fingerprint. The durable row is written when the task
/// moves, so a call that stays in the foreground leaves no record.
class BackgroundToolTask {
  final String taskId;
  final String sessionId;
  final String toolCallId;
  final String toolName;
  final String runId;
  final int generation;
  final RunCancellationScope cancellationScope;
  final DateTime startedAt;

  /// The call's input arguments, for the second entry's command line.
  final Map<String, dynamic> arguments;
  final Completer<void> settled = Completer<void>();

  /// Completed when a Client asks this still-foreground call to move now.
  final Completer<void> moveRequested = Completer<void>();
  DateTime? movedAt;

  /// The durable deadline, recorded information only: timers are armed from
  /// [budget] and [activeTime], never from this wall-clock instant.
  DateTime? deadlineAt;

  /// The call's total budget from `timeout_ms`, or null when it has none.
  Duration? budget;

  /// Monotonic running time of the call, stopped while it waits for an
  /// approval, so a wall-clock step can neither shorten nor extend the
  /// deadline.
  final Stopwatch activeTime = Stopwatch();

  /// The armed task deadline, or null while none is armed.
  Timer? deadlineTimer;
  Future<ToolExecutionResult>? future;
  Map<String, dynamic> lastProgress = const {};
  BackgroundToolTaskStatus status = BackgroundToolTaskStatus.running;

  /// Whether this task currently holds its session's queue.
  ///
  /// A task started by the model with `background: true` never holds it (a
  /// server or watcher does not block the next message), and an interactive
  /// task releases it as soon as it waits for the user. Send now releases it
  /// without cancelling the task.
  bool holdsQueue;

  /// Whether the model started this call directly in the background.
  final bool startedInBackground;

  /// What the model must be told about clamped reserved arguments.
  final List<String> notes;

  BackgroundToolTask({
    required this.taskId,
    required this.sessionId,
    required this.toolCallId,
    required this.toolName,
    required this.runId,
    required this.generation,
    required this.cancellationScope,
    required this.startedAt,
    this.arguments = const {},
    this.startedInBackground = false,
    this.notes = const [],
  }) : holdsQueue = !startedInBackground;

  /// The record-only carrier the delivery owner reads for a task that is
  /// already dead: identity and nothing that owns a process or a cancellation.
  factory BackgroundToolTask.fromRecord(BackgroundToolTaskRecord record) =>
      BackgroundToolTask(
        taskId: record.taskId,
        sessionId: record.sessionId,
        toolCallId: record.toolCallId,
        toolName: record.toolName,
        runId: record.runId,
        generation: record.generation,
        cancellationScope: RunCancellationScope(
          sessionId: record.sessionId,
          runId: record.runId,
          workItemId: null,
          generation: record.generation,
        ),
        startedAt: record.createdAt,
      );

  bool get isMoved => movedAt != null;

  /// Asks the still-foreground call to move now. Returns false once it already
  /// moved (or the request was made), so a repeated request is a no-op.
  bool requestMove() {
    if (isMoved || moveRequested.isCompleted) return false;
    moveRequested.complete();
    return true;
  }

  /// The process fingerprint the last progress report carried, in the exact
  /// shape `ProcessFingerprint.toJson` writes.
  Map<String, dynamic>? get processFingerprint {
    final process = lastProgress['process'];
    if (process is! Map) return null;
    return Map<String, dynamic>.from(process);
  }

  /// The bounded partial output the command produced before the move.
  String get partialOutput {
    final stdout = lastProgress['stdout']?.toString() ?? '';
    final stderr = lastProgress['stderr']?.toString() ?? '';
    if (stderr.isEmpty) return stdout;
    if (stdout.isEmpty) return 'STDERR:\n$stderr';
    return '$stdout\nSTDERR:\n$stderr';
  }

  /// The first entry the model reads: the partial output, then the move notice
  /// naming this task. Exact copy is pinned by the plan appendix and a spec
  /// test.
  String firstEntryText() {
    final notice =
        'Still running in the background as task $taskId. The result will '
        'arrive in this conversation by itself. Do not wait, sleep or check '
        'for it. Go on with work that does not depend on it, or end your '
        'reply; you will continue when it arrives.';
    final output = partialOutput.trimRight();
    final text = output.isEmpty ? notice : '$output\n$notice';
    return notes.isEmpty ? text : '${notes.join('\n')}\n$text';
  }

  /// The additive `background` block the live tool event carries.
  ///
  /// [state] reports a terminal state the durable row deliberately does not
  /// hold yet: a claimed call whose own scope closed while it ran is ended by
  /// the event's row, not by a terminal record that a restart would deliver
  /// again.
  Map<String, dynamic> toEventBlock({BackgroundToolTaskStatus? state}) => {
    'state': (state ?? status).storageName,
    'task_id': taskId,
    'moved_at': ?movedAt?.toIso8601String(),
    'deadline_at': ?deadlineAt?.toIso8601String(),
  };
}

/// Daemon-wide owner of the live background tool tasks, per session.
///
/// A call that passes its move time becomes a task: the registry takes its
/// future, keeps its own cancellation scope and holds the session in the one
/// busy projection. Stop cancels the turn's run scope and therefore leaves the
/// task running; only the task's own scope (the tool-row x or the panel's stop
/// icon) cancels it.
class ToolBackgroundRegistry {
  /// The fixed time a call may stay in the foreground before it moves. The
  /// per-call value is chosen by the agent in a later task (252e).
  static const Duration defaultMoveAfter = Duration(seconds: 30);

  final BackgroundToolTaskRepository _repository;
  final SessionBusyProjection _busySessions;
  final Duration moveAfter;
  final Uuid _uuid;
  final BackgroundEntryDelivery? _delivery;
  final Map<String, BackgroundToolTask> _tasks = {};
  static const int _maxFingerprintWriteFailures = 3;
  final Map<String, Map<String, dynamic>> _persistedFingerprints = {};
  final Map<String, ({Map<String, dynamic> fingerprint, int count})>
  _fingerprintWriteFailures = {};
  final Map<String, _PendingTerminalWrite> _pendingTerminalWrites = {};
  final Map<String, int> _approvalPauses = {};

  /// The wall clock, injectable so a test can prove that a clock step never
  /// moves a timer. Only recorded timestamps read it.
  final DateTime Function() _clock;

  ToolBackgroundRegistry({
    required BackgroundToolTaskRepository repository,
    SessionBusyProjection? busySessions,
    BackgroundEntryDelivery? delivery,
    this.moveAfter = defaultMoveAfter,
    Uuid uuid = const Uuid(),
    DateTime Function()? clock,
  }) : _repository = repository,
       _busySessions = busySessions ?? SessionBusyProjection(),
       _delivery = delivery,
       _uuid = uuid,
       _clock = clock ?? (() => DateTime.now().toUtc());

  /// Creates the live task of one call: its own cancellation scope and its
  /// hold on the session. The record is not durable until it moves.
  BackgroundToolTask register({
    required String sessionId,
    required ToolCall toolCall,
    required String runId,
    required int generation,
    String? workItemId,
    DateTime? startedAt,
    bool startedInBackground = false,
    List<String> notes = const [],
  }) {
    final task = BackgroundToolTask(
      taskId: _uuid.v4(),
      sessionId: sessionId,
      toolCallId: toolCall.id,
      toolName: toolCall.name,
      runId: runId,
      generation: generation,
      cancellationScope: RunCancellationScope(
        sessionId: sessionId,
        runId: runId,
        workItemId: workItemId,
        generation: generation,
      ),
      startedAt: startedAt ?? _clock(),
      arguments: toolCall.arguments,
      startedInBackground: startedInBackground,
      notes: notes,
    );
    _tasks[task.taskId] = task;
    if (task.holdsQueue) _busySessions.holdTask(task.sessionId);
    return task;
  }

  BackgroundToolTask? task(String taskId) => _tasks[taskId];

  /// Reattaches a durable moved task whose process has not spawned yet (for
  /// example, an approval answered after restart) so its spawn fingerprint and
  /// cancellation belong to the claimed task id instead of a fresh row.
  BackgroundToolTask attachClaimed({
    required BackgroundToolTaskRecord record,
    Map<String, dynamic> arguments = const {},
  }) {
    final existing = _tasks[record.taskId];
    if (existing != null) return existing;
    var status = record.status;
    if (status == BackgroundToolTaskStatus.awaitingUser) {
      final updated = _repository.transition(
        taskId: record.taskId,
        to: BackgroundToolTaskStatus.running,
      );
      status = updated?.status ?? BackgroundToolTaskStatus.running;
    }
    final task = BackgroundToolTask(
      taskId: record.taskId,
      sessionId: record.sessionId,
      toolCallId: record.toolCallId,
      toolName: record.toolName,
      runId: record.runId,
      generation: record.generation,
      cancellationScope: RunCancellationScope(
        sessionId: record.sessionId,
        runId: record.runId,
        workItemId: null,
        generation: record.generation,
      ),
      startedAt: record.createdAt,
      arguments: arguments,
      // Restored background approvals run detached from any turn work item.
      startedInBackground: true,
    )
      ..movedAt = record.movedAt ?? record.createdAt
      ..deadlineAt = record.deadlineAt
      ..status = status;
    if (record.processFingerprint != null) {
      task.lastProgress = {'process': record.processFingerprint};
      _persistedFingerprints[record.taskId] = record.processFingerprint!;
    }
    _tasks[task.taskId] = task;
    return task;
  }

  /// Detaches a live task attached by [attachClaimed] once its resumed call
  /// returns, unblocking any concurrent [cancel] waiter.
  void detachClaimed(String taskId) {
    final task = _tasks.remove(taskId);
    if (task == null) return;
    _persistedFingerprints.remove(taskId);
    _fingerprintWriteFailures.remove(taskId);
    task.deadlineTimer?.cancel();
    task.deadlineTimer = null;
    task.activeTime.stop();
    _approvalPauses.remove(taskId);
    task.cancellationScope.markCompleted();
    _releaseHold(task);
    if (!task.settled.isCompleted) task.settled.complete();
  }

  /// Arms a claimed task's deadline from the timeout restored with its
  /// approval.
  ///
  /// The running time before the restart is not durable, so the whole
  /// reserved timeout is armed again: the restored call can only end later
  /// than it really had left, never earlier. The approval wait is not
  /// counted, because the budget starts now.
  void armClaimedDeadline(BackgroundToolTask task, Duration? timeout) {
    if (timeout == null || task.budget != null) return;
    task.budget = timeout;
    task.activeTime.start();
    _refreshDeadline(task);
    _armDeadline(task);
  }

  /// Every live task of one session, oldest first.
  List<BackgroundToolTask> tasksFor(String sessionId) => [
    for (final task in _tasks.values)
      if (task.sessionId == sessionId) task,
  ]..sort((a, b) => a.startedAt.compareTo(b.startedAt));

  /// Arms the task deadline from its monotonic budget: on expiry the task's
  /// own scope is cancelled with [RunCancellationReason.timeout], so the
  /// tool's registered cleanup ends the work exactly once.
  void _armDeadline(BackgroundToolTask task) {
    task.deadlineTimer?.cancel();
    final budget = task.budget;
    if (budget == null) {
      task.deadlineTimer = null;
      return;
    }
    final remaining = budget - task.activeTime.elapsed;
    task.deadlineTimer = Timer(
      remaining.isNegative ? Duration.zero : remaining,
      () {
        task.deadlineTimer = null;
        if (task.status.isTerminal) return;
        unawaited(
          task.cancellationScope.cancel(reason: RunCancellationReason.timeout),
        );
      },
    );
  }

  /// Suspends a call's deadline while it waits for an approval.
  ///
  /// Waiting for approval is never counted in `timeout_ms`: the monotonic
  /// budget stops, so no wall-clock step during the wait can move the
  /// deadline. Nested waits are counted, and the remaining budget resumes
  /// after the last one. The wait is also an interactive wait: the task is
  /// `awaiting_user` and holds no queue, exactly like a moved question card.
  void pauseDeadlineForApproval(String sessionId, String toolCallId) {
    final task = taskForToolCall(sessionId, toolCallId);
    if (task == null) return;
    final pauses = _approvalPauses[task.taskId] ?? 0;
    _approvalPauses[task.taskId] = pauses + 1;
    if (pauses > 0) return;
    task.activeTime.stop();
    task.deadlineTimer?.cancel();
    task.deadlineTimer = null;
    _refreshDeadline(task);
    markAwaitingUser(task.taskId);
  }

  /// Resumes the deadline after the approval wait ended.
  ///
  /// The call runs again, so it holds the queue and lists as running again
  /// (unless the model started it in the background, which never holds it).
  void resumeDeadlineAfterApproval(String sessionId, String toolCallId) {
    final task = taskForToolCall(sessionId, toolCallId);
    if (task == null) return;
    final pauses = (_approvalPauses[task.taskId] ?? 1) - 1;
    if (pauses > 0) {
      _approvalPauses[task.taskId] = pauses;
      return;
    }
    _approvalPauses.remove(task.taskId);
    if (task.status.isTerminal) return;
    task.activeTime.start();
    _resumeAfterApproval(task);
    _refreshDeadline(task);
    _armDeadline(task);
  }

  /// Rewrites the recorded deadline from the monotonic budget: the time left
  /// is the budget minus the running time, so a pause or a resume is reflected
  /// in the durable row a restart reconciles from.
  void _refreshDeadline(BackgroundToolTask task) {
    final budget = task.budget;
    if (budget == null) return;
    final remaining = budget - task.activeTime.elapsed;
    task.deadlineAt = _clock().add(
      remaining.isNegative ? Duration.zero : remaining,
    );
    if (!task.isMoved) return;
    _repository.transition(
      taskId: task.taskId,
      to: task.status,
      deadlineAt: task.deadlineAt,
    );
  }

  /// Ends one approval wait on the task itself: back to running, holding the
  /// queue again, and the durable row follows.
  void _resumeAfterApproval(BackgroundToolTask task) {
    if (task.status != BackgroundToolTaskStatus.awaitingUser) return;
    task.status = BackgroundToolTaskStatus.running;
    if (!task.startedInBackground && !task.holdsQueue) {
      task.holdsQueue = true;
      _busySessions.holdTask(task.sessionId);
    }
    if (task.isMoved) {
      _repository.transition(
        taskId: task.taskId,
        to: BackgroundToolTaskStatus.running,
      );
    }
  }

  /// The outcome of a claimed call whose own scope closed while it ran (Stop
  /// or its deadline).
  ///
  /// Its late output is not publishable, so the task's cancellation is the one
  /// authoritative result. The block reports the terminal state on the call's
  /// real history row; no terminal record is written, because a restart would
  /// deliver that record as a second entry.
  ({ToolExecutionResult result, Map<String, dynamic> block})
  claimedCancellationOutcome(BackgroundToolTask task) {
    final timedOut =
        task.cancellationScope.reason == RunCancellationReason.timeout;
    return (
      result: ToolExecutionResult.text(
        timedOut
            ? 'Error: Tool execution timed out.'
            : 'Error: Tool execution cancelled.',
        isError: true,
        errorCode: timedOut
            ? ToolResultErrorCode.timedOut
            : ToolResultErrorCode.executionFailed,
      ),
      block: task.toEventBlock(
        state: timedOut
            ? BackgroundToolTaskStatus.timedOut
            : BackgroundToolTaskStatus.cancelled,
      ),
    );
  }

  /// The live task of one tool call, if any.
  ///
  /// A provider tool-call id is the identity the Client knows; the registry
  /// indexes its live tasks by it without a second index to keep in sync.
  BackgroundToolTask? taskForToolCall(String sessionId, String toolCallId) {
    for (final task in _tasks.values) {
      if (task.sessionId == sessionId && task.toolCallId == toolCallId) {
        return task;
      }
    }
    return null;
  }

  /// Asks one still-foreground call to move now (the tool-row button).
  ///
  /// Returns false for an unknown, terminal or already moved call: the request
  /// then changes nothing.
  bool requestMove(String sessionId, String toolCallId) {
    final task = taskForToolCall(sessionId, toolCallId);
    if (task == null || task.isMoved) return false;
    return task.requestMove();
  }

  /// Cancels exactly one call by its tool-call id (the tool-row x or the list
  /// Cancel).
  ///
  /// Returns false for an unknown or terminal call. It never stops the turn or
  /// a sibling task: only the matching task's own scope is cancelled. A wait
  /// restored after a restart has no live task, so its durable record is ended
  /// instead and the delivery owner writes its one entry.
  Future<bool> cancelToolCall(String sessionId, String toolCallId) async {
    final task = taskForToolCall(sessionId, toolCallId);
    if (task != null) {
      await cancel(task.taskId);
      return true;
    }
    final record = _repository.cancelWaitingTask(sessionId, toolCallId);
    if (record == null) return false;
    _delivery?.onTaskSettled(
      BackgroundToolTask.fromRecord(record),
      ToolExecutionResult.text(
        'The background task was cancelled before its outcome arrived.',
        isError: true,
      ),
      BackgroundToolTaskStatus.cancelled,
    );
    return true;
  }

  bool hasRunningTasksFor(String sessionId) =>
      _busySessions.hasTaskHold(sessionId);

  /// The task started waiting for the user: it stops holding the queue (an
  /// interactive card never blocks the next message) without being cancelled.
  /// The second entry still comes only from the call's real outcome.
  void markAwaitingUser(String taskId) {
    final task = _tasks[taskId];
    if (task == null || task.status.isTerminal) return;
    task.status = BackgroundToolTaskStatus.awaitingUser;
    _releaseHold(task);
    if (task.isMoved) {
      _repository.transition(
        taskId: taskId,
        to: BackgroundToolTaskStatus.awaitingUser,
      );
    }
  }

  /// The card of one tool call started waiting for the user.
  void markAwaitingUserForCall(String sessionId, String toolCallId) {
    final task = taskForToolCall(sessionId, toolCallId);
    if (task != null) markAwaitingUser(task.taskId);
  }

  /// Send now: releases every queue hold of one session without cancelling its
  /// tasks. They keep running and still deliver their second entry.
  void releaseQueueHoldForSession(String sessionId) {
    for (final task in _tasks.values.toList(growable: false)) {
      if (task.sessionId == sessionId) _releaseHold(task);
    }
  }

  void _releaseHold(BackgroundToolTask task) {
    if (!task.holdsQueue) return;
    task.holdsQueue = false;
    _busySessions.releaseTask(task.sessionId);
  }

  /// Runs one call and moves it when it is still running after [moveAfter].
  ///
  /// The call gets its own task scope from the start, so the execution backend
  /// registers its process cleanup there. A registration on the run scope
  /// cancels the task while it is still foreground and is released at the
  /// move: Stop then cancels the turn without touching the process. Returns
  /// the foreground result, or on a move the synthetic first entry and the
  /// live task, whose still-running future now belongs to this registry.
  Future<({ToolExecutionResult result, BackgroundToolTask? moved})> runOrMove({
    required String sessionId,
    required ToolCall toolCall,
    required RunCancellationScope runScope,
    BackgroundCallArguments? options,
    required Future<ToolExecutionResult> Function(
      RunCancellationScope taskScope,
      void Function(Map<String, dynamic> progress) onProgress,
    )
    run,
    required void Function(Map<String, dynamic> progress) onForegroundProgress,
  }) async {
    final effectiveOptions =
        options ?? BackgroundCallArguments(moveAfter: moveAfter);
    final task = register(
      sessionId: sessionId,
      toolCall: toolCall,
      runId: runScope.runId,
      generation: runScope.generation,
      workItemId: runScope.workItemId,
      // The hold rule belongs here: a call the model started in the
      // background never blocks the next message.
      startedInBackground: effectiveOptions.startsInBackground,
      notes: effectiveOptions.notes,
    );
    final runHandle = runScope.register(
      'background_task:${task.taskId}',
      () => task.cancellationScope.cancel(
        reason: runScope.reason ?? RunCancellationReason.userStop,
      ),
    );
    final toolFuture = run(task.cancellationScope, (progress) {
      task.lastProgress = progress;
      // After the move the call is no longer executing in this turn, so its
      // progress must never rewrite the turn's checkpoint. A late-starting
      // process still persists its fingerprint to the task record.
      if (task.isMoved) {
        _persistFingerprintIfMoved(task);
        return;
      }
      onForegroundProgress(progress);
    });

    final moveGate = Completer<void>();
    Timer? timer;
    final moveAfterForCall = effectiveOptions.hasExplicitMoveAfter
        ? effectiveOptions.moveAfter
        : moveAfter;
    // The deadline is the call's total budget. A timeout no longer than the
    // wait means the call simply ends in the foreground, so no move is armed.
    final timeout = effectiveOptions.timeout;
    if (timeout != null) {
      task.budget = timeout;
      // Recorded information for the Client and the durable row; the timer
      // itself is armed from the monotonic budget.
      task.deadlineAt = task.startedAt.add(timeout);
      task.activeTime.start();
      _armDeadline(task);
    }
    if (!effectiveOptions.startsInBackground &&
        (timeout == null || timeout > moveAfterForCall)) {
      timer = Timer(moveAfterForCall, () {
        if (!moveGate.isCompleted) moveGate.complete();
      });
    }
    try {
      if (effectiveOptions.startsInBackground) {
        // background: true starts at once; background_after_ms is ignored.
        if (!runScope.isPublicationOpen) {
          return (result: _withNotes(task, await toolFuture), moved: null);
        }
        try {
          move(task, future: toolFuture, deadlineAt: task.deadlineAt);
        } on SqliteException {
          Logger('ToolBackgroundRegistry').warning(
            'Could not persist background handoff; keeping the tool in the foreground.',
          );
          return (result: _withNotes(task, await toolFuture), moved: null);
        }
        return (
          result: ToolExecutionResult.text(task.firstEntryText()),
          moved: task,
        );
      }
      final winner = await Future.any<Object?>([
        toolFuture,
        moveGate.future.then((_) => const _MovedByRequest()),
        task.moveRequested.future.then((_) => const _MovedByRequest()),
      ]);
      if (winner is! _MovedByRequest) {
        return (
          result: _withNotes(task, winner as ToolExecutionResult),
          moved: null,
        );
      }
      if (!runScope.isPublicationOpen) {
        return (result: _withNotes(task, await toolFuture), moved: null);
      }
      try {
        move(task, future: toolFuture, deadlineAt: task.deadlineAt);
      } on SqliteException {
        Logger('ToolBackgroundRegistry').warning(
          'Could not persist background handoff; keeping the tool in the foreground.',
        );
        return (result: _withNotes(task, await toolFuture), moved: null);
      }
      return (
        result: ToolExecutionResult.text(task.firstEntryText()),
        moved: task,
      );
    } finally {
      timer?.cancel();
      runHandle.release();
      release(task);
    }
  }

  /// The foreground result with the notes prepended: the model hears about a
  /// clamped or unreadable reserved argument even when nothing moved. A moved
  /// call already carries them in its first entry.
  ToolExecutionResult _withNotes(
    BackgroundToolTask task,
    ToolExecutionResult result,
  ) {
    if (task.notes.isEmpty) return result;
    return ToolExecutionResult(
      blocks: [
        ToolTextBlock(text: task.notes.join(' ')),
        ...result.blocks,
      ],
      isError: result.isError,
      errorCode: result.errorCode,
    );
  }

  /// Keeps the latest progress (and so the fingerprint) of a running call.
  void recordProgress(String taskId, Map<String, dynamic> progress) {
    final task = _tasks[taskId];
    if (task == null) return;
    task.lastProgress = progress;
    _persistFingerprintIfMoved(task);
  }

  /// Writes a newly observed process fingerprint for a moved task so a restart
  /// can terminate a command that started after the move.
  void _persistFingerprintIfMoved(BackgroundToolTask task) {
    if (!task.isMoved || task.status.isTerminal) return;
    final fingerprint = task.processFingerprint;
    if (fingerprint == null) return;
    if (_sameFingerprint(_persistedFingerprints[task.taskId], fingerprint)) {
      return;
    }
    final failures = _fingerprintWriteFailures[task.taskId];
    if (failures != null &&
        _sameFingerprint(failures.fingerprint, fingerprint) &&
        failures.count >= _maxFingerprintWriteFailures) {
      return;
    }
    try {
      final updated = _repository.transition(
        taskId: task.taskId,
        to: task.status,
        processFingerprint: fingerprint,
      );
      if (updated != null) {
        _persistedFingerprints[task.taskId] = fingerprint;
        _fingerprintWriteFailures.remove(task.taskId);
        return;
      }
      _recordFingerprintWriteFailure(task.taskId, fingerprint, 'task not found');
    } catch (error) {
      _recordFingerprintWriteFailure(task.taskId, fingerprint, error);
    }
  }

  void _recordFingerprintWriteFailure(
    String taskId,
    Map<String, dynamic> fingerprint,
    Object error,
  ) {
    final prev = _fingerprintWriteFailures[taskId];
    final count =
        prev != null && _sameFingerprint(prev.fingerprint, fingerprint)
        ? prev.count + 1
        : 1;
    _fingerprintWriteFailures[taskId] = (
      fingerprint: fingerprint,
      count: count,
    );
    if (count >= _maxFingerprintWriteFailures) {
      Logger('ToolBackgroundRegistry').warning(
        'Could not persist process fingerprint for task $taskId after $count '
        'attempts ($error); pausing progress retries while keeping the live '
        'task active.',
      );
    } else {
      Logger('ToolBackgroundRegistry').warning(
        'Could not persist process fingerprint for task $taskId '
        '(attempt $count/$_maxFingerprintWriteFailures): $error',
      );
    }
  }

  static bool _sameFingerprint(
    Map<String, dynamic>? a,
    Map<String, dynamic>? b,
  ) {
    if (identical(a, b)) return true;
    if (a == null || b == null || a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  /// Writes the durable record and takes ownership of the running [future].
  ///
  /// From here the call's outcome belongs to the task: the registry records
  /// its terminal status and releases the session, and the turn that moved it
  /// never sees the real result.
  void move(
    BackgroundToolTask task, {
    required Future<ToolExecutionResult> future,
    DateTime? deadlineAt,
  }) {
    if (task.isMoved) return;
    final movedAt = _clock();
    final fingerprint = task.processFingerprint;
    _repository.insertTask(
      BackgroundToolTaskRecord(
        taskId: task.taskId,
        sessionId: task.sessionId,
        toolCallId: task.toolCallId,
        toolName: task.toolName,
        runId: task.runId,
        generation: task.generation,
        status: task.status,
        movedAt: movedAt,
        deadlineAt: deadlineAt,
        processFingerprint: fingerprint,
        createdAt: movedAt,
        updatedAt: movedAt,
      ),
    );
    if (fingerprint != null) {
      _persistedFingerprints[task.taskId] = fingerprint;
    }
    flushPendingTerminalWrites();
    task
      ..movedAt = movedAt
      ..deadlineAt = deadlineAt
      ..future = future;
    unawaited(
      future.then(
        (result) => _settle(task, result),
        onError: (Object error, StackTrace _) => _settle(
          task,
          ToolExecutionResult.text(
            'Error executing tool: $error',
            isError: true,
            errorCode: ToolResultErrorCode.executionFailed,
          ),
        ),
      ),
    );
  }

  /// The call finished in the foreground: nothing is durable, the scope is
  /// marked complete, and the session hold is released.
  void release(BackgroundToolTask task) {
    if (task.isMoved || !identical(_tasks[task.taskId], task)) return;
    _tasks.remove(task.taskId);
    _persistedFingerprints.remove(task.taskId);
    _fingerprintWriteFailures.remove(task.taskId);
    task.deadlineTimer?.cancel();
    task.deadlineTimer = null;
    task.activeTime.stop();
    _approvalPauses.remove(task.taskId);
    task.cancellationScope.markCompleted();
    _releaseHold(task);
    if (!task.settled.isCompleted) task.settled.complete();
  }

  /// Cancels exactly one task and waits for its process cleanup and terminal
  /// record. Idempotent: an unknown or already settled task is a no-op.
  Future<void> cancel(String taskId) async {
    final task = _tasks[taskId];
    if (task == null) return;
    await task.cancellationScope.cancel(reason: RunCancellationReason.userStop);
    if (!task.isMoved) {
      release(task);
      return;
    }
    // A cancelled call may end its future with an error (a cancelled card
    // throws); settling owns that outcome, so wait only for the terminal
    // record instead of rethrowing the tool's error here.
    await task.settled.future;
  }

  /// Stops every task of one session (session cleanup only; Stop never calls
  /// this).
  Future<void> cancelSession(String sessionId) async {
    final ids = _tasks.values
        .where((task) => task.sessionId == sessionId)
        .map((task) => task.taskId)
        .toList(growable: false);
    for (final taskId in ids) {
      await cancel(taskId);
    }
  }

  Future<void> _settle(
    BackgroundToolTask task,
    ToolExecutionResult result,
  ) async {
    flushPendingTerminalWrites();
    if (task.status.isTerminal) return;
    final status = _terminalStatus(task, result);
    task.status = status;
    task.deadlineTimer?.cancel();
    task.deadlineTimer = null;
    task.activeTime.stop();
    _approvalPauses.remove(task.taskId);
    final persisted = _persistTerminal(task, status);
    _tasks.remove(task.taskId);
    _persistedFingerprints.remove(task.taskId);
    _fingerprintWriteFailures.remove(task.taskId);
    _releaseHold(task);
    if (!task.settled.isCompleted) task.settled.complete();
    if (persisted) {
      _delivery?.onTaskSettled(task, result, status);
    } else {
      Logger('ToolBackgroundRegistry').warning(
        'Terminal record for task ${task.taskId} is pending; it is retried on '
        'the next registry write or settle and at shutdown, and startup '
        'reconciliation covers a daemon exit before that.',
      );
    }
  }

  /// Writes the terminal record with one retry and never throws, so a storage
  /// failure cannot escape the unawaited listener, skip the hold release or
  /// strand the task's waiter. A second failure keeps the original status
  /// pending instead of dropping it.
  bool _persistTerminal(
    BackgroundToolTask task,
    BackgroundToolTaskStatus status,
  ) {
    final write = _PendingTerminalWrite(
      status: status,
      processFingerprint: task.processFingerprint,
    );
    for (var attempt = 0; attempt < 2; attempt++) {
      if (_writeTerminal(task.taskId, write)) return true;
    }
    _pendingTerminalWrites[task.taskId] = write;
    return false;
  }

  /// Retries every pending terminal record once: on the next registry write or
  /// settle, and from the daemon shutdown hook.
  ///
  /// Never throws and never touches busy ownership: the hold was already
  /// released when the task settled, so a retry can never block the queue
  /// again. An entry still pending when the daemon exits is left to startup
  /// reconciliation (252f).
  void flushPendingTerminalWrites() {
    for (final taskId in _pendingTerminalWrites.keys.toList(growable: false)) {
      if (_writeTerminal(taskId, _pendingTerminalWrites[taskId]!)) {
        _pendingTerminalWrites.remove(taskId);
      }
    }
  }

  bool _writeTerminal(String taskId, _PendingTerminalWrite write) {
    try {
      _repository.transition(
        taskId: taskId,
        to: write.status,
        processFingerprint: write.processFingerprint,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  static BackgroundToolTaskStatus _terminalStatus(
    BackgroundToolTask task,
    ToolExecutionResult result,
  ) {
    if (result.errorCode == ToolResultErrorCode.timedOut ||
        task.cancellationScope.reason == RunCancellationReason.timeout) {
      return BackgroundToolTaskStatus.timedOut;
    }
    if (task.cancellationScope.reason != null) {
      return BackgroundToolTaskStatus.cancelled;
    }
    return result.isError
        ? BackgroundToolTaskStatus.error
        : BackgroundToolTaskStatus.done;
  }
}

/// The second-entry owner.
///
/// The registry settles a moved task and tells this port; it never writes the
/// machine entry itself, so delivery stays one implementation in the runtime
/// layer where the per-session decision chain lives.
abstract interface class BackgroundEntryDelivery {
  void onTaskSettled(
    BackgroundToolTask task,
    ToolExecutionResult result,
    BackgroundToolTaskStatus status,
  );
}

/// One terminal record still owed to storage after both write attempts failed.
///
/// It keeps the original status and fingerprint independently of the live task
/// and of busy ownership, so the next registry write, settle or shutdown can
/// persist it; at most one entry exists per task id.
class _PendingTerminalWrite {
  const _PendingTerminalWrite({
    required this.status,
    required this.processFingerprint,
  });

  final BackgroundToolTaskStatus status;
  final Map<String, dynamic>? processFingerprint;
}

/// Marker that a move request (the timer or the Client) won the race.
class _MovedByRequest {
  const _MovedByRequest();
}

/// Runs one call, moving it to the background when [registry] and [runScope]
/// allow it and running it plainly otherwise.
///
/// This is the dispatch seam for callers that do not own the task lifecycle:
/// the registry decides whether the call moves, and the caller supplies only
/// the tool invocation and the foreground progress write.
Future<({ToolExecutionResult result, BackgroundToolTask? moved})>
runOrMoveWhenPossible({
  required ToolBackgroundRegistry? registry,
  required String sessionId,
  required ToolCall toolCall,
  required RunCancellationScope? runScope,
  BackgroundCallArguments? options,
  bool adoptClaimedTask = false,
  required Future<ToolExecutionResult> Function(
    RunCancellationScope? scope,
    void Function(Map<String, dynamic> progress) onProgress,
  )
  run,
  required void Function(Map<String, dynamic> progress) onForegroundProgress,
}) async {
  if (adoptClaimedTask && registry != null) {
    final claimed = registry.taskForToolCall(sessionId, toolCall.id);
    if (claimed != null && claimed.isMoved) {
      // The timeout reserved by the original call is restored with the
      // approval: the adopted call runs under the same budget as a live one.
      registry.armClaimedDeadline(claimed, options?.timeout);
      return (
        result: await run(
          claimed.cancellationScope,
          (progress) => registry.recordProgress(claimed.taskId, progress),
        ),
        moved: null,
      );
    }
  }
  if (registry == null || runScope == null) {
    return (result: await run(runScope, onForegroundProgress), moved: null);
  }
  return registry.runOrMove(
    sessionId: sessionId,
    toolCall: toolCall,
    runScope: runScope,
    options: options,
    run: run,
    onForegroundProgress: onForegroundProgress,
  );
}
