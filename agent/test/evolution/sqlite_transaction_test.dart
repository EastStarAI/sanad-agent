import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/busy_retry_policy.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/sqlite_transaction.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

/// A full disk must surface the real failure, never a second `ROLLBACK`.
///
/// SQLite aborts the whole transaction itself for `SQLITE_FULL` (and
/// `SQLITE_IOERR`, `SQLITE_NOMEM`, `SQLITE_BUSY`, `SQLITE_INTERRUPT`). The old
/// boundaries issued a bare `ROLLBACK` in their catch block, which raised
/// `SqliteException(1): cannot rollback - no transaction is active` and hid the
/// disk-full cause behind it. `PRAGMA max_page_count` makes the database
/// genuinely full without touching the host filesystem.
void main() {
  useIsolatedSanadStateRoot();

  late Directory root;
  late String databasePath;

  setUp(() {
    root = Directory.systemTemp.createTempSync('sanad_sqlite_tx_');
    databasePath = p.join(root.path, 'state.db');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  /// Opens a scratch database whose capacity is frozen at its current size.
  Database fullDatabase() {
    final db = sqlite3.open(databasePath);
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('CREATE TABLE payloads (value BLOB NOT NULL)');
    final pageCount = db.select('PRAGMA page_count').first.values.first as int;
    db.execute('PRAGMA max_page_count = $pageCount');
    return db;
  }

  /// Inserts more bytes than SQLite may still allocate.
  void writeBeyondCapacity(Database db) {
    db.execute('INSERT INTO payloads VALUES (?)', [
      List<int>.filled(256 * 1024, 7),
    ]);
  }

  test('SqliteException reports SQLITE_FULL and SQLite keeps no transaction', () {
    final db = fullDatabase();
    addTearDown(db.dispose);
    db.execute('BEGIN IMMEDIATE TRANSACTION');
    Object? failure;
    try {
      writeBeyondCapacity(db);
    } on SqliteException catch (error) {
      failure = error;
    }
    expect(failure, isA<SqliteException>());
    expect((failure! as SqliteException).resultCode & 0xff, 13);
    expect(
      db.autocommit,
      isTrue,
      reason: 'SQLite auto-rolls the transaction back on SQLITE_FULL',
    );
  });

  test('rollback is a no-op after SQLite auto-rolled the transaction back', () {
    final db = fullDatabase();
    addTearDown(db.dispose);
    db.execute('BEGIN IMMEDIATE TRANSACTION');
    expect(() => writeBeyondCapacity(db), throwsA(isA<SqliteException>()));
    expect(SqliteTransaction.rollbackQuietly(db), isFalse);
  });

  test('SqliteTransaction.run surfaces the original SQLITE_FULL failure', () {
    final db = fullDatabase();
    addTearDown(db.dispose);
    Object? failure;
    try {
      SqliteTransaction.runVoid(db, () => writeBeyondCapacity(db));
    } on SqliteException catch (error) {
      failure = error;
    }
    expect(failure, isA<SqliteException>());
    expect((failure! as SqliteException).resultCode & 0xff, 13);
    expect(
      (failure as SqliteException).message,
      isNot(contains('cannot rollback')),
    );
  });

  test('SqliteTransaction.run rethrows a failing callback unchanged', () {
    final db = sqlite3.open(databasePath);
    addTearDown(db.dispose);
    db.execute('CREATE TABLE payloads (value BLOB NOT NULL)');

    expect(
      () => SqliteTransaction.runVoid(db, () {
        db.execute('INSERT INTO payloads VALUES (?)', [
          List<int>.filled(16, 1),
        ]);
        throw StateError('repository failure');
      }),
      throwsA(isA<StateError>()),
    );
    expect(db.autocommit, isTrue);
    expect(
      db.select('SELECT COUNT(*) AS total FROM payloads').first['total'],
      0,
      reason: 'the failed transaction must be rolled back',
    );
  });

  test('abort rolls back and returns the reported outcome', () {
    final db = sqlite3.open(databasePath);
    addTearDown(db.dispose);
    db.execute('CREATE TABLE payloads (value BLOB NOT NULL)');

    final outcome = SqliteTransaction.run<String?>(db, () {
      db.execute('INSERT INTO payloads VALUES (?)', [
        List<int>.filled(16, 1),
      ]);
      SqliteTransaction.abort(null);
    });

    expect(outcome, isNull);
    expect(db.autocommit, isTrue);
    expect(
      db.select('SELECT COUNT(*) AS total FROM payloads').first['total'],
      0,
      reason: 'an aborted transaction must not commit its writes',
    );
  });

  test('replaceMessages surfaces SQLITE_FULL instead of a rollback error', () {
    final state = AgentStateDatabase.atPath(root.path);
    addTearDown(state.dispose);
    final db = SessionDB.fromState(state);
    addTearDown(db.dispose);
    const sessionId = 'disk-full-session';
    final now = DateTime.utc(2026, 11, 5);
    db.saveSession(
      SessionState(
        sessionId: sessionId,
        model: 'model',
        createdAt: now,
        updatedAt: now,
      ),
    );
    final pageCount =
        state.db.select('PRAGMA page_count').first.values.first as int;
    state.db.execute('PRAGMA max_page_count = $pageCount');

    Object? failure;
    try {
      db.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'x' * 262144),
      ]);
    } on SqliteException catch (error) {
      failure = error;
    }

    expect(failure, isA<SqliteException>());
    expect((failure! as SqliteException).resultCode & 0xff, 13);
    expect(
      (failure as SqliteException).message,
      isNot(contains('cannot rollback')),
      reason:
          'the original disk-full failure must reach the runtime, not the '
          'double-rollback error',
    );
    expect(state.db.autocommit, isTrue);
  });

  group('busy BEGIN retry', () {
    /// A file connection with a short busy timeout so a contended lock is
    /// observed in milliseconds instead of the 5 s production default.
    Database openConnection() {
      final db = sqlite3.open(databasePath);
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA busy_timeout = 50');
      return db;
    }

    Database seededConnection() {
      final db = openConnection();
      db.execute('CREATE TABLE payloads (value INTEGER NOT NULL)');
      return db;
    }

    test('a write boundary retries a busy BEGIN and commits after release', () {
      final db = seededConnection();
      addTearDown(db.dispose);
      final holder = openConnection();
      addTearDown(holder.dispose);
      holder.execute('BEGIN IMMEDIATE');

      final waits = <Duration>[];
      BusyRetryPolicy.defaultWait = (delay) {
        waits.add(delay);
        holder.execute('ROLLBACK');
      };
      addTearDown(() => BusyRetryPolicy.defaultWait = sleep);

      var runs = 0;
      SqliteTransaction.runVoid(db, () {
        runs++;
        expect(
          db.select('PRAGMA busy_timeout').first.values.first,
          50,
          reason: 'the connection timeout is restored before the action',
        );
        db.execute('INSERT INTO payloads VALUES (1)');
      });

      expect(runs, 1, reason: 'the action body must never run twice');
      expect(waits, [const Duration(milliseconds: 50)]);
      expect(
        db.select('SELECT COUNT(*) AS total FROM payloads').first['total'],
        1,
      );
      expect(db.autocommit, isTrue);
    });

    test('joinOrRun in autocommit retries the busy BEGIN the same way', () {
      final db = seededConnection();
      addTearDown(db.dispose);
      final holder = openConnection();
      addTearDown(holder.dispose);
      holder.execute('BEGIN IMMEDIATE');

      final waits = <Duration>[];
      BusyRetryPolicy.defaultWait = (delay) {
        waits.add(delay);
        holder.execute('ROLLBACK');
      };
      addTearDown(() => BusyRetryPolicy.defaultWait = sleep);

      var runs = 0;
      SqliteTransaction.joinOrRun<void>(db, () {
        runs++;
        db.execute('INSERT INTO payloads VALUES (2)');
      });

      expect(runs, 1);
      expect(waits, [const Duration(milliseconds: 50)]);
      expect(
        db.select('SELECT COUNT(*) AS total FROM payloads').first['total'],
        1,
      );
    });

    test('a joined boundary never retries independently', () {
      final db = seededConnection();
      addTearDown(db.dispose);

      final waits = <Duration>[];
      BusyRetryPolicy.defaultWait = waits.add;
      addTearDown(() => BusyRetryPolicy.defaultWait = sleep);

      final thrown = SqliteException(5, 'database is locked');
      var innerRuns = 0;
      Object? failure;
      try {
        SqliteTransaction.runVoid(db, () {
          SqliteTransaction.joinOrRun<void>(db, () {
            innerRuns++;
            throw thrown;
          });
        });
      } on SqliteException catch (error) {
        failure = error;
      }

      expect(
        identical(failure, thrown),
        isTrue,
        reason: 'the body failure escapes unchanged, never re-wrapped',
      );
      expect(
        innerRuns,
        1,
        reason: 'the outer boundary retries BEGIN only, never the action',
      );
      expect(waits, isEmpty);
      expect(db.autocommit, isTrue);
    });

    test('a holder that releases near the end still lets the write commit', () {
      final db = seededConnection();
      addTearDown(db.dispose);
      final holder = openConnection();
      addTearDown(holder.dispose);
      holder.execute('BEGIN IMMEDIATE');

      final waits = <Duration>[];
      BusyRetryPolicy.defaultWait = (delay) {
        waits.add(delay);
        if (waits.length == 3) holder.execute('ROLLBACK');
      };
      addTearDown(() => BusyRetryPolicy.defaultWait = sleep);

      var runs = 0;
      SqliteTransaction.runVoid(db, () {
        runs++;
        db.execute('INSERT INTO payloads VALUES (3)');
      });

      expect(runs, 1);
      expect(waits, const [
        Duration(milliseconds: 50),
        Duration(milliseconds: 100),
        Duration(milliseconds: 200),
      ]);
      expect(
        db.select('SELECT COUNT(*) AS total FROM payloads').first['total'],
        1,
      );
    });

    test('exhaustion rethrows the native busy from the last BEGIN', () {
      final db = seededConnection();
      addTearDown(db.dispose);
      final holder = openConnection();
      addTearDown(holder.dispose);
      holder.execute('BEGIN IMMEDIATE');

      final waits = <Duration>[];
      BusyRetryPolicy.defaultWait = waits.add;
      addTearDown(() => BusyRetryPolicy.defaultWait = sleep);

      var runs = 0;
      Object? failure;
      try {
        SqliteTransaction.runVoid(db, () => runs++);
      } on SqliteException catch (error) {
        failure = error;
      }

      expect(failure, isA<SqliteException>());
      expect(
        (failure! as SqliteException).resultCode,
        anyOf(5, 6),
        reason: 'the native BEGIN failure escapes as it was',
      );
      expect(runs, 0, reason: 'a failed acquisition never runs the action');
      expect(waits, const [
        Duration(milliseconds: 50),
        Duration(milliseconds: 100),
        Duration(milliseconds: 200),
      ]);
      expect(db.autocommit, isTrue);
    });

    test('readSnapshot reports a busy read once and never retries', () {
      // A rollback-journal database: an EXCLUSIVE holder blocks readers, so the
      // snapshot's first statement really fails with SQLITE_BUSY.
      final db = sqlite3.open(databasePath);
      addTearDown(db.dispose);
      db.execute('PRAGMA busy_timeout = 50');
      db.execute('CREATE TABLE payloads (value INTEGER NOT NULL)');
      final holder = sqlite3.open(databasePath);
      addTearDown(holder.dispose);
      holder.execute('BEGIN EXCLUSIVE');

      final waits = <Duration>[];
      BusyRetryPolicy.defaultWait = waits.add;
      addTearDown(() => BusyRetryPolicy.defaultWait = sleep);

      var reads = 0;
      Object? failure;
      try {
        SqliteTransaction.readSnapshot(db, () {
          reads++;
          db.select('SELECT COUNT(*) FROM payloads');
        });
      } on SqliteException catch (error) {
        failure = error;
      }

      expect(failure, isA<SqliteException>());
      expect((failure! as SqliteException).resultCode, 5);
      expect(reads, 1, reason: 'the read is never repeated');
      expect(waits, isEmpty);
    });

    test('readSnapshot stays deferred: it reads while another writes', () {
      final db = seededConnection();
      addTearDown(db.dispose);
      final holder = openConnection();
      addTearDown(holder.dispose);
      holder.execute('BEGIN IMMEDIATE');
      holder.execute('INSERT INTO payloads VALUES (1)');

      final waits = <Duration>[];
      BusyRetryPolicy.defaultWait = waits.add;
      addTearDown(() => BusyRetryPolicy.defaultWait = sleep);

      final total = SqliteTransaction.readSnapshot(
        db,
        () => db.select('SELECT COUNT(*) AS total FROM payloads').first['total'],
      );

      expect(
        total,
        0,
        reason: 'a deferred snapshot never waits for the write lock',
      );
      expect(waits, isEmpty, reason: 'a read snapshot never retries');
    });

    test('a write boundary holds the lock from BEGIN, so no 517 upgrade', () {
      final db = seededConnection();
      addTearDown(db.dispose);
      final other = openConnection();
      addTearDown(other.dispose);

      SqliteTransaction.runVoid(db, () {
        // A read before the first write is what a deferred BEGIN would turn
        // into a stale snapshot.
        db.select('SELECT COUNT(*) FROM payloads');
        other.execute('PRAGMA busy_timeout = 0');
        Object? competing;
        try {
          other.execute('INSERT INTO payloads VALUES (7)');
        } on SqliteException catch (error) {
          competing = error;
        }
        expect(
          competing,
          isA<SqliteException>(),
          reason: 'the write lock is already owned at BEGIN',
        );
        // Never SQLITE_BUSY_SNAPSHOT (517): this boundary did not upgrade.
        db.execute('INSERT INTO payloads VALUES (1)');
      });

      expect(
        db.select('SELECT COUNT(*) AS total FROM payloads').first['total'],
        1,
      );
    });
  });
}
