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

  /// When true, an existing results file may be replaced. Off by default so a
  /// later command can never silently overwrite evidence an earlier one wrote.
  final bool force;

  BenchRunner({
    required this.repositoryRoot,
    required this.outputDirectory,
    this.force = false,
  });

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
    BenchSafety.writeJson(_manifestPath, manifest, overwrite: force);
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
  ///
  /// `baseline` is the pinned pre-479 read path, `candidate` is the shipped read
  /// path on a fully projected copy, and `partial` is a copy the backfill has
  /// applied exactly one chunk to. The partial arm exists so the first-run
  /// evidence has its own database and its own metrics file: measuring it must
  /// never overwrite the completed candidate arm or its evidence.
  Future<Map<String, Object?>> arm({
    required String arm,
    bool midBackfill = false,
    int backfillChunkSize = SearchProjectionBackfill.defaultChunkSize,
  }) async {
    if (arm == 'candidate' && midBackfill) {
      throw const BenchSafetyException(
        'use --arm partial for the mid-backfill arm; measuring it must not '
        'replace the completed candidate arm',
      );
    }
    final manifest = _readManifest();
    final armDirectory = Directory(p.join(_out, 'arms'));
    if (!armDirectory.existsSync()) armDirectory.createSync(recursive: true);
    final target = p.join(armDirectory.path, '$arm.db');
    if (File(target).existsSync() && !force) {
      throw const BenchSafetyException(
        'arm already exists; pass --force to rebuild it',
      );
    }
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
    if (arm == 'candidate' || arm == 'partial') {
      final state = AgentStateDatabase.externalFile(target);
      try {
        final pendingBefore = _projectionPending(state.db);
        final totalSessions = _count(state.db, 'sessions');
        final backfill = SearchProjectionBackfill(
          state,
          chunkSize: backfillChunkSize,
        );
        if (arm == 'partial') {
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
    BenchSafety.writeJson(
      p.join(armDirectory.path, '$arm.json'),
      report,
      overwrite: force,
    );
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
    int concurrencyReads = 0,
  }) async {
    final manifest = _readManifest();
    final databasePath = p.join(_out, 'arms', '$arm.db');
    if (!File(databasePath).existsSync()) {
      throw const BenchSafetyException('arm is not materialised');
    }
    if (repeat < 1) {
      throw const BenchSafetyException('--repeat must be at least 1');
    }
    if (warmup < 0) {
      throw const BenchSafetyException('--warmup must not be negative');
    }
    // Evidence is measured against the operator's declared workload. Sampling
    // terms out of the database would hash user-derived tokens into the
    // workload digest and make two runs incomparable for reasons nobody wrote
    // down, so the term file is required.
    final workload = _requireTerms(termsPath);
    final database = openStaticDatabase(databasePath);
    database.execute('PRAGMA busy_timeout = 5000');
    database.execute('PRAGMA query_only = ON');
    _registerNormalizer(database);
    final workloadDigest = BenchSafety.digestTupleStream(workload);
    final queries = <String, Object?>{};
    final samples = <int>[];
    final hitTuples = <String>[];
    final pageTuples = <String>[];
    var coldMs = 0.0;
    var hits = 0;
    var errors = 0;
    final pendingSamples = <int>[];
    var shippedRowTerms = 0;
    var pinnedRowTerms = 0;
    try {
      for (var index = 0; index < workload.length; index++) {
        final term = workload[index];
        final request = SessionSearchRequest(query: term, limit: limit);
        // Cold is the first execution on this freshly opened connection, before
        // any warmup: the fourth execution after three warmups measures the warm
        // path and is never reported as a cold start.
        if (index == 0) {
          final coldWatch = Stopwatch()..start();
          _execute(database, arm, request);
          coldWatch.stop();
          coldMs = coldWatch.elapsedMicroseconds / 1000;
        }
        for (var i = 0; i < warmup; i++) {
          _execute(database, arm, request);
        }
        final querySamples = <int>[];
        var queryHits = 0;
        _BenchRead? last;
        final stopwatch = Stopwatch();
        for (var i = 0; i < repeat; i++) {
          stopwatch
            ..reset()
            ..start();
          last = _read(database, arm, request);
          stopwatch.stop();
          querySamples.add(stopwatch.elapsedMicroseconds);
          samples.add(stopwatch.elapsedMicroseconds);
          queryHits = last.rows.length;
          final pending = last.pendingSessions;
          if (pending != null) pendingSamples.add(pending);
        }
        hits += queryHits;
        // One ordered tuple stream per term, from the last measured execution.
        // Repeating it per sample would duplicate identical lines and say
        // nothing new.
        final measured = last!;
        hitTuples.addAll(_hitTuples(measured));
        // Aggregate proof that the term was answered by the arm's own row
        // shape. A no-match term contributes to neither counter.
        if (measured.shippedRows == true) shippedRowTerms++;
        if (measured.shippedRows == false) pinnedRowTerms++;
        // The walk uses the measured page size, capped at five so a large page
        // still exercises pagination instead of collapsing into one page.
        pageTuples.addAll(
          _pageWalkTuples(
            database,
            arm,
            SessionSearchRequest(query: term, limit: limit < 5 ? limit : 5),
          ),
        );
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
      'schema_version': 3,
      'arm': arm,
      'read_path': arm == 'baseline' ? 'pinned' : 'shipped',
      'shipped_row_terms': shippedRowTerms,
      'pinned_row_terms': pinnedRowTerms,
      if (pendingSamples.isNotEmpty) ...{
        'pending_sessions_min': pendingSamples.reduce(min),
        'pending_sessions_max': pendingSamples.reduce(max),
      },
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
      'hit_digest': BenchSafety.digestTupleStream(hitTuples),
      'page_digest': BenchSafety.digestTupleStream(pageTuples),
      'errors': errors,
      'host': _hostFacts(),
    };
    database.dispose();
    if (concurrencyReads > 0) {
      metrics['concurrency'] = await _concurrencyArm(
        databasePath,
        arm,
        workload.isEmpty ? 'a' : workload.first,
        limit,
        concurrencyReads,
      );
    }
    BenchSafety.writeJson(
      p.join(_out, 'metrics-$arm.json'),
      metrics,
      overwrite: force,
    );
    return metrics;
  }

  // ── compare ───────────────────────────────────────────────────────────────

  /// Reads the arms' metrics files and decides the verdict this tool can decide.
  ///
  /// Nothing is decided from a document that is not the same experiment as its
  /// counterpart: snapshot, workload, limits, repeats, and warmups must match
  /// exactly, and a run that recorded an error is rejected instead of scored.
  ///
  /// `gates` reports `true`, `false`, or `not_measured`. `gate_source` says who
  /// owns each gate: `tool` gates are decided here, `operator` gates need a live
  /// capability probe this tool cannot run, and `passed` is true only when every
  /// tool gate is true, no gate is `not_measured`, and no composition mismatch or
  /// recorded error exists. An operator gate is never folded into `passed`.
  Map<String, Object?> compare() {
    final baseline = _readMetrics('baseline');
    final candidate = _readMetrics('candidate');
    final partial = File(p.join(_out, 'metrics-partial.json')).existsSync()
        ? _readMetrics('partial')
        : null;

    // 1. Same experiment, or nothing else matters.
    final mismatched = <String>[
      for (final key in const [
        'schema_version',
        'snapshot_sha256',
        'workload_sha256',
        'workload_terms',
        'limit',
        'repeat',
        'warmup',
        'sqlite_version',
        'page_size',
        'journal_mode',
      ])
        if (baseline[key] != candidate[key]) key,
      if (partial != null)
        for (final key in const [
          'snapshot_sha256',
          'workload_sha256',
          'workload_terms',
          'limit',
        ])
          if (baseline[key] != partial[key]) 'partial:$key',
    ];

    // 2. A run that errored is rejected, never scored.
    int errorsOf(Map<String, Object?> metrics) =>
        (metrics['errors'] as num?)?.toInt() ?? 0;
    final errors = <String, Object?>{
      'baseline': errorsOf(baseline),
      'candidate': errorsOf(candidate),
      if (partial != null) 'partial': errorsOf(partial),
    };
    final errored = errors.values.any((value) => (value as int) > 0);

    double number(Map<String, Object?> metrics, String key, String field) =>
        ((metrics[key] as Map)[field] as num).toDouble();
    final baselineP95 = number(baseline, 'wall_ms', 'p95');
    final candidateP95 = number(candidate, 'wall_ms', 'p95');
    final candidateP99 = number(candidate, 'wall_ms', 'p99');
    final candidateCold = (candidate['cold_ms'] as num).toDouble();
    final improvement = candidateP95 == 0
        ? double.infinity
        : baselineP95 / candidateP95;

    final hitParity = baseline['hit_digest'] == candidate['hit_digest'];
    final pageParity = baseline['page_digest'] == candidate['page_digest'];

    // 2b. The arms must have *run* the paths they claim. Without this, a
    //     "partial" measurement that silently executed the pinned statement
    //     would compare the pinned statement with itself and gates 4, 5, 8, and
    //     8b would all be vacuous. The witnesses are aggregate only: the
    //     engine's unprojected-session count and the shape of the returned rows.
    int? intOf(Map<String, Object?> doc, String key) =>
        (doc[key] as num?)?.toInt();
    final candidatePendingMax = intOf(candidate, 'pending_sessions_max');
    final candidateWitness =
        baseline['read_path'] == 'pinned' &&
        candidate['read_path'] == 'shipped' &&
        candidatePendingMax == 0 &&
        (intOf(candidate, 'pinned_row_terms') ?? -1) == 0 &&
        (intOf(candidate, 'shipped_row_terms') ?? 0) > 0;

    // 3. Write cost: the standalone `write` measurement on both arms, at most
    //    10 % worse than the pinned pre-479 funnel. An embedded `write` block
    //    left by metrics schema 3 is never read: it compared a bare INSERT on a
    //    rollback-journal `VACUUM INTO` copy against the full funnel, so its
    //    timings are not the same experiment and cannot pass here.
    final writeBaseline = _readWrite('baseline');
    final writeCandidate = _readWrite('candidate');
    final writeReasons = <String>{};
    bool? writeGate;
    double? writeRegression;
    double? writeBaselineP95;
    double? writeCandidateP95;
    double? writeDelta;
    Map<String, Object?>? writeStorage;
    Map<String, Object?> sub(Map<String, Object?> doc, String key) =>
        (doc[key] as Map?)?.cast<String, Object?>() ?? const {};
    if (writeBaseline == null || writeCandidate == null) {
      writeReasons.add('write_artifacts_missing');
    } else {
      for (final artifact in [writeBaseline, writeCandidate]) {
        if (intOf(artifact, 'write_schema_version') != 1) {
          writeReasons.add('write_schema_unsupported');
        }
        if (artifact['measured'] != true) {
          writeReasons.add('write_not_measured');
        }
        if (intOf(artifact, 'errors') != 0) {
          writeReasons.add('write_errors');
        }
      }
      if (writeBaseline['snapshot_sha256'] != baseline['snapshot_sha256'] ||
          writeCandidate['snapshot_sha256'] != candidate['snapshot_sha256'] ||
          writeBaseline['snapshot_sha256'] != writeCandidate['snapshot_sha256']) {
        writeReasons.add('snapshot_mismatch');
      }
      if (writeBaseline['history_digest'] != writeCandidate['history_digest']) {
        writeReasons.add('history_mismatch');
      }
      final baselineTarget = sub(writeBaseline, 'target');
      final candidateTarget = sub(writeCandidate, 'target');
      if (baselineTarget['digest'] == null ||
          baselineTarget['digest'] != candidateTarget['digest'] ||
          baselineTarget['messages_before'] !=
              candidateTarget['messages_before'] ||
          baselineTarget['active_before'] != candidateTarget['active_before']) {
        writeReasons.add('target_mismatch');
      }
      final baselineWorkload = sub(writeBaseline, 'workload');
      final candidateWorkload = sub(writeCandidate, 'workload');
      for (final key in const [
        'digest',
        'role_pattern',
        'messages',
        'warmup',
        'payload_bytes_min',
        'payload_bytes_max',
      ]) {
        if (baselineWorkload[key] == null ||
            baselineWorkload[key] != candidateWorkload[key]) {
          writeReasons.add('workload_mismatch');
          break;
        }
      }
      final baselineStorage = sub(writeBaseline, 'storage');
      final candidateStorage = sub(writeCandidate, 'storage');
      writeStorage = candidateStorage;
      for (final key in const [
        'journal_mode',
        'foreign_keys',
        'busy_timeout_ms',
        'synchronous',
        'page_size',
        'sqlite_version',
      ]) {
        if (baselineStorage[key] == null ||
            baselineStorage[key] != candidateStorage[key]) {
          writeReasons.add('storage_mismatch');
          break;
        }
      }
      // Comparable only on the storage production actually uses.
      if (candidateStorage['journal_mode'] != 'wal' ||
          intOf(candidateStorage, 'foreign_keys') != 1 ||
          intOf(candidateStorage, 'busy_timeout_ms') != 5000) {
        writeReasons.add('storage_mismatch');
      }
      if (writeCandidate['candidate_state'] != 'complete') {
        writeReasons.add('candidate_not_projected');
      }
      if (writeReasons.isEmpty) {
        writeBaselineP95 = (writeBaseline['p95_ms'] as num).toDouble();
        writeCandidateP95 = (writeCandidate['p95_ms'] as num).toDouble();
        writeDelta = writeCandidateP95 - writeBaselineP95;
        writeRegression = writeBaselineP95 == 0
            ? 0
            : writeDelta / writeBaselineP95;
        writeGate = writeCandidateP95 <= writeBaselineP95 * 1.10;
      }
    }

    // 4. Concurrency: measured by the same run that searched.
    final concurrency = candidate['concurrency'];
    final concurrencyGate = concurrency is Map
        ? concurrency['gate_p95_le_200ms'] == true
        : null;

    // 5. The first-run (partial) arm: exact answers, both populations, and no
    //    more expensive than the baseline on the same copy.
    final partialArm = File(p.join(_out, 'arms', 'partial.json')).existsSync()
        ? BenchSafety.readJson(p.join(_out, 'arms', 'partial.json'))
        : null;
    bool? partialExact;
    bool? partialMix;
    bool? partialCost;
    int? partialPendingAfter;
    int? partialSessionsTotal;
    if (partial != null && partialArm != null) {
      partialExact =
          partial['hit_digest'] == baseline['hit_digest'] &&
          partial['page_digest'] == baseline['page_digest'];
      partialPendingAfter = (partialArm['projection_pending_after'] as num?)
          ?.toInt();
      partialSessionsTotal = (partialArm['projection_sessions_total'] as num?)
          ?.toInt();
      partialMix =
          partialPendingAfter != null &&
          partialSessionsTotal != null &&
          partialPendingAfter > 0 &&
          partialPendingAfter < partialSessionsTotal;
      partialCost = number(partial, 'wall_ms', 'p95') <= baselineP95;
    }
    int? partialPendingMin;
    int? partialPendingMax;
    bool partialWitness = false;
    if (partial != null) {
      partialPendingMin = intOf(partial, 'pending_sessions_min');
      partialPendingMax = intOf(partial, 'pending_sessions_max');
      partialWitness =
          partial['read_path'] == 'shipped' &&
          partialPendingMin != null &&
          partialPendingMin > 0 &&
          partialPendingMin == partialPendingMax &&
          partialPendingMin == partialPendingAfter &&
          (intOf(partial, 'pinned_row_terms') ?? -1) == 0 &&
          (intOf(partial, 'shipped_row_terms') ?? 0) > 0;
    }
    bool? partialPerTermHits;
    if (partial != null) {
      final before = baseline['queries'];
      final after = partial['queries'];
      partialPerTermHits = before is Map && after is Map && before.isNotEmpty;
      if (partialPerTermHits) {
        for (final key in before.keys) {
          final left = before[key];
          final right = after[key];
          if (left is! Map || right is! Map || left['hits'] != right['hits']) {
            partialPerTermHits = false;
            break;
          }
        }
      }
    }

    // 6. Gate table. A gate is null when the measurement it needs was not
    //    requested; null is reported as `not_measured`, never as a pass.
    final gates = <String, Object?>{
      'g1_candidate_p95_le_1s': candidateP95 <= 1000,
      'g1b_candidate_p99_le_3s': candidateP99 <= 3000,
      'g2_improvement_ge_10x': improvement >= 10,
      'g3_cold_le_3s': candidateCold <= 3000,
      'g4_semantics_exact': hitParity && !errored && candidateWitness,
      'g5_pagination_exact': pageParity && !errored && candidateWitness,
      'g6_concurrency_p95_le_200ms': concurrencyGate,
      'g7_write_regression_le_10pct': writeGate,
      'g8_partial_arm_exact_and_affordable':
          partial == null || partialArm == null
          ? null
          : (partialExact == true &&
                partialMix == true &&
                partialCost == true &&
                partialWitness),
      'g8b_partial_arm_per_term_hits': partial == null
          ? null
          : (partialPerTermHits == true && partialWitness),
      'g9_index_capability_fallback': 'operator',
    };
    const gateSource = <String, String>{
      'g1_candidate_p95_le_1s': 'tool',
      'g1b_candidate_p99_le_3s': 'tool',
      'g2_improvement_ge_10x': 'tool',
      'g3_cold_le_3s': 'tool',
      'g4_semantics_exact': 'tool',
      'g5_pagination_exact': 'tool',
      'g6_concurrency_p95_le_200ms': 'tool',
      'g7_write_regression_le_10pct': 'tool',
      'g8_partial_arm_exact_and_affordable': 'tool',
      'g8b_partial_arm_per_term_hits': 'tool',
      'g9_index_capability_fallback': 'operator',
    };
    final toolGates = <String, Object?>{
      for (final entry in gates.entries)
        if (gateSource[entry.key] == 'tool') entry.key: entry.value,
    };
    final unmeasured = <String>[
      for (final entry in toolGates.entries)
        if (entry.value == null) entry.key,
    ];
    final failed = <String>[
      for (final entry in toolGates.entries)
        if (entry.value == false) entry.key,
    ];
    final passed =
        mismatched.isEmpty &&
        !errored &&
        unmeasured.isEmpty &&
        failed.isEmpty;
    final note = mismatched.isNotEmpty
        ? 'the arms do not describe the same experiment; no verdict'
        : errored
        ? 'a run recorded an error and is rejected; no verdict'
        : failed.isNotEmpty
        ? 'tool gates failed; see failed_gates'
        : unmeasured.isNotEmpty
        ? 'tool gates not measured; see unmeasured_gates'
        : 'all tool gates pass; g9 remains an operator check';
    final verdict = <String, Object?>{
      'schema_version': 3,
      'snapshot_sha256': baseline['snapshot_sha256'],
      'workload_sha256': baseline['workload_sha256'],
      'workload_terms': baseline['workload_terms'],
      'baseline_p95_ms': baselineP95,
      'candidate_p95_ms': candidateP95,
      'candidate_p99_ms': candidateP99,
      'candidate_cold_ms': candidateCold,
      'improvement_x': improvement,
      'hit_digest_equal': hitParity,
      'page_digest_equal': pageParity,
      'errors': errors,
      'composition_mismatches': mismatched,
      'write_regression_fraction': writeRegression,
      'write_evidence': {
        'comparator': 'pinned_pre_479_persist',
        'comparable': writeGate != null,
        'reasons': writeReasons.toList(growable: false),
        'storage': writeStorage,
        'baseline_p95_ms': writeBaselineP95,
        'candidate_p95_ms': writeCandidateP95,
        'delta_ms': writeDelta,
        'gate_limit_fraction': 0.10,
        'delta_relative_to_candidate_search_p95':
            writeDelta == null || candidateP95 == 0
            ? null
            : writeDelta / candidateP95,
      },
      'candidate_read_path': candidate['read_path'],
      'candidate_pending_sessions_max': candidatePendingMax,
      'partial_read_path': partial?['read_path'],
      'partial_pending_min': partialPendingMin,
      'partial_pending_max': partialPendingMax,
      'partial_pending_after': partialPendingAfter,
      'partial_sessions_total': partialSessionsTotal,
      'partial_shipped_row_terms': partial == null
          ? null
          : intOf(partial, 'shipped_row_terms'),
      'partial_pinned_row_terms': partial == null
          ? null
          : intOf(partial, 'pinned_row_terms'),
      'gates': gates,
      'gate_source': gateSource,
      'failed_gates': failed,
      'unmeasured_gates': unmeasured,
      'passed': passed,
      'note': note,
    };
    BenchSafety.writeJson(
      p.join(_out, 'compare.json'),
      verdict,
      overwrite: force,
    );
    return verdict;
  }

  Map<String, Object?> _readMetrics(String arm) {
    final path = p.join(_out, 'metrics-$arm.json');
    if (!File(path).existsSync()) {
      throw BenchSafetyException('metrics for the $arm arm are missing');
    }
    return BenchSafety.readJson(path);
  }

  /// The standalone write artifact, or null when that arm was never measured.
  ///
  /// Absence is not an error: gate 7 then reports `not_measured`, which is never
  /// a pass.
  Map<String, Object?>? _readWrite(String arm) {
    final path = p.join(_out, 'write-$arm.json');
    return File(path).existsSync() ? BenchSafety.readJson(path) : null;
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
    final workload = _requireTerms(termsPath);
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
    BenchSafety.writeJson(
      p.join(_out, 'profile-$arm.json'),
      report,
      overwrite: force,
    );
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

  /// Reads one page through the arm's *own* path.
  ///
  /// Only `baseline` runs the pinned pre-479 statement. Every arm that is
  /// supposed to exercise the shipped read path — `candidate` and `partial` —
  /// must go through `SessionSearchQueryEngine`, or a "partial" measurement would
  /// compare the pinned statement with itself and gate 8 would be vacuous.
  List<Map<String, Object?>> _execute(
    Database database,
    String arm,
    SessionSearchRequest request,
  ) => _executeWith(database, SessionSearchQueryEngine(database), arm, request);

  List<Map<String, Object?>> _executeWith(
    Database database,
    SessionSearchQueryEngine engine,
    String arm,
    SessionSearchRequest request,
  ) {
    if (arm != 'baseline') {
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
               lm.content AS match_content,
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

  /// One read through the arm's real path: rows, the snippet source every row
  /// would snippet from, and the shipped result (hits, `has_more`, cursor).
  ///
  /// Both arms go through this, so a digest line describes exactly what a client
  /// would have received: rank and order, the matched row and anchor, the field
  /// the snippet is taken from, the snippet itself, the page, and the cursor.
  _BenchRead _read(
    Database database,
    String arm,
    SessionSearchRequest request,
  ) {
    final engine = SessionSearchQueryEngine(database);
    final rows = _executeWith(database, engine, arm, request);
    final pinned = arm == 'baseline';
    final sources = pinned
        ? <String?>[for (final row in rows) row['match_content'] as String?]
        : engine.snippetSources(rows);
    return _BenchRead(
      rows: rows,
      sources: sources,
      result: SessionSearchQueryEngine.buildResult(
        rows: rows,
        snippets: sources,
        request: request,
      ),
      // Aggregate witnesses that this read really took the arm's own path:
      // the unprojected-session count only exists on the shipped engine, and a
      // shipped row carries `match_source_field` where a pinned row carries
      // `match_content`. Both are counts/booleans, never content.
      pendingSessions: pinned ? null : engine.lastPendingSessions,
      shippedRows: rows.isEmpty
          ? null
          : rows.first.containsKey('match_source_field'),
    );
  }

  /// Ordered identity of one page: every field a client can observe, in order.
  ///
  /// Snippet and source enter as digests, so the tuple stream stays content-free
  /// even in memory while still being sensitive to a changed snippet window or a
  /// different source field.
  Iterable<String> _hitTuples(_BenchRead read) sync* {
    for (var index = 0; index < read.result.hits.length; index++) {
      final row = read.rows[index];
      final hit = read.result.hits[index];
      yield 'i$index|rank=${row['match_rank']}'
          '|order=${row['order_at']}'
          '|session=${row['session_id']}'
          '|row=${row['match_row_id']}'
          '|kind=${row['match_anchor_kind']}'
          '|ordinal=${row['match_anchor_ordinal']}'
          '|source=${_digestOrNull(read.sources[index])}'
          '|snippet=${_digestOrNull(hit.snippet)}'
          '|anchor=${_digestOrNull(hit.anchorEventId)}';
    }
  }

  /// Walks up to three pages exactly as a client does and keeps the page
  /// boundaries and every cursor in the stream, so a reordered or re-sliced page
  /// is a different digest even when the set of rows is unchanged.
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
      final read = _read(database, arm, request);
      tuples.add(
        'page=$page|hits=${read.result.hits.length}'
        '|has_more=${read.result.hasMore ? 1 : 0}',
      );
      tuples.addAll(_hitTuples(read));
      final next = read.result.nextCursor;
      tuples.add('page=$page|cursor=${_digestOrNull(next)}');
      if (next == null) break;
      cursor = next;
    }
    return tuples;
  }

  static String _digestOrNull(String? value) => value == null
      ? '-'
      : sha256.convert(utf8.encode(value)).toString();

  // ── write measurement ─────────────────────────────────────────────────────

  /// Gate 7's evidence: the shipped write funnel against the pinned pre-479 one.
  ///
  /// One question, one experiment: on the same snapshot, the same target
  /// session, and the same realistic message sequence, does a message write cost
  /// more after Issue 479, and by how much?
  ///
  /// The corrected comparator holds four properties the embedded block did not:
  ///
  ///  * **The same funnel.** The baseline arm runs [legacyPersistMessage] — the
  ///    pre-479 duplicate lookup plus INSERT, not a bare INSERT — so both arms
  ///    pay the identity read, the encode, and the duplicate lookup. The
  ///    candidate arm runs the shipped `MessageHistoryIdentity.persist`, which
  ///    adds the projection. Only the projection separates them.
  ///  * **The same snapshot and target.** Both arms are measured from one
  ///    operator copy; the artifact records the snapshot digest, a digest of the
  ///    target session's stored rows, and the deterministic workload digest, and
  ///    `compare` refuses to score two artifacts that disagree.
  ///  * **The storage production uses.** The disposable copy is a byte copy of
  ///    the arm — `VACUUM INTO` would reset `journal_mode` to `delete` — and it
  ///    is opened with production's order and values: `busy_timeout = 5000`,
  ///    `foreign_keys = ON`, `journal_mode = WAL`. Those values are read back
  ///    from the connection that wrote, recorded, and required by `compare`.
  ///  * **Nothing subtracted.** The reported p95 is the funnel's own cost; the
  ///    tool never deducts an idle or statement floor from it.
  ///
  /// The arm itself is never opened read-write: every write lands on a
  /// disposable copy that is deleted in the `finally` block.
  Map<String, Object?> measureWrites({
    required String arm,
    int messages = 50,
    int warmup = 3,
  }) {
    if (arm != 'baseline' && arm != 'candidate') {
      throw const BenchSafetyException(
        'the write gate is measured on the baseline and candidate arms',
      );
    }
    if (messages < 1) {
      throw const BenchSafetyException('--messages must be at least 1');
    }
    if (warmup < 0) {
      throw const BenchSafetyException('--warmup must not be negative');
    }
    final manifest = _readManifest();
    final databasePath = p.join(_out, 'arms', '$arm.db');
    if (!File(databasePath).existsSync()) {
      throw const BenchSafetyException('arm is not materialised');
    }
    // A byte copy is the only copy that keeps the arm's WAL header. SQLite
    // leaves a zero-length `-wal` and a `-shm` beside a cleanly closed arm; only
    // a WAL that still holds committed pages makes the main file incomplete.
    final wal = File('$databasePath-wal');
    if (wal.existsSync() && wal.lengthSync() > 0) {
      throw const BenchSafetyException(
        'the arm holds an unmerged WAL; its committed pages are not all in the '
        'main file',
      );
    }
    final sourceDigest = BenchSafety.fileDigest(databasePath);
    final workPath = databasePath.replaceFirst(RegExp(r'\.db$'), '-write.db');
    _deleteDatabaseFiles(workPath);
    _copyFile(databasePath, workPath);
    if (BenchSafety.fileDigest(workPath) != sourceDigest) {
      _deleteDatabaseFiles(workPath);
      throw const BenchSafetyException('write copy is not byte-identical');
    }
    try {
      final database = sqlite3.open(workPath);
      try {
        // Production's order and values (`AgentStateDatabase._init`).
        database.execute('PRAGMA busy_timeout = 5000');
        database.execute('PRAGMA foreign_keys = ON');
        database.execute('PRAGMA journal_mode = WAL');
        // The bundled SQLite opens an existing WAL database with synchronous =
        // NORMAL (`SQLITE_DEFAULT_WAL_SYNCHRONOUS`), while a copy converted from
        // rollback mode keeps FULL. Set it explicitly so both arms measure one
        // durability configuration.
        database.execute('PRAGMA synchronous = NORMAL');
        final storage = _storageFacts(database);
        if (storage['journal_mode'] != 'wal' || storage['foreign_keys'] != 1) {
          throw const BenchSafetyException(
            'the write copy did not adopt the production storage configuration',
          );
        }
        // The target is pinned by size, not by whatever row sorts first: a
        // two-row session would make the predecessor repair's cost invisible.
        final targetRows = database.select('''
              SELECT s.session_id AS session_id, COUNT(m.id) AS c
              FROM sessions s
              LEFT JOIN messages m ON m.session_id = s.session_id
              GROUP BY s.session_id
              ORDER BY c DESC, s.session_id ASC
              LIMIT 1
              ''');
        if (targetRows.isEmpty) {
          throw const BenchSafetyException('the arm has no session to write to');
        }
        final sessionId = targetRows.first['session_id'] as String;
        final targetMessages = targetRows.first['c'] as int;
        final activeBefore =
            database
                    .select(
                      "SELECT COUNT(*) AS c FROM messages WHERE session_id = ? "
                      "AND (history_status = 'active' OR history_status IS NULL)",
                      [sessionId],
                    )
                    .first['c']
                as int;
        final historyDigest = BenchSafety.digestTupleStream([
          'sessions=${_count(database, 'sessions')}',
          'messages=${_count(database, 'messages')}',
          'target=${_digestOrNull(sessionId)}',
          'target_messages=$targetMessages',
          ...database
              .select(
                'SELECT id, message_id, turn_id, history_status, data '
                'FROM messages WHERE session_id = ? ORDER BY id',
                [sessionId],
              )
              .map(
                (row) =>
                    'row|${row['id']}|${row['message_id']}|${row['turn_id']}|'
                    '${row['history_status']}|'
                    '${_digestOrNull(row['data'] as String?)}',
              ),
        ]);
        var candidateState = 'not_applicable';
        if (arm == 'candidate') {
          // Measure the steady state, not a database still being prepared.
          if (SearchProjectionWriter.hasIncompleteSessions(database)) {
            SqliteTransaction.joinOrRun(
              database,
              () => SearchProjectionWriter.rebuildSession(database, sessionId),
            );
          }
          if (SearchProjectionWriter.hasIncompleteSessions(database)) {
            throw const BenchSafetyException(
              'the candidate arm is not fully projected; an unprojected write '
              'cost is not steady state and cannot be gated',
            );
          }
          candidateState = 'complete';
        }
        final workload = _writeWorkload(messages);
        final payloadBytes = [
          for (final message in workload)
            utf8.encode(jsonEncode(message.toJson())).length,
        ];
        final workloadDigest = BenchSafety.digestTupleStream(
          workload.map((message) => jsonEncode(message.toJson())),
        );
        // Warmups are written and discarded, and are part of the recorded
        // workload so both arms warm the same pages.
        final warmupWorkload = _writeWorkload(warmup, start: 1 << 20);
        final messagesBefore = _count(database, 'messages');
        final stopwatch = Stopwatch();
        void write(Message message) {
          if (arm == 'candidate') {
            MessageHistoryIdentity.persist(database, sessionId, message);
          } else {
            legacyPersistMessage(database, sessionId, message);
          }
        }

        for (final message in warmupWorkload) {
          write(message);
        }
        final samples = <int>[];
        for (final message in workload) {
          stopwatch
            ..reset()
            ..start();
          write(message);
          stopwatch.stop();
          samples.add(stopwatch.elapsedMicroseconds);
        }
        final messagesAfter = _count(database, 'messages');
        if (messagesAfter - messagesBefore != warmup + messages) {
          throw const BenchSafetyException(
            'the measured writes did not land exactly once each',
          );
        }
        if (arm == 'candidate' &&
            SearchProjectionWriter.hasIncompleteSessions(database)) {
          throw const BenchSafetyException(
            'a measured write left the projection incomplete',
          );
        }
        final sorted = [...samples]..sort();
        final report = <String, Object?>{
          'write_schema_version': 1,
          'arm': arm,
          'comparator': arm == 'candidate'
              ? 'shipped_persist_includes_projection'
              : 'pinned_pre_479_persist',
          'measured': true,
          'snapshot_sha256': manifest['snapshot_sha256'],
          'source_sha256': sourceDigest,
          'history_digest': historyDigest,
          'target': {
            'selected_by': 'largest_session',
            'digest': _digestOrNull(sessionId),
            'messages_before': targetMessages,
            'active_before': activeBefore,
          },
          'workload': {
            'digest': workloadDigest,
            'role_pattern': 'user_assistant',
            'messages': messages,
            'warmup': warmup,
            'payload_bytes_min': payloadBytes.reduce(min),
            'payload_bytes_max': payloadBytes.reduce(max),
          },
          'storage': storage,
          'messages_before': messagesBefore,
          'messages_after': messagesAfter,
          'candidate_state': candidateState,
          'samples': sorted.length,
          'p50_ms': _percentile(sorted, 0.50) / 1000,
          'p95_ms': _percentile(sorted, 0.95) / 1000,
          'max_ms': sorted.isEmpty ? 0 : sorted.last / 1000,
          'errors': 0,
          'host': _hostFacts(),
        };
        BenchSafety.writeJson(
          p.join(_out, 'write-$arm.json'),
          report,
          overwrite: force,
        );
        return report;
      } finally {
        database.dispose();
      }
    } finally {
      _deleteDatabaseFiles(workPath);
    }
  }

  /// The deterministic write workload both arms must share.
  ///
  /// Roles alternate user → assistant, the shape one real turn persists, and
  /// every row carries the complete identity the daemon's hot path supplies, so
  /// neither arm takes the identity-from-database branch. Payload sizes are
  /// realistic rather than minimal: the shipped funnel re-decodes the preceding
  /// row on every append, and a one-line row would flatter it.
  List<Message> _writeWorkload(int count, {int start = 0}) => [
    for (var index = 0; index < count; index++) _writeMessage(start + index),
  ];

  static Message _writeMessage(int index) {
    final user = index.isEven;
    final turn = index ~/ 2;
    return Message(
      role: user ? MessageRole.user : MessageRole.assistant,
      content: _writeContent(user, turn),
      metadata: {
        'message_id': 'bench-write-message-$index',
        'turn_id': 'bench-write-turn-$turn',
        'history_status': 'active',
        if (user) 'input_kind': 'root_turn',
        'replay_eligible': false,
      },
    );
  }

  static String _writeContent(bool user, int turn) {
    final prefix = user
        ? 'Synthetic benchmark request $turn. '
        : 'Synthetic benchmark answer $turn. ';
    // About 0.2 KiB for a user row and 1.5 KiB for an assistant row.
    final target = user ? 192 : 1536;
    final buffer = StringBuffer(prefix);
    var line = 0;
    while (buffer.length < target) {
      buffer.write('Detail $line of turn $turn is benchmark text. ');
      line++;
    }
    return buffer.toString();
  }

  static Map<String, Object?> _storageFacts(Database database) => {
    'journal_mode': _pragmaText(database, 'journal_mode'),
    'foreign_keys': _pragmaInt(database, 'foreign_keys'),
    'busy_timeout_ms': _pragmaInt(database, 'busy_timeout'),
    'synchronous': _pragmaInt(database, 'synchronous'),
    'page_size': _pragmaInt(database, 'page_size'),
    'sqlite_version': sqlite3.version.libVersion,
  };

  /// Removes a database file and every journal sibling it may have created.
  static void _deleteDatabaseFiles(String path) {
    for (final suffix in ['', '-wal', '-shm', '-journal']) {
      final leftover = File('$path$suffix');
      if (leftover.existsSync()) leftover.deleteSync();
    }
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

  /// The operator's workload, which every measured artifact must name.
  List<String> _requireTerms(String? path) {
    if (path == null || path.isEmpty) {
      throw const BenchSafetyException(
        'a measured run requires an explicit --terms file',
      );
    }
    return _readTerms(path);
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

/// Pinned copy of the pre-479 message-write funnel.
///
/// The reference is `agent/lib/evolution/db/message_history_identity.dart` at
/// `0c8ba4fc`, the public tree before Issue 479: an in-memory identity read, one
/// duplicate-`message_id` lookup, then the INSERT (or the matching UPDATE) with
/// no transaction of its own and no projection work. It lives here for the same
/// reason [BenchRunner] pins the pre-479 read SQL — it is the comparator that
/// gate 7 measures against, not a second runtime write path. The shipped
/// `MessageHistoryIdentity.persist` still owns every real write.
///
/// The write workload carries a complete identity, so `_ensureForWrite` cannot
/// take its database branch and its private normalization is in-memory only.
/// This copy does not repeat it, which can only make the comparator cheaper —
/// and the gate stricter — never the candidate look better. A regression test
/// pins that both funnels store byte-identical rows.
void legacyPersistMessage(Database db, String sessionId, Message message) {
  final identity = MessageHistoryIdentity.read(message);
  final encoded = jsonEncode(message.toJson());
  final values = [
    encoded,
    identity.messageId,
    identity.turnId,
    identity.historyStatus,
    identity.supersededByTurnId,
    identity.inputKind,
    identity.requestId,
    identity.runId,
    identity.originMessageId,
  ];
  final existing = db.select(
    '''
    SELECT id FROM messages
    WHERE session_id = ? AND message_id = ?
    LIMIT 1
    ''',
    [sessionId, identity.messageId],
  );
  if (existing.isNotEmpty) {
    db.execute(
      '''
      UPDATE messages
      SET data = ?, message_id = ?, turn_id = ?, history_status = ?,
          superseded_by_turn_id = ?, input_kind = ?, request_id = ?,
          run_id = ?, origin_message_id = ?
      WHERE session_id = ? AND message_id = ?
      ''',
      [...values, sessionId, identity.messageId],
    );
    return;
  }
  db.execute(
    '''
    INSERT INTO messages (
      session_id, data, message_id, turn_id, history_status,
      superseded_by_turn_id, input_kind, request_id, run_id,
      origin_message_id
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''',
    [sessionId, ...values],
  );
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

/// One arm read at the level a client observes it.
class _BenchRead {
  final List<Map<String, Object?>> rows;
  final List<String?> sources;
  final SessionSearchResult result;

  /// Unprojected sessions the shipped engine counted for this read, or null on
  /// the pinned arm, which has no such counter.
  final int? pendingSessions;

  /// True when the page used the shipped row shape, false for the pinned shape,
  /// and null when the page was empty.
  final bool? shippedRows;

  const _BenchRead({
    required this.rows,
    required this.sources,
    required this.result,
    this.pendingSessions,
    this.shippedRows,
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
