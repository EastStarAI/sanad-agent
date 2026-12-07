import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sqlite3/sqlite3.dart';

import '../db/agent_state_database.dart';
import '../db/sqlite_transaction.dart';
import 'session_search_projection.dart';

/// Progressive, resumable projection backfill.
///
/// The startup migration only creates the empty tables and the per-session
/// completeness rows a new session needs; it never scans history. This runner
/// rebuilds unindexed sessions in bounded chunks, one write transaction per
/// session, and yields to the event loop between chunks, so a live-scale
/// database becomes searchable progressively instead of delaying daemon
/// readiness or blocking the message pump.
///
/// Correctness does not depend on the backfill finishing: until a session is
/// rebuilt, `complete` stays 0 and the read path serves it from the legacy scan,
/// so every row is searchable before, during, and after a backfill, and after a
/// crash that interrupted one.
///
/// A session whose stored payload cannot be decoded is skipped for the run and
/// stays on the fallback path; it is retried on the next process start because
/// the completeness flag is never raised without a full rebuild.
class SearchProjectionBackfill {
  static final Logger _logger = Logger('SearchProjectionBackfill');

  /// Sessions rebuilt per chunk before yielding to the event loop.
  static const int defaultChunkSize = 20;

  /// Messages written per transaction before yielding to the event loop.
  ///
  /// This is the number that bounds how long the daemon's pump can wait: the unit
  /// is work, not sessions, so twenty small sessions and one huge session cost the
  /// same. A session larger than this is rebuilt in consecutive slices, and only
  /// the slice that reaches its end marks it complete.
  static const int defaultSliceMessages = 200;

  /// Every backfill this process created.
  ///
  /// A daemon hosts one runtime and therefore one backfill, started by the
  /// first search. The termination hook needs to reach it without resolving a
  /// database it may never have opened, so a started run is registered here for
  /// the lifetime of its stop.
  static final Set<SearchProjectionBackfill> _instances = <SearchProjectionBackfill>{};

  /// Stops every backfill this process started and waits for an in-flight chunk
  /// to commit.
  ///
  /// Shutdown uses this so a stop never leaves a write loop that keeps
  /// scheduling chunks against a database the process is about to close.
  static Future<void> stopAll() async {
    for (final instance in [..._instances]) {
      await instance.stop();
    }
  }

  final AgentStateDatabase _state;
  final int chunkSize;
  final int sliceMessages;
  final Future<void> Function() _yield;

  /// Longest single write transaction observed in this process, in microseconds.
  int get maxSliceMicros => _maxSliceMicros;
  int _maxSliceMicros = 0;

  /// Write transactions performed, so a mean can be formed next to the max.
  int get slices => _slices;
  int _slices = 0;
  int _sliceMicros = 0;

  /// Mean write transaction, in microseconds.
  int get meanSliceMicros => _slices == 0 ? 0 : _sliceMicros ~/ _slices;

  Future<void>? _running;
  bool _cancelled = false;

  SearchProjectionBackfill(
    this._state, {
    this.chunkSize = defaultChunkSize,
    this.sliceMessages = defaultSliceMessages,
    Future<void> Function()? yieldToEventLoop,
  }) : _yield = yieldToEventLoop ?? (() => Future<void>.delayed(Duration.zero));

  bool get isRunning => _running != null;

  /// Starts the backfill once. Later calls return the same run.
  ///
  /// The returned future never completes with an error: a database failure is
  /// logged and ends the run, because the caller is a search that must not fail
  /// and nobody awaits this future.
  Future<void>? ensureStarted() {
    if (_running != null) return _running;
    if (!SearchProjectionWriter.hasIncompleteSessions(_state.db)) return null;
    _cancelled = false;
    _instances.add(this);
    final run = _run();
    _running = run;
    return run;
  }

  /// Runs to completion (or cancellation) and reports the number of sessions
  /// that were rebuilt.
  Future<int> runToCompletion() async {
    _cancelled = false;
    _instances.add(this);
    final run = _running ??= _run();
    await run;
    return _rebuilt;
  }

  /// Rebuilds at most one chunk of the current incomplete set.
  ///
  /// This exists for the benchmark's mid-backfill arm: a database that is
  /// genuinely partly projected needs one committed chunk, not a cancellation
  /// before the first one. Returns the number of sessions this chunk rebuilt.
  Future<int> runOneChunk() async {
    _cancelled = false;
    var processed = 0;
    final sessionIds = SearchProjectionWriter.incompleteSessions(
      _state.db,
      limit: chunkSize,
    );
    for (final sessionId in sessionIds) {
      if (_cancelled) break;
      if (await _rebuildOneAsync(sessionId)) processed++;
    }
    return processed;
  }

  /// Stops scheduling further chunks and waits for the chunk in flight.
  ///
  /// A stopped backfill leaves no partial session behind: each session is one
  /// transaction, so an interrupted run simply means more sessions stay on the
  /// fallback path until the next start.
  Future<void> stop() async {
    _cancelled = true;
    final running = _running;
    if (running != null) await running;
    _instances.remove(this);
  }

  /// Stops scheduling further chunks. A chunk already in flight finishes and
  /// commits; nothing is left half-written.
  void cancel() {
    _cancelled = true;
  }

  int _rebuilt = 0;
  int _skipped = 0;
  int _invalidated = 0;

  /// Sessions left incomplete because their history changed during the rebuild.
  int get invalidatedSessions => _invalidated;

  /// Sessions rebuilt by the most recent run.
  int get rebuiltSessions => _rebuilt;

  /// Sessions left unindexed because their stored payload could not be
  /// decoded.
  int get skippedSessions => _skipped;

  Future<void> _run() async {
    _rebuilt = 0;
    _skipped = 0;
    final stopwatch = Stopwatch()..start();
    var after = '';
    try {
      while (!_cancelled) {
        final sessionIds = SearchProjectionWriter.incompleteSessions(
          _state.db,
          limit: chunkSize,
          afterSessionId: after,
        );
        if (sessionIds.isEmpty) break;
        for (final sessionId in sessionIds) {
          after = sessionId;
          if (_cancelled) break;
          await _rebuildOneAsync(sessionId);
        }
        await _yield();
      }
    } on SqliteException catch (error) {
      // Nothing awaits this future, so an escaping database error would surface
      // as an unhandled asynchronous error and take no useful decision. The
      // read path stays correct on the fallback either way; report the type and
      // stop this run. Any other error is a defect and must keep propagating.
      _logger.warning(
        'Search projection backfill stopped on a database error: '
        '${error.runtimeType}',
      );
    } finally {
      _running = null;
      _instances.remove(this);
      if (_rebuilt > 0 || _skipped > 0) {
        _logger.info(
          'Search projection backfill finished: rebuilt=$_rebuilt '
          'deferred=$_skipped elapsed_ms=${stopwatch.elapsedMilliseconds}',
        );
      }
    }
  }

  /// Rebuilds one session in its own transaction and counts the outcome.
  /// Rebuilds one session in bounded slices.
  ///
  /// Between slices the run yields, so the daemon's pump gets control every
  /// [sliceMessages] rows instead of every session. A cancelled run leaves the
  /// session incomplete, which the read path already handles by falling back.
  Future<bool> _rebuildOneAsync(String sessionId) async {
    var after = 0;
    var first = true;
    // Captured before the first slice; a session that changes shape during the
    // rebuild is not allowed to claim completeness.
    final expected = SearchProjectionWriter.sessionFingerprint(
      _state.db,
      sessionId,
    );
    while (!_cancelled) {
      final watch = Stopwatch()..start();
      final result = SqliteTransaction.joinOrRun(
        _state.db,
        () => SearchProjectionWriter.rebuildSessionSlice(
          _state.db,
          sessionId,
          afterRowId: after,
          maxMessages: sliceMessages,
          first: first,
        ),
      );
      watch.stop();
      if (watch.elapsedMicroseconds > _maxSliceMicros) {
        _maxSliceMicros = watch.elapsedMicroseconds;
      }
      _slices++;
      _sliceMicros += watch.elapsedMicroseconds;
      first = false;
      after = result.afterRowId;
      if (!result.done) {
        if (_cancelled) return false;
        await _yield();
        continue;
      }
      final actual = SearchProjectionWriter.sessionFingerprint(
        _state.db,
        sessionId,
      );
      if (actual != expected) {
        // A row arrived or left mid-rebuild, so the slices cannot prove they
        // covered the session. Fall back rather than publish a partial index.
        SearchProjectionWriter.markSessionIncomplete(_state.db, sessionId);
        _invalidated++;
        return false;
      }
      _rebuilt++;
      return true;
    }
    return false;
  }
}
