/// Decides the six Agent notification kinds at one end-of-work owner.
///
/// Asks are raised by [PermissionNotificationBridge]. Every finished-work
/// notification — completed, failed, scheduled result, and background task
/// done — is decided here from an explicit outcome, so the rules that suppress
/// noise (CLI runs, scheduled runs, muted conversations, pending work, an
/// open user request, and stopped turns) live in one place instead of in each
/// producer.
library;

import '../../engine/runtime/work_notification_attribution.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/background_tool_task_repository.dart';
import '../../evolution/scheduling/schedule_run_recorder.dart';
import '../models/delivery/models.dart';
import 'notification_ask.dart';
import 'notification_dispatcher.dart';
import 'notification_kind.dart';
import 'notification_reply_excerpt.dart';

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

/// The one scheduled-run close table; every closer (turn end, delivery,
/// restart reconciler) funnels here with its reason and no conditions of
/// its own. Open work of the run, a `covered` close while the active turn
/// carries this run, and an already-closed run are ignored; answered
/// closes succeeded, failed closes failed, stopped/covered close
/// silently. Returns the notification kind to emit, or null.
NotificationKind? decideScheduledRunClose({
  required String sessionId,
  required String scheduleId,
  required String runId,
  required ScheduledRunCloseReason reason,
  String? activeTurnRunId,
  required bool Function(String sessionId, String runId) hasOpenRunWork,
  required ScheduledRunTerminalSink terminalize,
  Set<String>? decidedRuns,
}) {
  if (runId.isEmpty) return null;
  if (reason == ScheduledRunCloseReason.covered &&
      activeTurnRunId == runId) {
    return null;
  }
  if (decidedRuns?.contains(runId) ?? false) return null;
  if (hasOpenRunWork(sessionId, runId)) return null;
  decidedRuns?.add(runId);
  if (!terminalize(
    sessionId: sessionId,
    scheduleId: scheduleId,
    runId: runId,
    succeeded: reason != ScheduledRunCloseReason.turnFailed,
  )) {
    return null;
  }
  return switch (reason) {
    ScheduledRunCloseReason.turnAnswered => NotificationKind.scheduledResult,
    ScheduledRunCloseReason.turnFailed => NotificationKind.failed,
    ScheduledRunCloseReason.turnStopped ||
    ScheduledRunCloseReason.covered => null,
  };
}

/// The close reason a finished turn's outcome maps to.
extension WorkNotificationOutcomeClose on WorkNotificationOutcome {
  ScheduledRunCloseReason get closeReason => switch (this) {
    WorkNotificationOutcome.completed =>
      ScheduledRunCloseReason.turnAnswered,
    WorkNotificationOutcome.failed => ScheduledRunCloseReason.turnFailed,
    WorkNotificationOutcome.stopped => ScheduledRunCloseReason.turnStopped,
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
    bool Function(String sessionId)? hasOpenUserRequest,
    OriginContext? Function(String sessionId)? sessionOrigin,
    bool Function(String sessionId, String runId)? hasOpenRunWork,
    ScheduledRunTerminalSink? onScheduledRunTerminal,
  }) : _dispatcher = dispatcher,
       _hasQueuedEvents = hasQueuedEvents,
       _isSessionBusy = isSessionBusy,
       _hasRunningBackgroundTasks = hasRunningBackgroundTasks,
       _hasPendingBackgroundDelivery = hasPendingBackgroundDelivery,
       _hasOpenUserRequest = hasOpenUserRequest ?? _noOpenUserRequest,
       _sessionOrigin = sessionOrigin ?? _noOrigin,
       _hasOpenRunWork = hasOpenRunWork ?? _noOpenRunWork,
       _onScheduledRunTerminal = onScheduledRunTerminal;

  final NotificationDispatcher _dispatcher;
  final bool Function(String sessionId) _hasQueuedEvents;
  final bool Function(String sessionId) _isSessionBusy;
  final bool Function(String sessionId) _hasRunningBackgroundTasks;
  final bool Function(String sessionId) _hasPendingBackgroundDelivery;

  /// Whether a question, permission, or secret request of the conversation is
  /// still open (including one moved to the background and waiting for the
  /// user). Its own ask notification is the only alert until it is answered.
  final bool Function(String sessionId) _hasOpenUserRequest;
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

  static bool _noOpenUserRequest(String sessionId) => false;

  static OriginContext? _noOrigin(String sessionId) => null;

  /// Records the run id the session's new turn carries (null for an
  /// ordinary turn), so a later `covered` close can defer to this turn's
  /// end. Called once at every turn start.
  void onTurnStarted({
    required String sessionId,
    required WorkNotificationAttribution attribution,
  }) {
    final runId = attribution.scheduleRunId;
    if (runId == null) {
      // An ordinary turn carries no run: store nothing for it.
      _activeTurnRunBySession.remove(sessionId);
    } else {
      _activeTurnRunBySession[sessionId] = runId;
    }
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
    String? replyText,
  }) {
    // Run-scoped clear: a newer turn that already started in this session
    // keeps its tracked run when this turn's end lands late.
    if (_activeTurnRunBySession[sessionId] == attribution.scheduleRunId) {
      _activeTurnRunBySession.remove(sessionId);
    }
    if (attribution.isScheduled) {
      closeScheduledRun(
        sessionId: sessionId,
        scheduleId: attribution.scheduleId ?? '',
        runId: attribution.scheduleRunId ?? '',
        reason: outcome.closeReason,
        replyText: outcome == WorkNotificationOutcome.completed
            ? replyText
            : null,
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
      replyText: outcome == WorkNotificationOutcome.completed
          ? replyText
          : null,
    );
  }

  /// Closes one scheduled run through [decideScheduledRunClose] and emits
  /// what it returns. [activeTurnRunId] defaults to the active turn's run.
  void closeScheduledRun({
    required String sessionId,
    required String scheduleId,
    required String runId,
    required ScheduledRunCloseReason reason,
    String? activeTurnRunId,
    String? replyText,
  }) {
    final kind = decideScheduledRunClose(
      sessionId: sessionId,
      scheduleId: scheduleId,
      runId: runId,
      reason: reason,
      activeTurnRunId: activeTurnRunId ?? _activeTurnRunBySession[sessionId],
      hasOpenRunWork: _hasOpenRunWork,
      terminalize: _onScheduledRunTerminal ?? _alwaysApply,
      decidedRuns: _decidedScheduleRuns,
    );
    if (kind != null) {
      _emit(
        sessionId: sessionId,
        requestId: runId,
        kind: kind,
        origin: null,
        replyText: replyText,
      );
    }
  }

  static bool _alwaysApply({
    required String sessionId,
    required String scheduleId,
    required String runId,
    required bool succeeded,
  }) => true;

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
      _hasPendingBackgroundDelivery(sessionId) ||
      _hasOpenUserRequest(sessionId);

  void _emit({
    required String sessionId,
    required String requestId,
    required NotificationKind kind,
    required OriginContext? origin,
    String? replyText,
  }) {
    _dispatcher.onResultCreated(
      result: NotificationAsk(
        sessionId: sessionId,
        requestId: requestId,
        eventId: NotificationAsk.eventIdFor(sessionId, requestId),
        kind: kind,
        excerpt: NotificationReplyExcerpt.firstSentence(replyText),
      ),
      origin: origin,
    );
  }
}
