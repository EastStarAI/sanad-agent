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

  /// The user stopped this turn.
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

/// Whether work of one scheduled run may still be open: a stored task of
/// the exact run that has not been delivered yet (still running, awaiting
/// its wake, or awaiting delivery into a turn). A task's status never
/// decides the notification kind — only this openness defers the decision
/// to the next turn carrying the run id.
bool hasOpenRunWorkFor(
  BackgroundToolTaskRepository tasks,
  String sessionId,
  String runId,
) => tasks.findTasksForSession(sessionId).any(
  (task) =>
      task.attribution?.scheduleRunId == runId &&
      task.status != BackgroundToolTaskStatus.delivered,
);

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
    // A turn that could not start (e.g. its workspace is gone) may leave no
    // notice; the row still records why it failed, not an interruption.
    error ??= 'The scheduled run failed before it could finish.';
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

/// What one [decideScheduledRunClose] call did.
enum ScheduledRunCloseOutcome { ignored, silent, succeeded, failed }

/// The one scheduled-run close table; every closer (turn end, delivery,
/// restart reconciler) funnels here with its reason and no conditions of
/// its own:
///
/// 1. Work of the run still open (an undelivered task of this run) ->
///    ignored; the next carrying turn decides.
/// 2. `covered` while the active turn carries the same run id -> ignored;
///    that turn's end decides.
/// 3. Answered -> close succeeded + `scheduled_result`; failed -> close
///    failed + `failed`; stopped or covered -> close silently.
/// 4. Already closed (decided set, or the row terminalize refusing) ->
///    ignored.
ScheduledRunCloseOutcome decideScheduledRunClose({
  required String sessionId,
  required String scheduleId,
  required String runId,
  required ScheduledRunCloseReason reason,
  String? activeTurnRunId,
  required bool Function(String sessionId, String runId) hasOpenRunWork,
  required ScheduledRunTerminalSink terminalize,
  Set<String>? decidedRuns,
}) {
  if (runId.isEmpty) return ScheduledRunCloseOutcome.ignored;
  if (reason == ScheduledRunCloseReason.covered &&
      activeTurnRunId == runId) {
    return ScheduledRunCloseOutcome.ignored;
  }
  if (decidedRuns?.contains(runId) ?? false) {
    return ScheduledRunCloseOutcome.ignored;
  }
  if (hasOpenRunWork(sessionId, runId)) {
    return ScheduledRunCloseOutcome.ignored;
  }
  decidedRuns?.add(runId);
  final succeeded = reason != ScheduledRunCloseReason.turnFailed;
  if (!terminalize(
    sessionId: sessionId,
    scheduleId: scheduleId,
    runId: runId,
    succeeded: succeeded,
  )) {
    return ScheduledRunCloseOutcome.ignored;
  }
  return switch (reason) {
    ScheduledRunCloseReason.turnAnswered =>
      ScheduledRunCloseOutcome.succeeded,
    ScheduledRunCloseReason.turnFailed => ScheduledRunCloseOutcome.failed,
    ScheduledRunCloseReason.turnStopped ||
    ScheduledRunCloseReason.covered => ScheduledRunCloseOutcome.silent,
  };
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
    bool Function(String sessionId, String runId)? hasOpenRunWork,
    ScheduledRunTerminalSink? onScheduledRunTerminal,
  }) : _dispatcher = dispatcher,
       _hasQueuedEvents = hasQueuedEvents,
       _isSessionBusy = isSessionBusy,
       _hasRunningBackgroundTasks = hasRunningBackgroundTasks,
       _hasPendingBackgroundDelivery = hasPendingBackgroundDelivery,
       _sessionOrigin = sessionOrigin ?? _noOrigin,
       _hasOpenRunWork = hasOpenRunWork ?? _noOpenRunWork,
       _onScheduledRunTerminal = onScheduledRunTerminal;

  final NotificationDispatcher _dispatcher;
  final bool Function(String sessionId) _hasQueuedEvents;
  final bool Function(String sessionId) _isSessionBusy;
  final bool Function(String sessionId) _hasRunningBackgroundTasks;
  final bool Function(String sessionId) _hasPendingBackgroundDelivery;
  final OriginContext? Function(String sessionId) _sessionOrigin;
  final bool Function(String sessionId, String runId) _hasOpenRunWork;
  final ScheduledRunTerminalSink? _onScheduledRunTerminal;

  /// Runs whose end has been decided in this process: exactly one decision
  /// per run, whatever turns come afterwards.
  final Set<String> _decidedScheduleRuns = {};

  /// The scheduled run id the session's active turn carries, if any, so a
  /// `covered` close can tell whether that turn's end will decide instead.
  final Map<String, String?> _activeTurnRunBySession = {};

  static bool _noOpenRunWork(String sessionId, String runId) => false;

  static OriginContext? _noOrigin(String sessionId) => null;

  /// Records the run id the session's new turn carries (null for an
  /// ordinary turn), so a later `covered` close can defer to this turn's
  /// end. Called once at every turn start.
  void onTurnStarted({
    required String sessionId,
    required WorkNotificationAttribution attribution,
  }) {
    _activeTurnRunBySession[sessionId] = attribution.scheduleRunId;
  }

  /// Decides the one notification for a finished turn.
  ///
  /// [attribution] carries the work's origin. A scheduled turn carrying its
  /// exact run id closes its run here through the one close table; a user
  /// Stop of such a turn closes it silently. A CLI turn never notifies. A
  /// muted conversation is filtered by the dispatcher.
  void onTurnEnded({
    required String sessionId,
    required String requestId,
    required WorkNotificationOutcome outcome,
    WorkNotificationAttribution attribution = WorkNotificationAttribution.user,
    OriginContext? origin,
  }) {
    _activeTurnRunBySession.remove(sessionId);
    if (attribution.isScheduled) {
      closeScheduledRun(
        sessionId: sessionId,
        scheduleId: attribution.scheduleId ?? '',
        runId: attribution.scheduleRunId ?? '',
        reason: switch (outcome) {
          WorkNotificationOutcome.completed =>
            ScheduledRunCloseReason.turnAnswered,
          WorkNotificationOutcome.failed =>
            ScheduledRunCloseReason.turnFailed,
          WorkNotificationOutcome.stopped =>
            ScheduledRunCloseReason.turnStopped,
        },
        activeTurnRunId: attribution.scheduleRunId,
      );
      return;
    }
    if (attribution.suppressesNotifications) return;
    if (outcome == WorkNotificationOutcome.stopped) return;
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

  /// Closes one scheduled run through [decideScheduledRunClose] and emits
  /// the notification the table prescribes. [activeTurnRunId] defaults to
  /// the run the session's active turn carries.
  void closeScheduledRun({
    required String sessionId,
    required String scheduleId,
    required String runId,
    required ScheduledRunCloseReason reason,
    String? activeTurnRunId,
  }) {
    final outcome = decideScheduledRunClose(
      sessionId: sessionId,
      scheduleId: scheduleId,
      runId: runId,
      reason: reason,
      activeTurnRunId:
          activeTurnRunId ?? _activeTurnRunBySession[sessionId],
      hasOpenRunWork: _hasOpenRunWork,
      terminalize:
          _onScheduledRunTerminal ??
          ({
            required String sessionId,
            required String scheduleId,
            required String runId,
            required bool succeeded,
          }) => true,
      decidedRuns: _decidedScheduleRuns,
    );
    final kind = switch (outcome) {
      ScheduledRunCloseOutcome.succeeded => NotificationKind.scheduledResult,
      ScheduledRunCloseOutcome.failed => NotificationKind.failed,
      ScheduledRunCloseOutcome.ignored ||
      ScheduledRunCloseOutcome.silent => null,
    };
    if (kind == null) return;
    _emit(
      sessionId: sessionId,
      requestId: runId,
      kind: kind,
      origin: null,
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
