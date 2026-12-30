/// Decides the six Agent notification kinds at one end-of-work owner.
///
/// Asks are raised by [PermissionNotificationBridge]. Every finished-work
/// notification — completed, failed, scheduled result, and background task
/// done — is decided here from an explicit outcome, so the rules that suppress
/// noise (CLI runs, scheduled runs, muted conversations, pending work, and
/// stopped turns) live in one place instead of in each producer.
library;

import '../../engine/runtime/work_notification_attribution.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/background_tool_task_repository.dart';
import '../../evolution/scheduling/schedule_run_recorder.dart';
import '../models/delivery/models.dart';
import 'notification_ask.dart';
import 'notification_dispatcher.dart';
import 'notification_kind.dart';

/// How one normal turn ended.
enum WorkNotificationOutcome {
  /// The turn committed its final reply.
  completed,

  /// The turn stopped on a terminal error or exhausted provider limit.
  failed,
}

/// The recorded state of one scheduled run's background tasks, read from
/// their durable records by exact schedule run id.
enum ScheduledRunTaskState {
  /// The run moved no background task.
  none,

  /// A task of this run is still unfinished: the run has not ended yet.
  active,

  /// Every task of this run settled without an error.
  completed,

  /// A task of this run settled by an error, timeout, or interruption.
  failed,

  /// The user stopped this run's task(s): the run decides nothing.
  stopped,
}

/// Terminalizes one scheduled run row and reports whether that call was the
/// one that moved it. A `false` means the run was already terminal, so no
/// notification may follow.
typedef ScheduledRunTerminalSink =
    bool Function({
      required String sessionId,
      required String scheduleId,
      required String runId,
      required bool succeeded,
    });

/// The recorded state of one scheduled run's background tasks, read from
/// their durable records by exact schedule run id.
ScheduledRunTaskState scheduledRunTaskStateFor(
  BackgroundToolTaskRepository tasks,
  String sessionId,
  String runId,
) {
  var state = ScheduledRunTaskState.none;
  for (final task in tasks.findTasksForSession(sessionId)) {
    if (task.attribution?.scheduleRunId != runId) continue;
    if (!task.status.isTerminal) return ScheduledRunTaskState.active;
    if (task.status == BackgroundToolTaskStatus.error ||
        task.status == BackgroundToolTaskStatus.timedOut ||
        task.status == BackgroundToolTaskStatus.interrupted) {
      return ScheduledRunTaskState.failed;
    }
    if (task.status == BackgroundToolTaskStatus.done ||
        task.status == BackgroundToolTaskStatus.delivered) {
      state = ScheduledRunTaskState.completed;
    } else if (task.status == BackgroundToolTaskStatus.cancelled &&
        task.stoppedByUser &&
        state == ScheduledRunTaskState.none) {
      state = ScheduledRunTaskState.stopped;
    }
  }
  return state;
}

/// Terminalizes one decided scheduled run row (with its failure notice when
/// it failed). Shared by the producer's decision callback and by the
/// turn-end fallback for runtimes without a registered producer: the run
/// row is the scheduler's bookkeeping and must not depend on notification
/// registration. Returns whether this call moved the row.
bool terminalizeScheduledRunRow({
  required PersistedRuntimeStateRepository persisted,
  required ScheduleRunRecorder recorder,
  required String sessionId,
  required String scheduleId,
  required String runId,
  required bool succeeded,
  ScheduleRunFailureSink? onRunFailed,
}) {
  // Anchor the run on its committed root message before it terminalizes,
  // so the row keeps the conversation position it was dispatched into.
  final messageId = recorder.resolveUserMessageId(sessionId, runId);
  if (messageId != null) {
    recorder.attachUserMessage(
      runId,
      sessionId: sessionId,
      messageId: messageId,
    );
  }
  String? error;
  if (!succeeded) {
    final notice = persisted.notices.findNotice(sessionId);
    if (notice != null &&
        (notice.requestId == runId || notice.runId == runId)) {
      error = notice.message;
    }
  }
  return terminalizeScheduledRun(
    recorder,
    scheduleId: scheduleId,
    runId: runId,
    sessionId: sessionId,
    succeeded: succeeded,
    error: error,
    onRunFailed: onRunFailed,
  );
}

/// Records finished work on the shared notification dispatcher.
class WorkNotificationProducer {
  WorkNotificationProducer({
    required NotificationDispatcher dispatcher,
    required bool Function(String sessionId) hasQueuedEvents,
    required bool Function(String sessionId) isSessionBusy,
    required bool Function(String sessionId) hasRunningBackgroundTasks,
    required bool Function(String sessionId) hasPendingBackgroundDelivery,
    OriginContext? Function(String sessionId)? sessionOrigin,
    ScheduledRunTaskState Function(String sessionId, String runId)?
    scheduledRunTaskState,
    ScheduledRunTerminalSink? onScheduledRunTerminal,
  }) : _dispatcher = dispatcher,
       _hasQueuedEvents = hasQueuedEvents,
       _isSessionBusy = isSessionBusy,
       _hasRunningBackgroundTasks = hasRunningBackgroundTasks,
       _hasPendingBackgroundDelivery = hasPendingBackgroundDelivery,
       _sessionOrigin = sessionOrigin ?? _noOrigin,
       _scheduledRunTaskState = scheduledRunTaskState ?? _noRunTasks,
       _onScheduledRunTerminal = onScheduledRunTerminal;

  final NotificationDispatcher _dispatcher;
  final bool Function(String sessionId) _hasQueuedEvents;
  final bool Function(String sessionId) _isSessionBusy;
  final bool Function(String sessionId) _hasRunningBackgroundTasks;
  final bool Function(String sessionId) _hasPendingBackgroundDelivery;
  final OriginContext? Function(String sessionId) _sessionOrigin;
  final ScheduledRunTaskState Function(String sessionId, String runId)
  _scheduledRunTaskState;
  final ScheduledRunTerminalSink? _onScheduledRunTerminal;

  /// Runs whose end has been decided in this process: exactly one decision
  /// per run, whatever turns come afterwards.
  final Set<String> _decidedScheduleRuns = {};

  static ScheduledRunTaskState _noRunTasks(String sessionId, String runId) =>
      ScheduledRunTaskState.none;

  static OriginContext? _noOrigin(String sessionId) => null;

  /// Decides the one notification for a finished turn.
  ///
  /// [attribution] carries the work's origin. A scheduled turn carrying its
  /// exact run id is decided here, at turn end: while a task of the same run
  /// is still active nothing is decided yet, and the wake turn that follows
  /// the task decides from its recorded cause. A CLI turn never notifies. A
  /// muted conversation is filtered by the dispatcher; a stopped turn never
  /// reaches this method.
  void onTurnEnded({
    required String sessionId,
    required String requestId,
    required WorkNotificationOutcome outcome,
    WorkNotificationAttribution attribution = WorkNotificationAttribution.user,
    OriginContext? origin,
  }) {
    if (attribution.isScheduled) {
      _decideScheduledRun(
        sessionId: sessionId,
        attribution: attribution,
        outcome: outcome,
      );
      return;
    }
    if (attribution.suppressesNotifications) return;
    if (outcome == WorkNotificationOutcome.completed &&
        _workContinues(sessionId)) {
      return;
    }
    final kind = outcome == WorkNotificationOutcome.completed
        ? NotificationKind.completed
        : NotificationKind.failed;
    _emit(
      sessionId: sessionId,
      requestId: requestId,
      kind: kind,
      origin: origin ?? _sessionOrigin(sessionId),
    );
  }

  /// Decides the one notification for a background task that just settled.
  ///
  /// It is raised only while the work continues; when the task was the last
  /// unit of work, the turn/wake that finishes the conversation owns the
  /// `completed` notification instead. [attribution] is the origin of the
  /// work that started the task, so a delegated or scheduled task never
  /// announces as an ordinary background task.
  void onBackgroundTaskSettled({
    required String sessionId,
    required String taskId,
    WorkNotificationAttribution attribution = WorkNotificationAttribution.user,
  }) {
    if (attribution.suppressesNotifications) return;
    final continues =
        _isSessionBusy(sessionId) ||
        _hasQueuedEvents(sessionId) ||
        _hasRunningBackgroundTasks(sessionId);
    if (!continues) return;
    _emit(
      sessionId: sessionId,
      requestId: 'background:$taskId',
      kind: NotificationKind.backgroundTaskDone,
      origin: _sessionOrigin(sessionId),
    );
  }

  /// The one scheduled-run decision, taken at the end of any turn carrying
  /// the run id. Tasks are scoped by that exact id, so another run's still-
  /// running task in the same conversation never defers or decides this one.
  void _decideScheduledRun({
    required String sessionId,
    required WorkNotificationAttribution attribution,
    required WorkNotificationOutcome outcome,
  }) {
    final runId = attribution.scheduleRunId;
    if (runId == null || runId.isEmpty) return;
    if (_decidedScheduleRuns.contains(runId)) return;
    final taskState = _scheduledRunTaskState(sessionId, runId);
    if (taskState == ScheduledRunTaskState.active) return;
    _decidedScheduleRuns.add(runId);
    if (taskState == ScheduledRunTaskState.stopped) return;
    final succeeded =
        outcome != WorkNotificationOutcome.failed &&
        taskState != ScheduledRunTaskState.failed;
    final applied =
        _onScheduledRunTerminal?.call(
          sessionId: sessionId,
          scheduleId: attribution.scheduleId ?? '',
          runId: runId,
          succeeded: succeeded,
        ) ??
        true;
    if (!applied) return;
    _emit(
      sessionId: sessionId,
      requestId: runId,
      kind: succeeded
          ? NotificationKind.scheduledResult
          : NotificationKind.failed,
      origin: null,
    );
  }

  /// Decides the scheduled-result notification for a run whose work never
  /// started a turn (dispatch failed before any turn existed).
  void onScheduledRunEnded({
    required String sessionId,
    required String runId,
    required bool succeeded,
  }) {
    if (!_decidedScheduleRuns.add(runId)) return;
    _emit(
      sessionId: sessionId,
      requestId: runId,
      kind: succeeded
          ? NotificationKind.scheduledResult
          : NotificationKind.failed,
      origin: null,
    );
  }

  bool _workContinues(String sessionId) =>
      _isSessionBusy(sessionId) ||
      _hasQueuedEvents(sessionId) ||
      _hasRunningBackgroundTasks(sessionId) ||
      _hasPendingBackgroundDelivery(sessionId);

  void _emit({
    required String sessionId,
    required String requestId,
    required NotificationKind kind,
    required OriginContext? origin,
  }) {
    _dispatcher.onResultCreated(
      result: NotificationAsk(
        sessionId: sessionId,
        requestId: requestId,
        eventId: NotificationAsk.eventIdFor(sessionId, requestId),
        kind: kind,
        excerpt: '',
      ),
      origin: origin,
    );
  }
}
