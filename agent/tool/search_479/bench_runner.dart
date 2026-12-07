import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/schema/search_projection_schema.dart';
import 'package:sanad_agent/evolution/db/sqlite_transaction.dart';
import 'package:sanad_agent/evolution/db/terminal_assistant_classifier.dart';
import 'package:sanad_agent/evolution/models/session_search.dart';
import 'package:sanad_agent/evolution/search/search_projection_backfill.dart';
import 'package:sanad_agent/evolution/search/session_search_projection.dart';
import 'package:sanad_agent/evolution/search/session_search_query.dart';

import 'package:sqlite3/sqlite3.dart';

import 'bench_safety.dart';

/// Offline conversation-search benchmark for Issue 479.
///
/// The harness never opens a live Sanad database, a Sanad Home, or a provider
/// configuration. It reads one operator-supplied copy, writes only inside the
/// operator's output directory, and emits aggregate durations, counters,
/// boolean equalities, and SHA-256 digests. Query terms, titles, snippets, row
/// content, session ids, and file paths never appear in its output.
class BenchRunner {
  final String repositoryRoot;
  final String outputDirectory;

  BenchRunner({required this.repositoryRoot, required this.outputDirectory});

  String get _out => outputDirectory;
  String get _snapshotPath => p.join(_out, 'snapshot.db');
  String get _manifestPath => p.join(_out, 'snapshot.manifest.json');

  // ── prepare ───────────────────────────────────────────────────────────────

  /// Makes one pristine snapshot from an operator copy.
  ///
  /// The operator's file is never handed to SQLite: it is byte-copied into the
  /// scratch directory first, and that copy is opened read-write so the engine
  /// can create its own WAL sidecars and `VACUUM INTO` the pristine snapshot.
  /// The operator's file therefore gains no sidecar and is never modified.
  Map<String, Object?> prepare({required String sourcePath}) {
    BenchSafety.requireExternalDatabaseCopy(
      sourcePath,
      repositoryRoot: repositoryRoot,
      worktreeRoots: BenchSafety.worktreeRoots(repositoryRoot),
    );
    if (File(_snapshotPath).existsSync()) {
      throw const BenchSafetyException('snapshot already exists in out-dir');
    }
    final sourceCopyPath = p.join(_out, 'source.copy.db');
    _deleteDatabaseFiles(sourceCopyPath);
    // The sidecar rule is re-evaluated around the read as well as before it: a
    // writer that opens the file between validation and the copy would make the
    // bytes we copy a mix of a live WAL and a stale main file, which no digest
    // can detect.
    BenchSafety.requireNoLiveSidecars(sourcePath);
    final sourceDigest = BenchSafety.fileDigest(sourcePath);
    _copyFile(sourcePath, sourceCopyPath);
    BenchSafety.requireNoLiveSidecars(sourcePath);
    if (BenchSafety.fileDigest(sourceCopyPath) != sourceDigest) {
      throw const BenchSafetyException('input copy is not byte-identical');
    }
    final manifest = <String, Object?>{};
    final source = sqlite3.open(sourceCopyPath);
    try {
      final integrity = source
          .select('PRAGMA integrity_check')
          .first
          .values
          .first
          .toString();
      if (integrity != 'ok') {
        throw const BenchSafetyException(
          'source copy failed an integrity check',
        );
      }
      manifest.addAll({
        'schema_version': 1,
        'source_sha256': sourceDigest,
        'bytes': File(sourceCopyPath).lengthSync(),
        'page_size': _pragmaInt(source, 'page_size'),
        'page_count': _pragmaInt(source, 'page_count'),
        'journal_mode': _pragmaText(source, 'journal_mode'),
        'sqlite_version': sqlite3.version.libVersion,
        'sessions': _count(source, 'sessions'),
        'messages': _count(source, 'messages'),
        'schema_digest': _schemaDigest(source),
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
      source.execute(
        "VACUUM INTO '${_snapshotPath.replaceAll("'", "''")}'",
      );
    } finally {
      source.dispose();
    }
    _deleteDatabaseFiles(sourceCopyPath);
    manifest['snapshot_sha256'] = BenchSafety.fileDigest(_snapshotPath);
    BenchSafety.writeJson(_manifestPath, manifest);
    return {
      'snapshot_sha256': manifest['snapshot_sha256'],
      'sessions': manifest['sessions'],
      'messages': manifest['messages'],
      'page_size': manifest['page_size'],
      'journal_mode': manifest['journal_mode'],
      'sqlite_version': manifest['sqlite_version'],
    };
  }

  // ── arm ───────────────────────────────────────────────────────────────────

  /// Materialises one arm's working copy from the pristine snapshot.
  Future<Map<String, Object?>> arm({
    required String arm,
    bool midBackfill = false,
    int backfillChunkSize = SearchProjectionBackfill.defaultChunkSize,
  }) async {
    final manifest = _readManifest();
    final armDirectory = Directory(p.join(_out, 'arms'));
    if (!armDirectory.existsSync()) armDirectory.createSync(recursive: true);
    final target = p.join(armDirectory.path, '$arm.db');
    _deleteDatabaseFiles(target);
    _copyFile(_snapshotPath, target);
    final before = BenchSafety.fileDigest(target);
    if (before != manifest['snapshot_sha256']) {
      throw const BenchSafetyException('arm copy is not byte-identical');
    }
    final report = <String, Object?>{
      'arm': arm,
      'snapshot_sha256': before,
      'arm_sha256': before,
      'migrated': false,
      'backfill': 'not_applicable',
    };
    if (arm == 'candidate') {
      final state = AgentStateDatabase.externalFile(target);
      try {
        final pendingBefore = _projectionPending(state.db);
        final totalSessions = _count(state.db, 'sessions');
        final backfill = SearchProjectionBackfill(
          state,
          chunkSize: backfillChunkSize,
        );
        if (midBackfill) {
          if (pendingBefore == 0) {
            throw const BenchSafetyException(
              'arm is already fully projected; nothing to leave mid-backfill',
            );
          }
          await backfill.runOneChunk();
          final pendingAfter = _projectionPending(state.db);
          if (pendingAfter == 0 || pendingAfter >= totalSessions) {
            throw const BenchSafetyException(
              'mid-backfill arm is not partially projected; '
              'set --chunk below the session count',
            );
          }
          report
            ..['migrated'] = true
            ..['backfill'] = 'partial'
            ..['projection_pending_before'] = pendingBefore
            ..['projection_pending_after'] = pendingAfter
            ..['projection_sessions_total'] = totalSessions
            ..['sessions_rebuilt'] = backfill.rebuiltSessions;
        } else {
          await backfill.runToCompletion();
          report
            ..['migrated'] = true
            ..['backfill'] = 'complete'
            ..['projection_pending_before'] = pendingBefore
            ..['projection_pending_after'] = _projectionPending(state.db)
            ..['projection_sessions_total'] = totalSessions
            ..['sessions_rebuilt'] = backfill.rebuiltSessions;
        }
      } finally {
        state.dispose();
      }
    }
    BenchSafety.writeJson(p.join(armDirectory.path, '$arm.json'), report);
    return report;
  }

  // ── run ───────────────────────────────────────────────────────────────────

  /// Measures one arm's read path over the workload.
  Future<Map<String, Object?>> run({
    required String arm,
    int limit = 20,
    int repeat = 10,
    int warmup = 3,
    String? termsPath,
    int writeInserts = 0,
    int concurrencyReads = 0,
  }) async {
    final manifest = _readManifest();
    final databasePath = p.join(_out, 'arms', '$arm.db');
    if (!File(databasePath).existsSync()) {
      throw const BenchSafetyException('arm is not materialised');
    }
    final database = openStaticDatabase(databasePath);
    database.execute('PRAGMA busy_timeout = 5000');
    database.execute('PRAGMA query_only = ON');
    _registerNormalizer(database);
    final workload = termsPath == null
        ? _sampleTerms(database)
        : _readTerms(termsPath);
    final workloadDigest = sha256
        .convert(utf8.encode(workload.join('\u0000')))
        .toString();
    final queries = <String, Object?>{};
    final samples = <int>[];
    final hitTuples = <String>[];
    final pageTuples = <String>[];
    var coldMs = 0;
    var hits = 0;
    var errors = 0;
    try {
      for (var index = 0; index < workload.length; index++) {
        final term = workload[index];
        final request = SessionSearchRequest(query: term, limit: limit);
        for (var i = 0; i < warmup; i++) {
          _execute(database, arm, request);
        }
        final querySamples = <int>[];
        var queryHits = 0;
        final stopwatch = Stopwatch();
        for (var i = 0; i < repeat; i++) {
          stopwatch
            ..reset()
            ..start();
          final rows = _execute(database, arm, request);
          stopwatch.stop();
          querySamples.add(stopwatch.elapsedMicroseconds);
          samples.add(stopwatch.elapsedMicroseconds);
          if (index == 0 && i == 0) coldMs = stopwatch.elapsedMilliseconds;
          queryHits = rows.length;
          hitTuples.addAll(_rowTuples(rows));
        }
        hits += queryHits;
        final pageRequest = SessionSearchRequest(query: term, limit: 5);
        pageTuples.addAll(_pageWalkTuples(database, arm, pageRequest));
        queries['q$index'] = {
          'hits': queryHits,
          'p95_ms': _percentile(querySamples, 0.95) / 1000,
        };
      }
    } on Object catch (error) {
      errors++;
      queries['error'] = error.runtimeType.toString();
    }
    final sorted = [...samples]..sort();
    final metrics = <String, Object?>{
      'schema_version': 1,
      'arm': arm,
      'snapshot_sha256': manifest['snapshot_sha256'],
      'workload_sha256': workloadDigest,
      'workload_terms': workload.length,
      'limit': limit,
      'repeat': repeat,
      'warmup': warmup,
      'sqlite_version': manifest['sqlite_version'],
      'page_size': manifest['page_size'],
      'journal_mode': manifest['journal_mode'],
      'queries': queries,
      'wall_ms': {
        'samples': sorted.length,
        'min': sorted.isEmpty ? 0 : sorted.first / 1000,
        'p50': _percentile(sorted, 0.50) / 1000,
        'p95': _percentile(sorted, 0.95) / 1000,
        'p99': _percentile(sorted, 0.99) / 1000,
        'max': sorted.isEmpty ? 0 : sorted.last / 1000,
      },
      'cold_ms': coldMs,
      'hits': hits,
      'hit_digest': _digestTuples(hitTuples),
      'page_digest': _digestTuples(pageTuples),
      'errors': errors,
      'host': _hostFacts(),
    };
    database.dispose();
    if (writeInserts > 0) {
      metrics['write'] = await _writeArm(arm, databasePath, writeInserts);
    }
    if (concurrencyReads > 0) {
      metrics['concurrency'] = await _concurrencyArm(
        databasePath,
        arm,
        workload.isEmpty ? 'a' : workload.first,
        limit,
        concurrencyReads,
      );
    }
    BenchSafety.writeJson(p.join(_out, 'metrics-$arm.json'), metrics);
    return metrics;
  }

  // ── compare ───────────────────────────────────────────────────────────────

  /// Reads both metrics files and prints the acceptance verdict.
  Map<String, Object?> compare() {
    final baseline = BenchSafety.readJson(
      p.join(_out, 'metrics-baseline.json'),
    );
    final candidate = BenchSafety.readJson(
      p.join(_out, 'metrics-candidate.json'),
    );
    double number(Map<String, Object?> metrics, String key, String field) =>
        ((metrics[key] as Map)[field] as num).toDouble();

    final baselineP95 = number(baseline, 'wall_ms', 'p95');
    final candidateP95 = number(candidate, 'wall_ms', 'p95');
    final candidateP99 = number(candidate, 'wall_ms', 'p99');
    final candidateCold = (candidate['cold_ms'] as num).toDouble();
    final parity = baseline['hit_digest'] == candidate['hit_digest'];
    final pages = baseline['page_digest'] == candidate['page_digest'];
    final improvement = candidateP95 == 0
        ? double.infinity
        : baselineP95 / candidateP95;
    final gates = <String, Object?>{
      'g4_semantics_exact': parity,
      'g5_pagination_exact': pages,
      'g1_candidate_p95_le_1s': candidateP95 <= 1000,
      'g1b_candidate_p99_le_3s': candidateP99 <= 3000,
      'g2_improvement_ge_10x': improvement >= 10,
      'g3_cold_le_3s': candidateCold <= 3000,
    };
    final passed = gates.values.every((value) => value == true);
    final verdict = <String, Object?>{
      'schema_version': 1,
      'snapshot_sha256': baseline['snapshot_sha256'],
      'workload_sha256': baseline['workload_sha256'],
      'baseline_p95_ms': baselineP95,
      'candidate_p95_ms': candidateP95,
      'candidate_p99_ms': candidateP99,
      'candidate_cold_ms': candidateCold,
      'improvement_x': improvement,
      'hit_digest_equal': parity,
      'page_digest_equal': pages,
      'gates': gates,
      'passed': passed,
      'note': parity && pages
          ? 'semantics verified; timings are the performance verdict'
          : 'hit or page parity failed: a design failure, not a timing result',
    };
    BenchSafety.writeJson(p.join(_out, 'compare.json'), verdict);
    return verdict;
  }

  /// Phase breakdown of the candidate read path, plus the cost of building the
  /// projection on a copy of the same snapshot.
  ///
  /// Answers where a search's time actually goes, which no aggregate p95 can:
  /// the projection query, the incomplete-session scan, the message reads, the
  /// decode/classify/match reduction, and the merge. Then it measures the two
  /// alternatives to a fallback — build the projection before the search needs
  /// it, and search after the build — on a scratch copy inside the output
  /// directory.
  ///
  /// The artifact carries durations, counts, and digests. It never carries a
  /// term, a session id, a title, or a message body, and terms are reported by
  /// their index in the workload file only.
  Future<Map<String, Object?>> profile({
    required String arm,
    String? termsPath,
    int limit = 20,
    int repeats = 1,
  }) async {
    final databasePath = p.join(_out, 'arms', '$arm.db');
    if (!File(databasePath).existsSync()) {
      throw const BenchSafetyException('arm is not materialised');
    }
    // The phase breakdown belongs to the candidate read path, which needs the
    // projection tables to exist even when they are empty.
    final probe = _readOnly(databasePath);
    final migrated = probe.select(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      [SearchProjectionSchema.stateTable],
    ).isNotEmpty;
    probe.dispose();
    if (!migrated) {
      throw const BenchSafetyException('arm has no projection state');
    }
    final workload = termsPath == null
        ? _sampleTerms(_readOnly(databasePath))
        : _readTerms(termsPath);
    final database = _readOnly(databasePath);
    final terms = <Map<String, Object?>>[];
    try {
      _registerNormalizer(database);
      final timings = SearchPhaseTimings();
      final engine = SessionSearchQueryEngine(database)..timings = timings;
      for (var index = 0; index < workload.length; index++) {
        final request = SessionSearchRequest(query: workload[index], limit: limit);
        engine.search(request); // warm this term's pages before timing it
        final before = _phaseSnapshot(timings);
        final watch = Stopwatch()..start();
        var hits = 0;
        for (var repeat = 0; repeat < repeats; repeat++) {
          hits = engine.search(request).hits.length;
        }
        watch.stop();
        terms.add({
          'term_index': index,
          'repeat': repeats,
          'hits': hits,
          'wall_ms': watch.elapsedMicroseconds / 1000 / repeats,
          'phases': _phaseDelta(before, timings, repeats: repeats),
        });
      }
    } finally {
      database.dispose();
    }

    final build = await _measureBuild(arm);
    final report = <String, Object?>{
      'arm': arm,
      'snapshot_sha256': _readManifest()['snapshot_sha256'],
      'workload_digest': sha256
          .convert(utf8.encode(workload.join('\u0000')))
          .toString(),
      'workload_size': workload.length,
      'terms': terms,
      'build': build,
    };
    BenchSafety.writeJson(p.join(_out, 'profile-$arm.json'), report);
    return report;
  }

  /// Times a full projection build on a scratch copy of [arm]'s snapshot, then
  /// times one search on the built copy.
  ///
  /// This is the build-before-need measurement: the same bytes have to be read
  /// either way, so the question is whether paying for the build once is cheaper
  /// than paying for a scan on every search before the build finishes.
  Future<Map<String, Object?>> _measureBuild(String arm) async {
    // The build is measured on the arm that still holds history to project:
    // the baseline copy when it exists, otherwise the profiled arm itself.
    final baseline = p.join(_out, 'arms', 'baseline.db');
    final sourceArm = File(baseline).existsSync() ? 'baseline' : arm;
    final source = p.join(_out, 'arms', '$sourceArm.db');
    if (!File(source).existsSync()) {
      throw const BenchSafetyException('arm is not materialised');
    }
    final scratch = p.join(_out, 'arms', 'build-probe.db');
    _deleteDatabaseFiles(scratch);
    _copyFile(source, scratch);
    final report = <String, Object?>{
      'source_arm': sourceArm,
      'wall_ms': -1,
      'sessions_rebuilt': -1,
    };
    try {
      final state = AgentStateDatabase.externalFile(scratch);
      try {
        final pending = _projectionPending(state.db);
        final backfill = SearchProjectionBackfill(state);
        final watch = Stopwatch()..start();
        await backfill.runToCompletion();
        watch.stop();
        report
          ..['wall_ms'] = watch.elapsedMicroseconds / 1000
          ..['sessions_rebuilt'] = backfill.rebuiltSessions
          ..['sessions_pending_before'] = pending
          ..['projection_pending_after'] = _projectionPending(state.db);
      } finally {
        state.dispose();
      }
      final database = _readOnly(scratch);
      try {
        _registerNormalizer(database);
        final engine = SessionSearchQueryEngine(database);
        engine.search(SessionSearchRequest(query: 'a', limit: 20));
        final watch = Stopwatch()..start();
        engine.search(SessionSearchRequest(query: 'a', limit: 20));
        watch.stop();
        report['search_after_build_ms'] = watch.elapsedMicroseconds / 1000;
      } finally {
        database.dispose();
      }
    } finally {
      _deleteDatabaseFiles(scratch);
    }
    return report;
  }

  Database _readOnly(String path) {
    final database = openStaticDatabase(path);
    database.execute('PRAGMA busy_timeout = 5000');
    database.execute('PRAGMA query_only = ON');
    return database;
  }

  static Map<String, int> _phaseSnapshot(SearchPhaseTimings timings) => {
    'projection': timings.projectionMicros,
    'session_scan': timings.sessionScanMicros,
    'message_read': timings.messageReadMicros,
    'reduce': timings.reduceMicros,
    'merge': timings.mergeMicros,
    'incomplete_sessions': timings.incompleteSessions,
    'messages_read': timings.messagesRead,
    'candidate_rows': timings.candidateRows,
  };

  static Map<String, Object?> _phaseDelta(
    Map<String, int> before,
    SearchPhaseTimings timings, {
    required int repeats,
  }) {
    final after = _phaseSnapshot(timings);
    double ms(String key) =>
        (after[key]! - before[key]!) / 1000 / repeats;
    int count(String key) => (after[key]! - before[key]!) ~/ repeats;
    return {
      'projection_ms': ms('projection'),
      'session_scan_ms': ms('session_scan'),
      'message_read_ms': ms('message_read'),
      'reduce_ms': ms('reduce'),
      'merge_ms': ms('merge'),
      'incomplete_sessions': count('incomplete_sessions'),
      'messages_read': count('messages_read'),
      'candidate_rows': count('candidate_rows'),
    };
  }

  /// Measures the shipped prewarm on a scratch copy with the production storage
  /// functions, and reports the numbers chunk size is actually chosen from.
  ///
  /// A session count is not a work bound, so this reports per-transaction wall
  /// time: mean, max, and the transaction count, next to the concurrent
  /// short-read and short-write latency observed while the build runs. A build that
  /// is fast in total but has one multi-second transaction is a pump stall, and
  /// only the max shows it.
  Future<Map<String, Object?>> prewarm({
    String arm = 'baseline',
    int sliceMessages = 200,
  }) async {
    final baseline = p.join(_out, 'arms', '$arm.db');
    if (!File(baseline).existsSync()) {
      throw const BenchSafetyException('arm is not materialised');
    }
    final scratch = p.join(_out, 'arms', 'prewarm-probe.db');
    _deleteDatabaseFiles(scratch);
    _copyFile(baseline, scratch);
    try {
      final state = AgentStateDatabase.externalFile(scratch);
      try {
        final pendingBefore = _projectionPending(state.db);
        final sessionsTotal = _count(state.db, 'sessions');
        final messages = _count(state.db, 'messages');
        final probe = _prewarmProbe(scratch);
        final backfill = SearchProjectionBackfill(
          state,
          sliceMessages: sliceMessages,
        );
        final watch = Stopwatch()..start();
        await backfill.runToCompletion();
        watch.stop();
        final samples = await probe.stop();
        return {
          'arm': arm,
          'slice_messages': sliceMessages,
          'sessions_total': sessionsTotal,
          'sessions_pending_before': pendingBefore,
          'sessions_rebuilt': backfill.rebuiltSessions,
          'messages': messages,
          'build_ms': watch.elapsedMicroseconds / 1000,
          'transactions': backfill.slices,
          'transaction_ms_mean': backfill.meanSliceMicros / 1000,
          'transaction_ms_max': backfill.maxSliceMicros / 1000,
          'control_read_ms_median': _median(samples.reads),
          'control_read_ms_max': samples.reads.isEmpty
              ? -1
              : samples.reads.reduce(max),
          'control_write_ms_median': _median(samples.writes),
          'control_write_ms_max': samples.writes.isEmpty
              ? -1
              : samples.writes.reduce(max),
          'projection_pending_after': _projectionPending(state.db),
        };
      } finally {
        state.dispose();
      }
    } finally {
      _deleteDatabaseFiles(scratch);
    }
  }

  static double _median(List<double> values) {
    if (values.isEmpty) return -1;
    final sorted = [...values]..sort();
    final middle = sorted.length ~/ 2;
    return sorted.length.isOdd
        ? sorted[middle]
        : (sorted[middle - 1] + sorted[middle]) / 2;
  }

  /// Short reads and short writes against the same file while the build runs.
  ///
  /// Both are deliberately tiny and indexed: the question is not throughput, it is
  /// whether a caller waits behind a build transaction.
  _PrewarmProbe _prewarmProbe(String databasePath) {
    final database = sqlite3.open(databasePath);
    final reads = <double>[];
    final writes = <double>[];
    database.execute(
      'CREATE TABLE IF NOT EXISTS bench_probe (id INTEGER PRIMARY KEY, v TEXT)',
    );
    var counter = 0;
    final timer = Timer.periodic(const Duration(milliseconds: 5), (_) {
      final readWatch = Stopwatch()..start();
      database.select('SELECT session_id FROM sessions LIMIT 1');
      readWatch.stop();
      reads.add(readWatch.elapsedMicroseconds / 1000);
      final writeWatch = Stopwatch()..start();
      database.execute(
        'INSERT OR REPLACE INTO bench_probe (id, v) VALUES (1, ?)',
        ['${counter++}'],
      );
      writeWatch.stop();
      writes.add(writeWatch.elapsedMicroseconds / 1000);
    });
    return _PrewarmProbe(timer, database, reads, writes);
  }

  // ── statement selection ───────────────────────────────────────────────────

  List<Map<String, Object?>> _execute(
    Database database,
    String arm,
    SessionSearchRequest request,
  ) {
    final engine = SessionSearchQueryEngine(database);
    if (arm == 'candidate') {
      return engine.selectRows(request);
    }
    final cursorClause = request.cursor == null
        ? ''
        : '''
          WHERE match_rank > ?
             OR (match_rank = ? AND order_at < ?)
             OR (match_rank = ? AND order_at = ? AND session_id < ?)
          ''';
    final params = <Object?>[
      request.query,
      request.query,
      request.query,
      request.query,
    ];
    if (request.cursor != null) {
      final cursor = _decodeCursor(request.cursor!, request.fingerprint);
      params.addAll([
        cursor.rank,
        cursor.rank,
        cursor.orderAt,
        cursor.rank,
        cursor.orderAt,
        cursor.sessionId,
      ]);
    }
    params.add(request.limit + 1);
    return database
        .select(_legacyStatement(cursorClause), params)
        .map((row) => row.cast<String, Object?>())
        .toList(growable: false);
  }

  /// The pinned-commit read path, unmodified, as recorded at the study commit.
  String _legacyStatement(String cursorClause) =>
      '''
      WITH base_messages AS (
        SELECT m.id, m.session_id,
               json_extract(m.data, '\$.role') AS role,
               json_extract(m.data, '\$.content') AS content,
               json_extract(m.data, '\$.thought') AS thought,
               json_extract(m.data, '\$.reasoning') AS reasoning,
               COALESCE(json_array_length(json_extract(m.data, '\$.toolCalls')), 0) AS tool_count,
               CASE WHEN ${TerminalAssistantClassifier.sqlIsTerminal('m')}
                 THEN 1 ELSE 0 END AS is_terminal
        FROM messages m
        WHERE (m.history_status = 'active' OR m.history_status IS NULL)
          AND COALESCE(json_extract(m.data, '\$.metadata.superseded_by_steer'), 0) != 1
      ),
      visible_texts AS (
        SELECT id, session_id, content, 'user_message' AS anchor_kind,
               0 AS anchor_ordinal, 1 AS candidate_priority
        FROM base_messages
        WHERE role = 'user' AND NULLIF(TRIM(content), '') IS NOT NULL
        UNION ALL
        SELECT id, session_id, content, 'final_answer', 0, 0
        FROM base_messages
        WHERE role = 'assistant' AND tool_count = 0 AND is_terminal = 1
          AND NULLIF(TRIM(content), '') IS NOT NULL
        UNION ALL
        SELECT id, session_id, thought, 'thought', 0, 2
        FROM base_messages
        WHERE role = 'assistant' AND tool_count = 0
          AND NULLIF(TRIM(thought), '') IS NOT NULL
          AND (NULLIF(TRIM(reasoning), '') IS NULL OR thought != reasoning)
        UNION ALL
        SELECT id, session_id, content, 'thought',
               CASE
                 WHEN NULLIF(TRIM(thought), '') IS NOT NULL
                      AND (NULLIF(TRIM(reasoning), '') IS NULL OR thought != reasoning)
                 THEN 1 ELSE 0
               END,
               3
        FROM base_messages
        WHERE role = 'assistant' AND tool_count = 0 AND is_terminal = 0
          AND NULLIF(TRIM(content), '') IS NOT NULL
          AND (NULLIF(TRIM(reasoning), '') IS NULL OR content != reasoning)
          AND (NULLIF(TRIM(thought), '') IS NULL OR content != thought)
        UNION ALL
        SELECT id, session_id,
               CASE WHEN NULLIF(TRIM(thought), '') IS NOT NULL THEN thought ELSE content END,
               'thought', 0, 2
        FROM base_messages
        WHERE role = 'assistant' AND tool_count > 0
          AND COALESCE(NULLIF(TRIM(thought), ''), NULLIF(TRIM(content), '')) IS NOT NULL
          AND (
            NULLIF(TRIM(reasoning), '') IS NULL
            OR COALESCE(NULLIF(TRIM(thought), ''), NULLIF(TRIM(content), '')) != reasoning
          )
      ),
      eligible_matches AS (
        SELECT *, ROW_NUMBER() OVER (
          PARTITION BY session_id
          ORDER BY id DESC, candidate_priority ASC
        ) AS match_order
        FROM visible_texts
        WHERE instr(sanad_search_normalize(content), ?) > 0
      ),
      latest_match AS (
        SELECT * FROM eligible_matches WHERE match_order = 1
      ),
      ranked AS (
        SELECT s.*,
               COALESCE(s.last_user_message_at, s.created_at) AS order_at,
               lm.id AS match_row_id,
               lm.anchor_kind AS match_anchor_kind,
               lm.anchor_ordinal AS match_anchor_ordinal,
               CASE
                 WHEN instr(sanad_search_normalize(COALESCE(s.title, '')), ?) > 0
                      AND lm.id IS NOT NULL THEN 0
                 WHEN instr(sanad_search_normalize(COALESCE(s.title, '')), ?) > 0 THEN 1
                 ELSE 2
               END AS match_rank
        FROM sessions s
        LEFT JOIN latest_match lm ON lm.session_id = s.session_id
        WHERE instr(sanad_search_normalize(COALESCE(s.title, '')), ?) > 0
           OR lm.id IS NOT NULL
      )
      SELECT * FROM ranked
      $cursorClause
      ORDER BY match_rank ASC, order_at DESC, session_id DESC
      LIMIT ?
      ''';

  ({int rank, String orderAt, String sessionId}) _decodeCursor(
    String cursor,
    String fingerprint,
  ) {
    final decoded = jsonDecode(utf8.decode(base64Url.decode(cursor)));
    if (decoded is! Map ||
        decoded['v'] != 1 ||
        decoded['q'] != fingerprint ||
        decoded['r'] is! int ||
        decoded['t'] is! String ||
        decoded['s'] is! String) {
      throw const BenchSafetyException('invalid cursor');
    }
    return (
      rank: decoded['r'] as int,
      orderAt: decoded['t'] as String,
      sessionId: decoded['s'] as String,
    );
  }

  Iterable<String> _rowTuples(List<Map<String, Object?>> rows) => [
    for (final row in rows)
      '${row['match_rank']}|${row['session_id']}|'
          '${row['match_row_id']}|${row['match_anchor_kind']}|'
          '${row['match_anchor_ordinal']}',
  ];

  List<String> _pageWalkTuples(
    Database database,
    String arm,
    SessionSearchRequest firstPage,
  ) {
    final tuples = <String>[];
    String? cursor;
    for (var page = 0; page < 3; page++) {
      final request = SessionSearchRequest(
        query: firstPage.query,
        limit: firstPage.limit,
        cursor: cursor,
      );
      final rows = _execute(database, arm, request);
      tuples.addAll(_rowTuples(rows.take(firstPage.limit).toList()));
      final hasMore = rows.length > firstPage.limit;
      if (!hasMore) break;
      cursor = _cursorFor(request, rows);
      if (cursor == null) break;
    }
    return tuples;
  }

  String? _cursorFor(
    SessionSearchRequest request,
    List<Map<String, Object?>> rows,
  ) {
    if (rows.length <= request.limit) return null;
    final anchor = rows[request.limit - 1];
    return base64Url.encode(
      utf8.encode(
        jsonEncode({
          'v': 1,
          'q': request.fingerprint,
          'r': anchor['match_rank'],
          't': anchor['order_at'],
          's': anchor['session_id'],
        }),
      ),
    );
  }

  // ── write arm ─────────────────────────────────────────────────────────────

  Future<Map<String, Object?>> _writeArm(
    String arm,
    String databasePath,
    int inserts,
  ) async {
    // The write arm measures on a throwaway copy so the arm itself stays
    // pristine and a second run is comparable.
    final workPath = databasePath.replaceFirst(RegExp(r'\.db$'), '-write.db');
    _deleteDatabaseFiles(workPath);
    // A byte copy would miss whatever the migrated arm still holds in its WAL,
    // so the throwaway is made with `VACUUM INTO` from the same read path the
    // arm is read with.
    final snapshot = openStaticDatabase(databasePath);
    try {
      snapshot.execute("VACUUM INTO '${workPath.replaceAll("'", "''")}'");
    } finally {
      snapshot.dispose();
    }
    try {
      return _measureWrites(arm, workPath, inserts);
    } finally {
      _deleteDatabaseFiles(workPath);
    }
  }

  Map<String, Object?> _measureWrites(String arm, String workPath, int inserts) {
    final database = sqlite3.open(workPath);
    try {
      final sessionRows = database.select(
        'SELECT session_id FROM sessions ORDER BY session_id LIMIT 1',
      );
      if (sessionRows.isEmpty) return {'measured': false};
      final sessionId = sessionRows.first['session_id'] as String;
      if (arm == 'candidate') {
        // Put the session in the state production keeps it in — a complete
        // projection — using the shipped rebuild rather than a hand-written
        // flag. A session whose payload cannot be decoded stays incomplete,
        // which the report records.
        SqliteTransaction.joinOrRun(
          database,
          () => SearchProjectionWriter.rebuildSession(database, sessionId),
        );
      }
      final projectionState = arm == 'candidate'
          ? (SearchProjectionWriter.hasIncompleteSessions(database)
                ? 'incomplete'
                : 'complete')
          : 'not_applicable';
      final runId = DateTime.now().microsecondsSinceEpoch;
      final samples = <int>[];
      final stopwatch = Stopwatch();
      for (var index = 0; index < inserts; index++) {
        final message = Message(
          role: MessageRole.user,
          content: 'synthetic benchmark tail row $index',
          metadata: {
            'history_status': 'active',
            'message_id': 'bench-message-$runId-$index',
            'turn_id': 'bench-turn-$runId-$index',
          },
        );
        stopwatch
          ..reset()
          ..start();
        if (arm == 'candidate') {
          MessageHistoryIdentity.persist(database, sessionId, message);
        } else {
          _rawInsert(database, sessionId, message);
        }
        stopwatch.stop();
        samples.add(stopwatch.elapsedMicroseconds);
      }
      final sorted = [...samples]..sort();
      return {
        'measured': true,
        'method': arm == 'candidate'
            ? 'production_write_funnel_includes_projection'
            : 'pinned_insert_statement',
        'session_projection': projectionState,
        'samples': sorted.length,
        'p50_ms': _percentile(sorted, 0.50) / 1000,
        'p95_ms': _percentile(sorted, 0.95) / 1000,
      };
    } finally {
      database.dispose();
    }
  }

  /// Removes a database file and every journal sibling it may have created.
  static void _deleteDatabaseFiles(String path) {
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final leftover = File('$path$suffix');
      if (leftover.existsSync()) leftover.deleteSync();
    }
  }

  void _rawInsert(Database database, String sessionId, Message message) {
    final identity = MessageHistoryIdentity.read(message);
    database.execute(
      '''
      INSERT INTO messages (
        session_id, data, message_id, turn_id, history_status,
        superseded_by_turn_id, input_kind, request_id, run_id, origin_message_id
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        sessionId,
        jsonEncode(message.toJson()),
        identity.messageId,
        identity.turnId,
        identity.historyStatus,
        identity.supersededByTurnId,
        identity.inputKind,
        identity.requestId,
        identity.runId,
        identity.originMessageId,
      ],
    );
  }

  // ── concurrency arm ───────────────────────────────────────────────────────

  Future<Map<String, Object?>> _concurrencyArm(
    String databasePath,
    String arm,
    String term,
    int limit,
    int reads,
  ) async {
    final port = ReceivePort();
    final ready = Completer<SendPort>();
    final done = Completer<void>();
    final latencies = <int>[];
    port.listen((message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message is int) {
        latencies.add(message);
        return;
      }
      if (message == 'done' && !done.isCompleted) done.complete();
    });
    final isolate = await Isolate.spawn(_readerMain, {
      'db': databasePath,
      'toMain': port.sendPort,
      'reads': reads,
    });
    final worker = await ready.future;
    final database = openStaticDatabase(databasePath);
    _registerNormalizer(database);
    try {
      final request = SessionSearchRequest(query: term, limit: limit);
      for (var i = 0; i < 5; i++) {
        _execute(database, arm, request);
      }
      worker.send('start');
      _execute(database, arm, request);
      await done.future.timeout(const Duration(seconds: 30));
    } finally {
      database.dispose();
      isolate.kill(priority: Isolate.immediate);
      port.close();
    }
    final sorted = [...latencies]..sort();
    return {
      'measured': sorted.isNotEmpty,
      'reads': sorted.length,
      'p50_ms': _percentile(sorted, 0.50) / 1000,
      'p95_ms': _percentile(sorted, 0.95) / 1000,
      'gate_p95_le_200ms':
          sorted.isNotEmpty && _percentile(sorted, 0.95) / 1000 <= 200,
    };
  }

  // ── workload ──────────────────────────────────────────────────────────────

  List<String> _readTerms(String path) {
    final file = File(path);
    if (!file.existsSync()) {
      throw const BenchSafetyException('terms file does not exist');
    }
    final terms = <String>[];
    for (final line in const LineSplitter().convert(file.readAsStringSync())) {
      final term = line.trim();
      if (term.isEmpty) continue;
      final normalized = SessionSearchRequest.normalize(term);
      if (normalized.isEmpty) continue;
      terms.add(normalized);
    }
    if (terms.isEmpty) {
      throw const BenchSafetyException('terms file has no usable term');
    }
    return terms;
  }

  /// Deterministic sample drawn from the snapshot itself.
  ///
  /// The sampled terms are never printed or stored; only their digest leaves
  /// this function.
  List<String> _sampleTerms(Database database) {
    final rows = database.select('''
      SELECT json_extract(data, '\$.content') AS content
      FROM messages
      WHERE json_extract(data, '\$.role') IN ('user', 'assistant')
      ORDER BY id
      LIMIT 400
      ''');
    final candidates = <String>{};
    for (var index = 0; index < rows.length; index += 7) {
      final content = rows[index]['content'];
      if (content is! String) continue;
      for (final token in content.split(
        RegExp(r'[^\p{L}\p{N}]+', unicode: true),
      )) {
        if (token.length < 3 || token.length > 24) continue;
        candidates.add(SessionSearchRequest.normalize(token));
        if (candidates.length >= 12) break;
      }
      if (candidates.length >= 12) break;
    }
    if (candidates.isEmpty) {
      throw const BenchSafetyException(
        'snapshot yielded no sample term; supply a terms file',
      );
    }
    return candidates.toList(growable: false);
  }

  // ── helpers ───────────────────────────────────────────────────────────────

  Map<String, Object?> _readManifest() {
    final manifest = BenchSafety.readJson(_manifestPath);
    if (manifest['snapshot_sha256'] != BenchSafety.fileDigest(_snapshotPath)) {
      throw const BenchSafetyException('snapshot digest changed');
    }
    return manifest;
  }

  void _registerNormalizer(Database database) {
    database.createFunction(
      functionName: 'sanad_search_normalize',
      argumentCount: const AllowedArgumentCount(1),
      deterministic: true,
      function: (arguments) {
        final value = arguments.first;
        return value is String ? SessionSearchRequest.normalize(value) : '';
      },
    );
  }

  int _projectionPending(Database database) {
    return database.select('''
              SELECT COUNT(*) AS c FROM sessions s
              LEFT JOIN ${SearchProjectionSchema.stateTable} p
                ON p.session_id = s.session_id
              WHERE p.session_id IS NULL OR p.complete = 0
              ''').first['c']
        as int;
  }

  static int _count(Database database, String table) =>
      database.select('SELECT COUNT(*) AS c FROM $table').first['c'] as int;

  static int _pragmaInt(Database database, String name) =>
      database.select('PRAGMA $name').first.values.first as int;

  static String _pragmaText(Database database, String name) =>
      database.select('PRAGMA $name').first.values.first.toString();

  static String _schemaDigest(Database database) {
    final rows = database.select(
      "SELECT type || '|' || name || '|' || COALESCE(sql, '') AS line "
      'FROM sqlite_master ORDER BY type, name',
    );
    final lines = rows.map((row) => row['line'].toString()).toList()..sort();
    return sha256.convert(utf8.encode(lines.join('\n'))).toString();
  }


  static String _digestTuples(List<String> tuples) {
    final sorted = [...tuples]..sort();
    return sha256.convert(utf8.encode(sorted.join('\n'))).toString();
  }

  static double _percentile(List<int> sorted, double fraction) {
    if (sorted.isEmpty) return 0;
    final index = ((sorted.length - 1) * fraction).round();
    return sorted[index.clamp(0, sorted.length - 1)].toDouble();
  }

  /// Environment facts, all of them counters or fixed identifiers.
  ///
  /// No free-form string reaches the output: an OS build string or a Dart
  /// version is not content, but it also is not one of the four shapes the
  /// contract allows, and the contract is cheaper to keep than to argue about.
  static Map<String, Object?> _hostFacts() => {
    'os': Platform.operatingSystem,
    'cpus': Platform.numberOfProcessors,
  };

  static void _copyFile(String from, String to) {
    final source = File(from).openSync();
    final target = File(to).openSync(mode: FileMode.write);
    try {
      final buffer = List<int>.filled(1024 * 1024, 0);
      while (true) {
        final read = source.readIntoSync(buffer);
        if (read <= 0) break;
        target.writeFromSync(buffer, 0, read);
      }
    } finally {
      source.closeSync();
      target.closeSync();
    }
  }
}

/// Reader isolate for the concurrency arm: it runs the session-list query the
/// client polls while a search is in flight and reports each duration.
void _readerMain(Map<String, Object?> message) {
  final toMain = message['toMain'] as SendPort;
  final reads = message['reads'] as int;
  AgentStateDatabase.ensureSqliteOverride();
  final database = openStaticDatabase(message['db'] as String);
  database.execute('PRAGMA busy_timeout = 5000');
  database.execute('PRAGMA query_only = ON');
  final control = ReceivePort();
  toMain.send(control.sendPort);
  control.listen((event) {
    if (event != 'start') return;
    for (var index = 0; index < reads; index++) {
      final stopwatch = Stopwatch()..start();
      database.select(
        'SELECT session_id FROM sessions '
        'ORDER BY last_user_message_at DESC, session_id DESC LIMIT 20',
      );
      stopwatch.stop();
      toMain.send(stopwatch.elapsedMicroseconds);
    }
    toMain.send('done');
    database.dispose();
    control.close();
  });
}

/// Opens a static database copy for reading.
///
/// A WAL-mode file with no live `-wal` sibling is opened through SQLite's
/// `immutable=1` URI, which is what lets a read-only connection work on a
/// freshly copied file without creating sidecars next to it. A copy that still
/// carries a non-empty `-wal` is opened normally so no committed transaction is
/// ignored.
Database openStaticDatabase(String path) {
  final wal = File('$path-wal');
  final hasPendingWal = wal.existsSync() && wal.lengthSync() > 0;
  if (hasPendingWal) {
    return sqlite3.open(path, mode: OpenMode.readOnly);
  }
  final uri = Uri.file(
    path,
    windows: false,
  ).replace(queryParameters: {'immutable': '1'}).toString();
  return sqlite3.open(uri, mode: OpenMode.readOnly, uri: true);
}



/// One in-flight prewarm probe.
class _PrewarmProbe {
  final Timer timer;
  final Database database;
  final List<double> reads;
  final List<double> writes;

  _PrewarmProbe(this.timer, this.database, this.reads, this.writes);

  Future<({List<double> reads, List<double> writes})> stop() async {
    timer.cancel();
    database.dispose();
    return (reads: reads, writes: writes);
  }
}
