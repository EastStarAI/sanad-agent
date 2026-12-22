import 'package:sqlite3/sqlite3.dart';

import 'busy_retry_policy.dart';

/// One reusable SQLite write-transaction boundary over a raw [Database].
///
/// SQLite aborts the whole transaction itself for fatal errors such as
/// `SQLITE_FULL`, `SQLITE_IOERR`, `SQLITE_NOMEM`, `SQLITE_BUSY`, and
/// `SQLITE_INTERRUPT`. A later bare `ROLLBACK` then raises
/// `cannot rollback - no transaction is active`, which replaces the real
/// failure before it can reach the operator (a full disk surfaced as a
/// provider error). Every write boundary therefore rolls back only while the
/// connection still has a transaction, and always lets the original error
/// escape.
///
/// A write boundary takes its lock at `BEGIN IMMEDIATE` and retries only that
/// `BEGIN` through [BusyRetryPolicy]: once the transaction is open, the
/// caller's action runs exactly once and is never repeated. [readSnapshot] is
/// the one deferred, non-retrying boundary, because a read must not take the
/// write lock.
class SqliteTransaction {
  SqliteTransaction._();

  /// Busy timeout for one retried write `BEGIN` attempt.
  ///
  /// Four attempts at a connection's 5000ms timeout block the isolate for a
  /// measured 21.5s, longer than a supervisor follow probe or the daemon's own
  /// health answer can afford. Capping each attempt keeps the whole
  /// acquisition near 8s while still absorbing a short lock. A connection
  /// configured with a shorter timeout keeps it: the cap never raises a wait.
  static const Duration beginBusyTimeout = Duration(milliseconds: 1900);

  /// Opens the transaction these helpers bracket.
  static void begin(Database db, {bool immediate = true}) {
    db.execute(immediate ? 'BEGIN IMMEDIATE TRANSACTION' : 'BEGIN TRANSACTION');
  }

  /// Runs [action] inside one write transaction and returns its result.
  ///
  /// The write lock is taken at [begin], so a contended database waits and
  /// retries there instead of failing on the first write after a read (the
  /// `SQLITE_BUSY_SNAPSHOT` upgrade). [action] must be synchronous and runs at
  /// most once: a thrown error rolls the transaction back when SQLite still
  /// has one and rethrows that same error unchanged, so an auto-rolled-back
  /// transaction can never surface a rollback failure instead of the failure
  /// that caused it. [abort] exits the callback without committing while still
  /// returning a value to the caller.
  static T run<T>(
    Database db,
    T Function() action, {
    bool immediate = true,
    BusyRetryPolicy policy = BusyRetryPolicy.standard,
  }) {
    policy.run(() => _acquire(db, immediate: immediate));
    try {
      // Invoked through [Function] so a `void` callback type still shares this
      // single commit/rollback path.
      final Object? result = _invoke(action);
      if (result is Future) {
        throw StateError(
          'SqliteTransaction.run callbacks must be synchronous.',
        );
      }
      db.execute('COMMIT');
      return result as T;
    } catch (error) {
      rollbackQuietly(db);
      if (error is _SqliteTransactionAbort) {
        return error.result as T;
      }
      rethrow;
    }
  }

  /// [run] for a callback that produces no value.
  static void runVoid(
    Database db,
    void Function() action, {
    bool immediate = true,
    BusyRetryPolicy policy = BusyRetryPolicy.standard,
  }) {
    run<void>(db, action, immediate: immediate, policy: policy);
  }

  /// Runs [action] inside a transaction, or inside the caller's when [db] is
  /// already in one.
  ///
  /// A caller that owns an aggregate boundary keeps it; a caller that forgot
  /// one still gets one atomic unit instead of a sequence of autocommit
  /// statements, with the busy `BEGIN` retried. [action] must be synchronous,
  /// like [run].
  static T joinOrRun<T>(
    Database db,
    T Function() action, {
    BusyRetryPolicy policy = BusyRetryPolicy.standard,
  }) => db.autocommit ? run(db, action, policy: policy) : action();

  /// Runs [read] as one durable read snapshot.
  ///
  /// SQLite opens the read transaction at the callback's first statement and
  /// keeps it until the commit, so every statement a read issues observes the
  /// same state even when another connection commits in between (WAL keeps the
  /// writer running while this snapshot stays open). Callers use this to keep a
  /// page's rows and the token that describes them from two different states.
  ///
  /// It stays deferred and never retries: a read takes no write lock, and a
  /// busy or locked failure is reported exactly as it happened instead of
  /// repeating a caller's read.
  static T readSnapshot<T>(Database db, T Function() read) =>
      run<T>(db, read, immediate: false, policy: BusyRetryPolicy.none);

  /// Takes the transaction's lock, bounded for one write attempt.
  ///
  /// A write boundary caps this connection's busy timeout for the attempt and
  /// restores it in `finally` before the action runs, so the body and every
  /// later statement keep the configured wait. A read snapshot stays deferred
  /// and untouched.
  static void _acquire(Database db, {required bool immediate}) {
    if (!immediate) {
      begin(db, immediate: false);
      return;
    }
    final configured =
        db.select('PRAGMA busy_timeout').first.values.first as int;
    final attempt = configured < beginBusyTimeout.inMilliseconds
        ? configured
        : beginBusyTimeout.inMilliseconds;
    try {
      db.execute('PRAGMA busy_timeout = $attempt');
      begin(db, immediate: true);
    } finally {
      db.execute('PRAGMA busy_timeout = $configured');
    }
  }

  static Object? _invoke(Function action) => action();

  /// Ends the enclosing [run] transaction without committing and returns
  /// [result] from it.
  ///
  /// Used by boundaries that report a controlled outcome (for example "target
  /// not found") instead of throwing a failure.
  static Never abort(Object? result) => throw _SqliteTransactionAbort(result);

  /// Rolls back the connection's open transaction when SQLite still holds one.
  ///
  /// Returns `false` when nothing was rolled back, which is the normal outcome
  /// after SQLite already auto-rolled the transaction back. A rollback failure
  /// propagates so a deliberate abort can never leave a transaction open.
  static bool rollback(Database db) {
    if (db.autocommit) return false;
    db.execute('ROLLBACK');
    return true;
  }

  /// Rolls back [db] like [rollback] but never throws.
  ///
  /// Error paths use this so a failed rollback cannot mask the original
  /// failure the caller is about to rethrow.
  static bool rollbackQuietly(Database db) {
    try {
      return rollback(db);
    } on SqliteException {
      return false;
    }
  }

  /// Rolls [savepoint] back when SQLite still has a transaction, then releases
  /// it. Nothing runs when the whole transaction was already auto-rolled back,
  /// because the savepoint no longer exists either. Failure is suppressed for
  /// the same reason as [rollbackQuietly].
  static void rollbackSavepointQuietly(Database db, String savepoint) {
    if (db.autocommit) return;
    try {
      db.execute('ROLLBACK TO SAVEPOINT $savepoint');
      db.execute('RELEASE SAVEPOINT $savepoint');
    } on SqliteException {
      // The original failure is the one that must escape.
    }
  }
}

/// Carries the value a [SqliteTransaction.abort] returns from its `run`.
class _SqliteTransactionAbort implements Exception {
  final Object? result;

  const _SqliteTransactionAbort(this.result);
}
