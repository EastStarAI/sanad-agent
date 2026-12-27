import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';

/// The one-second clock the activity bar's elapsed timer reads.
///
/// It ticks while there is running work or a live background call, so an idle
/// conversation holds no timer, and it is the single owner of the [notifier]
/// both activity rows listen to.
class TimelineClock {
  TimelineClock({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  late final ValueNotifier<DateTime> notifier = ValueNotifier<DateTime>(_now());
  Timer? _timer;
  bool _disposed = false;

  /// Starts ticking when [hasRunningWork] is true and stops otherwise.
  /// Syncs the timer from the conversation's activity eligibility and events.
  void syncForActivity({
    required bool activityEligible,
    required Iterable<CanonicalEvent> messages,
  }) {
    sync(
      hasRunningWork:
          activityEligible ||
          messages.any(
            (message) =>
                message.status == EventStatus.running ||
                // A moved call outlives its turn: its row keeps counting until
                // the durable task ends, live and after a reload.
                (message.background?.isRunning ?? false),
          ),
    );
  }

  void sync({required bool hasRunningWork}) {
    if (hasRunningWork) {
      if (_timer == null || !_timer!.isActive) {
        _timer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (_disposed) return;
          notifier.value = _now();
        });
      }
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    notifier.dispose();
  }
}
