import 'dart:async';

import '../../core/models/tool_execution_result.dart';
import '../../evolution/db/runtime/background_tool_task_repository.dart';
import 'run_cancellation_scope.dart';
import 'work_notification_attribution.dart';

/// Where a live call stands in an interactive wait.
///
/// A live call's wait is answered or ended through one durable checkpoint row:
/// Cancel only ends a [waiting] call, a claimed answer stays [settling] until
/// its result commits, and only a started command is [running] and stops
/// through its ordinary cancellation scope.
enum BackgroundToolWaitPhase { running, waiting, settling }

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

  /// Who started the work that created this task and whether it may notify.
  final WorkNotificationAttribution attribution;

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

  /// Whether this call is running, waiting for the user, or committing a
  /// claimed answer. Only [BackgroundToolWaitPhase.waiting] may lose its wait
  /// to Cancel; a claimed answer that runs a tool becomes
  /// [BackgroundToolWaitPhase.running] once the tool starts.
  BackgroundToolWaitPhase waitPhase = BackgroundToolWaitPhase.running;

  /// Whether this task currently holds its session's queue.
  ///
  /// A task started by the model with `background: true` never holds it (a
  /// server or watcher does not block the next message), a moved task releases
  /// it on the move, and an interactive task releases it as soon as it waits
  /// for the user. Send now releases it without cancelling the task.
  bool holdsQueue;

  /// Whether the model started this call directly in the background.
  final bool startedInBackground;

  /// Whether this call may move to the background (false in delegated turns).
  final bool allowMove;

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
    WorkNotificationAttribution? attribution,
    required this.startedAt,
    this.arguments = const {},
    this.startedInBackground = false,
    this.allowMove = true,
    this.notes = const [],
  }) : attribution = attribution ?? cancellationScope.attribution,
       holdsQueue = !startedInBackground;

  /// The record-only carrier the delivery owner reads for a task that is
  /// already dead: identity and nothing that owns a process or a cancellation.
  factory BackgroundToolTask.fromRecord(
    BackgroundToolTaskRecord record, {
    bool replay = false,
  }) {
    // A restored record without attribution is silent; the stored record is
    // the only origin a carrier may claim.
    final attribution =
        record.attribution ?? WorkNotificationAttribution.user.silenced();
    return BackgroundToolTask(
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
          attribution: attribution,
          restoredReason: RunCancellationReason.values
              .where((reason) => reason.name == record.cancelReason)
              .firstOrNull,
        ),
      attribution: replay ? attribution.silenced() : attribution,
      startedAt: record.createdAt,
    );
  }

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
