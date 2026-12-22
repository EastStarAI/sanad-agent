import 'dart:async';

/// The stream-subscription cancellation of one run, while it is still pending.
///
/// Cancelling a subscription can outlive the run's stop acknowledgement (the
/// cancellation scope has a cleanup deadline), so the pending future is kept
/// here for the stop path to observe and to drain the queue once it settles.
class RunStreamCancellation {
  Future<void>? _pending;

  /// The cancellation still in flight, or null when nothing is cancelling.
  Future<void>? get pending => _pending;

  Future<void> cancel(StreamSubscription<String> subscription) {
    final cancellation = subscription.cancel();
    _pending = cancellation;
    return cancellation.whenComplete(() {
      if (identical(_pending, cancellation)) {
        _pending = null;
      }
    });
  }
}
