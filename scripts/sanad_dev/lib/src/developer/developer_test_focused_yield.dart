part of '../../sanad_dev_cli.dart';

/// Bound on how long one landing job stops starting new shards for waiting
/// focused runs.
const Duration testQueueFocusedYieldLimit = Duration(minutes: 2);

/// Poll interval while a landing job is yielded.
const Duration testQueueFocusedYieldPollInterval = Duration(milliseconds: 500);

/// Stops new landing-suite shards while another admission request is pending.
///
/// A landing job holds one admission lease for its whole life. A focused run
/// that arrives later can only be admitted when the machine's real headroom
/// rises above that lease, so the queue stops starting new shards while a
/// focused request is pending: running shards drain and free their memory, and
/// the focused run's short retry catches the window. The pause is bounded per
/// job, so a focused request that can never fit cannot starve landing. It never
/// stops a running shard and never changes an admission decision.
class TestQueueFocusedYield {
  TestQueueFocusedYield({
    required this.ledger,
    required this.ownRunId,
    this.limit = testQueueFocusedYieldLimit,
    this.pollInterval = testQueueFocusedYieldPollInterval,
    DateTime Function()? now,
    Future<void> Function(Duration duration)? sleep,
    void Function(String message)? log,
  }) : _now = now ?? DateTime.now,
       _sleep = sleep ?? Future<void>.delayed,
       _log = log {
    _remaining = limit;
  }

  final TestAdmissionLedger ledger;

  /// The landing job's own admission run id, never counted as a focused waiter.
  final String ownRunId;
  final Duration limit;
  final Duration pollInterval;
  final DateTime Function() _now;
  final Future<void> Function(Duration duration) _sleep;
  final void Function(String message)? _log;

  late Duration _remaining;
  Future<void>? _active;

  /// Awaits a focused waiter's departure, within this job's remaining bound.
  ///
  /// Concurrent shard workers share one wait instead of spending the bound
  /// once per worker.
  Future<void> beforeShardStart() {
    final active = _active;
    if (active != null) return active;
    if (_remaining <= Duration.zero) return Future<void>.value();
    final future = _waitForFocused().whenComplete(() => _active = null);
    _active = future;
    return future;
  }

  Future<void> _waitForFocused() async {
    var announced = false;
    while (_remaining > Duration.zero) {
      final List<TestAdmissionLedgerPending> pending;
      try {
        pending = (await ledger.snapshot()).pending
            .where((entry) => entry.runId != ownRunId)
            .toList();
      } on Object {
        // An unreadable ledger is not a reason to stall landing.
        return;
      }
      if (pending.isEmpty) {
        if (announced) {
          _log?.call('queue resumes starting shards: no focused test waits');
        }
        return;
      }
      if (!announced) {
        announced = true;
        _log?.call(
          'queue yielding new shards: focused test admission pending '
          '(bound ${_formatAdmissionElapsed(limit)})',
        );
      }
      final before = _now();
      await _sleep(pollInterval);
      _remaining -= _now().difference(before);
    }
    _log?.call(
      'queue resumes starting shards: yield bound '
      '${_formatAdmissionElapsed(limit)} spent',
    );
  }
}
