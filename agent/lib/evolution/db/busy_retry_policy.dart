import 'dart:io';

import 'package:logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:sqlite3/sqlite3.dart';

import 'schema/schema_migration_support.dart';

/// One bounded retry policy for SQLite lock contention on the agent-state
/// database write boundaries.
///
/// A boundary hands [run] only the smallest unit it may repeat: the `BEGIN` of
/// a write transaction, never a caller's action. Exhaustion rethrows the
/// original [SqliteException], so the operator still sees the real result code.
class BusyRetryPolicy {
  const BusyRetryPolicy({this.wait, this.maxRetries = 3});

  /// The policy every write boundary uses by default.
  static const BusyRetryPolicy standard = BusyRetryPolicy();

  /// A policy that never retries: a deferred read snapshot reports a busy or
  /// locked failure exactly as it happened.
  static const BusyRetryPolicy none = BusyRetryPolicy(maxRetries: 0);

  /// Progressive backoff between attempts.
  static const List<Duration> backoff = [
    Duration(milliseconds: 50),
    Duration(milliseconds: 100),
    Duration(milliseconds: 200),
  ];

  /// The wait between attempts for a policy that carries none.
  ///
  /// Tests replace it with a recorder so a retry is proven without sleeping
  /// through the production backoff.
  @visibleForTesting
  static void Function(Duration) defaultWait = sleep;

  /// How many times a busy/locked failure is retried.
  final int maxRetries;

  /// The wait before a retry, or null to use [defaultWait].
  final void Function(Duration)? wait;

  /// Runs [action], retrying a busy/locked [SqliteException] up to
  /// [maxRetries] times with one warning per retry.
  ///
  /// Only [action] is repeated, so a caller must pass an idempotent unit: a
  /// `BEGIN` that failed left no transaction behind, while a statement or a
  /// whole callback must not be handed here. `AgentStateDatabase` is the one
  /// exception: it passes its whole transaction closure because that outer
  /// owner keeps its established replay semantics, so a raw helper that joins
  /// it is still subject to the outer replay even though the raw boundary
  /// itself never repeats the action.
  T run<T>(T Function() action) {
    var attempt = 0;
    while (true) {
      try {
        return action();
      } on SqliteException catch (error) {
        if (!isBusyOrLocked(error) || attempt >= maxRetries) rethrow;
        final delay = backoff[attempt.clamp(0, backoff.length - 1)];
        attempt++;
        _logger.warning(
          'AgentStateDatabase busy (attempt $attempt/$maxRetries, '
          'retrying in ${delay.inMilliseconds}ms): '
          '${error.message} (code ${error.resultCode})',
        );
        (wait ?? defaultWait)(delay);
      }
    }
  }

  static final Logger _logger = Logger('AgentStateDatabase');
}
