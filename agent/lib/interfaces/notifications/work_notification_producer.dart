/// Decides the six Agent notification kinds at one end-of-work owner.
///
/// Asks are raised by [PermissionNotificationBridge]. Every finished-work
/// notification — completed, failed, scheduled result, and background task
/// done — is decided here from an explicit outcome, so the rules that suppress
/// noise (CLI runs, scheduled runs, muted conversations, pending work, and
/// stopped turns) live in one place instead of in each producer.
library;

import '../models/delivery/models.dart';
import 'notification_ask.dart';
import 'notification_dispatcher.dart';
import 'notification_kind.dart';
import 'session_notification_switch.dart';

/// How one normal turn ended.
enum WorkNotificationOutcome {
  /// The turn committed its final reply.
  completed,

  /// The turn stopped on a terminal error or exhausted provider limit.
  failed,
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
  }) : _dispatcher = dispatcher,
       _hasQueuedEvents = hasQueuedEvents,
       _isSessionBusy = isSessionBusy,
       _hasRunningBackgroundTasks = hasRunningBackgroundTasks,
       _hasPendingBackgroundDelivery = hasPendingBackgroundDelivery,
       _sessionOrigin = sessionOrigin ?? _noOrigin;

  final NotificationDispatcher _dispatcher;
  final bool Function(String sessionId) _hasQueuedEvents;
  final bool Function(String sessionId) _isSessionBusy;
  final bool Function(String sessionId) _hasRunningBackgroundTasks;
  final bool Function(String sessionId) _hasPendingBackgroundDelivery;
  final OriginContext? Function(String sessionId) _sessionOrigin;

  static OriginContext? _noOrigin(String sessionId) => null;

  /// Decides the one notification for a finished turn.
  ///
  /// [isScheduled] is true for a cron turn, whose dedicated observer decides
  /// `scheduled_result` or `failed` instead. [runCommand] is true when the turn
  /// came from `sanad run`, which never notifies. A muted conversation is
  /// filtered by the dispatcher; a stopped turn never reaches this method.
  void onTurnEnded({
    required String sessionId,
    required String requestId,
    required WorkNotificationOutcome outcome,
    bool isScheduled = false,
    bool runCommand = false,
    OriginContext? origin,
  }) {
    if (isScheduled || runCommand) return;
    if (outcome == WorkNotificationOutcome.completed && _workContinues(sessionId)) {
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
  /// `completed` notification instead.
  void onBackgroundTaskSettled({
    required String sessionId,
    required String taskId,
  }) {
    final continues = _isSessionBusy(sessionId) ||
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

  /// Decides the scheduled-result notification from the schedule observer.
  void onScheduledRunEnded({
    required String sessionId,
    required String runId,
    required bool succeeded,
  }) {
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

/// Whether turn metadata marks a delegated `sanad run` turn.
bool isRunCommandTurnMetadata(Map<String, dynamic>? metadata) =>
    metadata?[runCommandTurnMetadataKey] == true;
