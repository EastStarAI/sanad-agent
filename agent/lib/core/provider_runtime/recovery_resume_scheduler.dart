import 'dart:async';
import 'dart:math';

import 'runtime_notice.dart';

/// Owns when a waiting turn may be woken: the cancelable retry wait and the
/// restored auto-resume timers.
///
/// One owner for every claim decision: a validated provider reset is waited for
/// at its exact UTC instant, the wake rechecks the instant and any later hold
/// extension, and a restored callback is bound to the run, work request and
/// deadline it was scheduled for rather than the session's current notice.
class RecoveryResumeScheduler {
  RecoveryResumeScheduler({
    required DateTime Function() now,
    required Timer Function(Duration, void Function()) scheduleTimer,
    required DateTime? Function(String providerInstanceId) usageHoldUntil,
    required RuntimeNotice? Function(String sessionId) activeNotice,
    required bool Function(RuntimeNotice notice) ownsWait,
    required RuntimeNotice? Function(RuntimeNotice notice, DateTime deadline)
    publishDeadline,
    Random? random,
  }) : _now = now,
       _scheduleTimer = scheduleTimer,
       _usageHoldUntil = usageHoldUntil,
       _activeNotice = activeNotice,
       _ownsWait = ownsWait,
       _publishDeadline = publishDeadline,
       _random = random ?? Random();

  final DateTime Function() _now;
  final Timer Function(Duration, void Function()) _scheduleTimer;
  final DateTime? Function(String providerInstanceId) _usageHoldUntil;
  final RuntimeNotice? Function(String sessionId) _activeNotice;
  final bool Function(RuntimeNotice notice) _ownsWait;
  final RuntimeNotice? Function(RuntimeNotice notice, DateTime deadline)
  _publishDeadline;
  final Random _random;

  /// The runtime-owned resume callback used for restored waits. It is expected
  /// to claim/rebuild the suspended turn and call `resumeSuspended` once.
  Future<void> Function(RuntimeNotice notice)? _resumeHandler;

  /// Only the latest restored timer for a session is kept.
  final Map<String, Timer> _resumeTimers = {};

  /// Sessions currently executing an automatic resume callback, so overlapping
  /// restore/bootstrap paths cannot fire twice.
  final Set<String> _resumeInFlight = <String>{};

  /// Deadline already claimed per session, so a restored callback that fires
  /// more than once claims the overdue wait only once.
  final Map<String, String> _claimedResumeDeadlines = {};

  void attachResumeHandler(
    Future<void> Function(RuntimeNotice notice)? handler,
  ) {
    _resumeHandler = handler;
  }

  /// Drops any restored wake for [sessionId] (Stop, clear, or abort).
  void cancelResumeTimer(String sessionId) {
    _resumeTimers.remove(sessionId)?.cancel();
  }

  /// Drops every trace of a restored wake for [sessionId], including the
  /// claimed deadline and in-flight marker, when the session is cleared.
  void forgetSession(String sessionId) {
    cancelResumeTimer(sessionId);
    _resumeInFlight.remove(sessionId);
    _claimedResumeDeadlines.remove(sessionId);
  }

  /// Waits [delay] for a retry of [token]'s turn, or until [dueAt] when an
  /// absolute provider reset deadline is given.
  ///
  /// A genuinely cancelable timer: stopping the turn cancels the scheduled
  /// retry instead of leaving a timer that can fire later. A provider reset
  /// deadline is waited for exactly: no jitter shifts it, and an elapsed timer
  /// is rechecked against the UTC due instant before it wakes the turn.
  Future<bool> waitForRetry(
    Future<void> token,
    Duration delay, {
    bool addJitter = true,
    DateTime? dueAt,
  }) async {
    final jitterMs = addJitter ? _random.nextInt(500) : 0;
    final wait = delay + Duration(milliseconds: jitterMs);
    final completer = Completer<bool>();
    Timer? timer;
    late void Function() schedule;
    schedule = () {
      final now = _now().toUtc();
      final target = dueAt?.toUtc() ?? now.add(wait);
      final remaining = target.difference(now);
      timer = _scheduleTimer(
        remaining.isNegative ? Duration.zero : remaining,
        () {
          if (dueAt != null && _now().toUtc().isBefore(dueAt.toUtc())) {
            schedule();
            return;
          }
          if (!completer.isCompleted) completer.complete(true);
        },
      );
    };
    schedule();
    token.whenComplete(() {
      timer?.cancel();
      if (!completer.isCompleted) completer.complete(false);
    });
    return completer.future;
  }

  /// Returns [notice] with a later [deadline] published, or [notice] itself
  /// when it already names that deadline.
  RuntimeNotice _withPublishedDeadline(
    RuntimeNotice notice,
    DateTime? deadline,
  ) {
    if (deadline == null) return notice;
    final current = notice.resumeAt?.toUtc();
    if (current != null && !deadline.isAfter(current)) return notice;
    return _publishDeadline(notice, deadline) ?? notice;
  }

  /// The effective absolute deadline of a waiting notice: its own due time, or
  /// a later validated provider hold extension, whichever is later.
  DateTime? effectiveDeadline(RuntimeNotice notice) {
    final resumeAt = notice.resumeAt?.toUtc();
    final providerId = notice.providerInstanceId;
    final holdUntil = providerId == null || providerId.isEmpty
        ? null
        : _usageHoldUntil(providerId);
    if (holdUntil == null) return resumeAt;
    if (resumeAt == null || holdUntil.isAfter(resumeAt)) return holdUntil;
    return resumeAt;
  }

  /// Schedules the restored auto-resume callback for [notice].
  void scheduleResume(RuntimeNotice notice, Duration delay) {
    final handler = _resumeHandler;
    if (handler == null) return;
    cancelResumeTimer(notice.sessionId);
    final safeDelay = delay.isNegative ? Duration.zero : delay;
    // The callback is bound to the run, work request and deadline it was
    // scheduled for, never to whatever notice the session happens to hold by
    // the time it fires.
    final scheduledRunId = notice.runId;
    final scheduledRequestId = notice.requestId;
    final scheduledDeadline = notice.resumeAt?.toUtc();
    _resumeTimers[notice.sessionId] = _scheduleTimer(safeDelay, () async {
      _resumeTimers.remove(notice.sessionId);
      final active = _activeNotice(notice.sessionId);
      if (active == null || active.status != RuntimeNoticeStatus.waiting) {
        return;
      }
      final now = _now().toUtc();
      final deadline = effectiveDeadline(active);
      // A hold extension learned after bootstrap is published and persisted
      // before the callback reschedules, so the visible deadline never lags
      // behind the deadline admission enforces.
      final owned = _withPublishedDeadline(active, deadline);
      final superseded =
          active.runId != scheduledRunId ||
          active.requestId != scheduledRequestId ||
          active.resumeAt?.toUtc() != scheduledDeadline;
      if (superseded) {
        final remaining = deadline != null && deadline.isAfter(now)
            ? deadline.difference(now)
            : Duration.zero;
        scheduleResume(owned, remaining);
        return;
      }
      // The deadline is rechecked at claim time: a restored or rescheduled
      // callback that fires early waits for the remaining interval instead of
      // claiming the turn, including a later provider hold extension.
      if (deadline != null && deadline.isAfter(now)) {
        scheduleResume(owned, deadline.difference(now));
        return;
      }
      // Only the run that durably owns the waiting work may claim the wake, so
      // an overdue wait is claimed once rather than once per restored callback.
      if (!_ownsWait(active)) return;
      final deadlineKey = deadline?.toIso8601String() ?? 'none';
      if (_claimedResumeDeadlines[notice.sessionId] == deadlineKey) return;
      if (_resumeInFlight.contains(notice.sessionId)) return;
      _claimedResumeDeadlines[notice.sessionId] = deadlineKey;
      _resumeInFlight.add(notice.sessionId);
      try {
        await handler(owned);
      } finally {
        _resumeInFlight.remove(notice.sessionId);
      }
    });
  }
}
