// End-to-end contract of the offline conversation-search benchmark.
//
// The fixture is a synthetic, pre-projection database created in a temporary
// directory. It proves the operator procedure's mechanics — one migrate, both
// arms from one snapshot, a genuinely mixed mid-backfill arm, and artifacts
// that carry nothing but numbers, booleans, and digests. It makes no timing
// claim: durations here are whatever the machine did.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';


import '../../tool/search_479/bench_runner.dart';
import '../../tool/search_479/bench_safety.dart';

void main() {
  // One root for the whole file, removed only after every test has finished:
  // deleting a fixture while a test's async work can still be pending races
  // SQLite's own file handling and produces "disk I/O error" noise that has
  // nothing to do with what the test asserts.
  late Directory root;
  late Directory temp;
  late String source;
  late String out;
  late BenchRunner runner;

  final sessionIds = ['s1', 's2', 's3'];
  const titles = ['Release notes', 'Deployment plan', 'Release checklist'];
  const contents = [
    'needle release one',
    'needle release two',
    'needle release three',
  ];

  setUpAll(() async {
    final created = await Directory.systemTemp.createTemp('sanad-bench-run');
    root = Directory(created.resolveSymbolicLinksSync());
  });

  tearDownAll(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  var fixtureCount = 0;

  setUp(() async {
    fixtureCount++;
    temp = Directory(p.join(root.path, 'fixture-$fixtureCount'))
      ..createSync();
    setSanadStateHomeOverride(p.join(temp.path, 'state-home'));
    final operatorDirectory = Directory(p.join(temp.path, 'operator'))
      ..createSync();
    source = p.join(operatorDirectory.path, 'state.db');
    // The CLI creates the output directory through
    // `BenchSafety.requireOutputDirectory`; the runner itself assumes it exists.
    out = p.join(temp.path, 'out');
    Directory(out).createSync();

    _createLegacyDatabase(source, sessionIds, titles, contents);
    runner = BenchRunner(
      repositoryRoot: Directory.current.path,
      outputDirectory: out,
    );
  });

  tearDown(() async {
    setSanadStateHomeOverride(null);
  });

  String armPath(String arm) => p.join(out, 'arms', '$arm.db');

  int completedSessions(String arm) {
    final database = sqlite3.open(armPath(arm), mode: OpenMode.readOnly);
    try {
      return database
              .select('SELECT COUNT(*) AS c FROM search_projection_state')
              .first['c']
          as int;
    } finally {
      database.dispose();
    }
  }

  test('the mid-backfill arm holds a genuinely mixed database', () async {
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');

    final report = await runner.arm(
      arm: 'partial',
      backfillChunkSize: 1,
    );

    expect(report['backfill'], 'partial');
    expect(report['projection_pending_before'], sessionIds.length);
    expect(report['projection_sessions_total'], sessionIds.length);
    final pendingAfter = report['projection_pending_after'] as int;
    expect(
      pendingAfter,
      greaterThan(0),
      reason: 'the fallback must still have sessions to serve',
    );
    expect(
      pendingAfter,
      lessThan(sessionIds.length),
      reason: 'the projected arm must have sessions to answer',
    );
    expect(report['sessions_rebuilt'], sessionIds.length - pendingAfter);
    expect(completedSessions('partial'), sessionIds.length - pendingAfter);
    expect(
      File(p.join(out, 'metrics-candidate.json')).existsSync(),
      isFalse,
      reason: 'the partial arm owns its own evidence and its own database',
    );
  });

  test('a chunk that would project everything is refused', () async {
    runner.prepare(sourcePath: source);
    expect(
      () => runner.arm(
        arm: 'partial',
        backfillChunkSize: sessionIds.length,
      ),
      throwsA(isA<BenchSafetyException>()),
    );
  });

  test('a mid-backfill candidate arm is refused in favour of the partial arm',
      () async {
    runner.prepare(sourcePath: source);
    expect(
      () => runner.arm(arm: 'candidate', midBackfill: true),
      throwsA(isA<BenchSafetyException>()),
    );
  });

  test('a measured run requires an explicit terms file', () async {
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    expect(
      () => runner.run(arm: 'baseline'),
      throwsA(isA<BenchSafetyException>()),
    );
  });

  test('an existing arm and its evidence are never silently replaced',
      () async {
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    expect(
      () => runner.arm(arm: 'baseline'),
      throwsA(isA<BenchSafetyException>()),
    );
    final terms = p.join(temp.path, 'terms.txt');
    File(terms).writeAsStringSync('needle\n');
    await runner.run(arm: 'baseline', termsPath: terms, repeat: 1, warmup: 0);
    expect(
      () => runner.run(arm: 'baseline', termsPath: terms, repeat: 1, warmup: 0),
      throwsA(isA<BenchSafetyException>()),
    );
  });

  test('profile reports phases and a build wall, and leaks nothing', () async {
    final terms = p.join(temp.path, 'profile-terms.txt');
    File(terms).writeAsStringSync('needle\nrelease\nzzz\n');

    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    runner.arm(arm: 'candidate');
    final report = await runner.profile(
      arm: 'candidate',
      termsPath: terms,
      repeats: 1,
    );

    // Every phase is present and non-negative, and the workload is reported by
    // index only.
    final perTerm = report['terms'] as List;
    expect(perTerm, hasLength(3));
    for (final entry in perTerm.cast<Map<String, Object?>>()) {
      expect(entry['term_index'], isA<int>());
      expect(entry.containsKey('query'), isFalse);
      expect(entry.containsKey('term'), isFalse);
      final phases = entry['phases'] as Map<String, Object?>;
      for (final key in [
        'projection_ms',
        'session_scan_ms',
        'message_read_ms',
        'reduce_ms',
        'merge_ms',
      ]) {
        expect(phases[key], isA<double>());
        expect(phases[key] as double, greaterThanOrEqualTo(0));
      }
      expect(phases['incomplete_sessions'], isA<int>());
    }

    // The build is measured on a scratch copy of the same snapshot, and the
    // scratch copy does not survive the measurement.
    final build = report['build'] as Map<String, Object?>;
    expect(build['wall_ms'], isA<double>());
    expect(build['wall_ms'] as double, greaterThanOrEqualTo(0));
    expect(build['source_arm'], 'baseline');
    expect(build['sessions_rebuilt'], sessionIds.length);
    expect(build['projection_pending_after'], 0);
    expect(build['search_after_build_ms'], isA<double>());
    expect(
      File(p.join(out, 'arms', 'build-probe.db')).existsSync(),
      isFalse,
      reason: 'the build probe must not become an arm',
    );

    final artifact = File(p.join(out, 'profile-candidate.json')).readAsStringSync();
    for (final sensitive in [...sessionIds, ...titles, ...contents]) {
      expect(artifact.contains(sensitive), isFalse);
    }
    _expectAggregateOnly(
      jsonDecode(artifact),
      'profile-candidate.json',
    );
  });

  test('both arms answer identically and the artifacts stay aggregate-only',
      () async {
    final terms = p.join(temp.path, 'terms.txt');
    File(terms).writeAsStringSync('needle\nrelease\nrelease notes\nzzz\n');

    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    runner.arm(arm: 'candidate');
    await runner.run(arm: 'baseline', termsPath: terms, repeat: 2, warmup: 1);
    await runner.run(
      arm: 'candidate',
      termsPath: terms,
      repeat: 2,
      warmup: 1,
      writeInserts: 3,
    );
    final verdict = runner.compare();

    // Semantics only. Timings on a synthetic three-session fixture mean
    // nothing, and the improvement gate cannot be satisfied by a database this
    // small; the real gate belongs to the operator's own copy.
    expect(verdict['hit_digest_equal'], isTrue);
    expect(verdict['page_digest_equal'], isTrue);
    expect(verdict['gates'], containsPair('g4_semantics_exact', true));
    expect(verdict['gates'], containsPair('g5_pagination_exact', true));

    // Everything this tool writes is a number, a boolean, a digest, a version,
    // a timestamp, or a literal from a closed vocabulary. Nothing else can
    // appear, so a term, a title, a snippet, an id, or a path cannot leak.
    final artifacts = Directory(out)
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.json'))
        .toList(growable: false);
    expect(artifacts, isNotEmpty);
    for (final file in artifacts) {
      final text = file.readAsStringSync();
      for (final sensitive in [...sessionIds, ...titles, ...contents]) {
        expect(
          text.contains(sensitive),
          isFalse,
          reason: '${p.basename(file.path)} leaked fixture content',
        );
      }
      _expectAggregateOnly(jsonDecode(text), p.basename(file.path));
    }
  });



  test('prewarm reports bounded transactions and concurrent latency',
      () async {
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    final report = await runner.prewarm(arm: 'baseline', sliceMessages: 2);

    expect(report['sessions_pending_before'], sessionIds.length);
    expect(report['projection_pending_after'], 0);
    expect(report['sessions_rebuilt'], sessionIds.length);
    expect(report['transactions'] as int, greaterThan(0));
    // The budget is a message count, so transactions outnumber sessions as soon
    // as a session holds more rows than one slice.
    expect(
      report['transaction_ms_max'] as double,
      greaterThanOrEqualTo(report['transaction_ms_mean'] as double),
    );
    expect(report['transaction_ms_max'] as double, greaterThanOrEqualTo(0));
    // Concurrent small reads and writes are measured, not assumed.
    expect(
      report['control_read_ms_median'] as double,
      anyOf(-1, greaterThanOrEqualTo(0)),
    );
    expect(
      report['control_write_ms_median'] as double,
      anyOf(-1, greaterThanOrEqualTo(0)),
    );
    expect(
      File(p.join(out, 'arms', 'prewarm-probe.db')).existsSync(),
      isFalse,
      reason: 'the prewarm probe is scratch and must not survive',
    );
  });

  test('compare rejects arms that are not the same experiment', () async {
    final termsA = p.join(temp.path, 'terms-a.txt');
    final termsB = p.join(temp.path, 'terms-b.txt');
    File(termsA).writeAsStringSync('needle\nrelease\n');
    File(termsB).writeAsStringSync('needle\nchecklist\n');

    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    runner.arm(arm: 'candidate');
    await runner.run(
      arm: 'baseline',
      termsPath: termsA,
      repeat: 1,
      warmup: 0,
    );
    await runner.run(
      arm: 'candidate',
      termsPath: termsB,
      repeat: 2,
      warmup: 0,
    );

    final verdict = runner.compare();
    expect(verdict['passed'], isFalse);
    expect(verdict['composition_mismatches'], contains('workload_sha256'));
    expect(verdict['composition_mismatches'], contains('repeat'));
    expect(
      verdict['note'],
      'the arms do not describe the same experiment; no verdict',
    );
  });

  test('compare rejects a run that recorded an error', () async {
    final terms = p.join(temp.path, 'terms.txt');
    File(terms).writeAsStringSync('needle\n');
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    runner.arm(arm: 'candidate');
    await runner.run(arm: 'baseline', termsPath: terms, repeat: 1, warmup: 0);
    await runner.run(arm: 'candidate', termsPath: terms, repeat: 1, warmup: 0);

    final path = p.join(out, 'metrics-baseline.json');
    final document =
        jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;
    document['errors'] = 1;
    File(path).writeAsStringSync(jsonEncode(document));

    final verdict = runner.compare();
    expect(verdict['passed'], isFalse);
    expect((verdict['errors'] as Map)['baseline'], 1);
    expect(
      verdict['note'],
      'a run recorded an error and is rejected; no verdict',
    );
  });

  test('the verdict never reports a pass for a gate it did not measure',
      () async {
    final terms = p.join(temp.path, 'terms.txt');
    File(terms).writeAsStringSync('needle\n');
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    runner.arm(arm: 'candidate');
    await runner.run(arm: 'baseline', termsPath: terms, repeat: 1, warmup: 0);
    await runner.run(arm: 'candidate', termsPath: terms, repeat: 1, warmup: 0);

    final verdict = runner.compare();
    expect(verdict['passed'], isFalse);
    expect(
      verdict['unmeasured_gates'],
      containsAll(<String>[
        'g6_concurrency_p95_le_200ms',
        'g7_write_regression_le_10pct',
        'g8_partial_arm_exact_and_affordable',
      ]),
    );
    expect(
      verdict['gates'],
      containsPair('g9_index_capability_fallback', 'operator'),
    );
    expect(
      verdict['gate_source'],
      containsPair('g9_index_capability_fallback', 'operator'),
    );
    expect(verdict['note'], isNot(contains('all tool gates pass')));
  });

  test('the partial arm is scored separately from the completed candidate',
      () async {
    final terms = p.join(temp.path, 'terms.txt');
    File(terms).writeAsStringSync('needle\nrelease\nzzz\n');
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    runner.arm(arm: 'candidate');
    final partial = await runner.arm(arm: 'partial', backfillChunkSize: 1);
    await runner.run(arm: 'baseline', termsPath: terms, repeat: 1, warmup: 0);
    await runner.run(arm: 'candidate', termsPath: terms, repeat: 1, warmup: 0);
    await runner.run(arm: 'partial', termsPath: terms, repeat: 1, warmup: 0);

    final verdict = runner.compare();
    expect(partial['backfill'], 'partial');
    expect(
      verdict['partial_pending_after'],
      allOf(greaterThan(0), lessThan(sessionIds.length)),
    );
    expect(
      verdict['gates'],
      containsPair('g8b_partial_arm_per_term_hits', true),
      reason: 'the fallback must answer the same hits per term as the baseline',
    );
    // The completed candidate arm and its evidence survive the first-run pass.
    expect(File(p.join(out, 'arms', 'candidate.db')).existsSync(), isTrue);
    expect(File(p.join(out, 'metrics-candidate.json')).existsSync(), isTrue);
    expect(File(p.join(out, 'metrics-partial.json')).existsSync(), isTrue);
  });

  test('the hit digest sees a snippet-only change', () async {
    final terms = p.join(temp.path, 'terms.txt');
    File(terms).writeAsStringSync('needle\n');
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    final first = await runner.run(
      arm: 'baseline',
      termsPath: terms,
      repeat: 1,
      warmup: 0,
    );

    // Same rows, same ids, same rank and order: only the text around the needle
    // moves, so only the snippet can differ.
    final raw = sqlite3.open(armPath('baseline'));
    try {
      raw.execute(
        "UPDATE messages SET data = replace(data, 'needle release', "
        "'context needle release')",
      );
    } finally {
      raw.dispose();
    }
    final forced = BenchRunner(
      repositoryRoot: Directory.current.path,
      outputDirectory: out,
      force: true,
    );
    final second = await forced.run(
      arm: 'baseline',
      termsPath: terms,
      repeat: 1,
      warmup: 0,
    );

    expect(second['hit_digest'], isNot(first['hit_digest']));
  });

  test('the page digest sees a page-boundary change', () async {
    final terms = p.join(temp.path, 'terms.txt');
    File(terms).writeAsStringSync('needle\n');
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    final wide = await runner.run(
      arm: 'baseline',
      termsPath: terms,
      limit: 2,
      repeat: 1,
      warmup: 0,
    );
    final forced = BenchRunner(
      repositoryRoot: Directory.current.path,
      outputDirectory: out,
      force: true,
    );
    final narrow = await forced.run(
      arm: 'baseline',
      termsPath: terms,
      limit: 1,
      repeat: 1,
      warmup: 0,
    );

    expect(narrow['page_digest'], isNot(wide['page_digest']));
  });

  test('cold is measured before any warmup', () async {
    final terms = p.join(temp.path, 'terms.txt');
    File(terms).writeAsStringSync('needle\n');
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    final metrics = await runner.run(
      arm: 'baseline',
      termsPath: terms,
      repeat: 3,
      warmup: 3,
    );
    expect(metrics['cold_ms'], isA<double>());
    expect(metrics['cold_ms'] as double, greaterThan(0));
    expect(metrics['schema_version'], 2);
  });

  test('write cost is measured on both arms and gated', () async {
    final terms = p.join(temp.path, 'terms.txt');
    File(terms).writeAsStringSync('needle\n');
    runner.prepare(sourcePath: source);
    runner.arm(arm: 'baseline');
    runner.arm(arm: 'candidate');
    final baseline = await runner.run(
      arm: 'baseline',
      termsPath: terms,
      repeat: 1,
      warmup: 0,
      writeInserts: 3,
    );
    final candidate = await runner.run(
      arm: 'candidate',
      termsPath: terms,
      repeat: 1,
      warmup: 0,
      writeInserts: 3,
    );

    expect((baseline['write'] as Map)['measured'], isTrue);
    expect((candidate['write'] as Map)['measured'], isTrue);
    final verdict = runner.compare();
    final gates = verdict['gates'] as Map;
    expect(
      gates['g7_write_regression_le_10pct'],
      isNotNull,
      reason: 'a measured write cost must become a gate, not stay absent',
    );
    expect(verdict['write_regression_fraction'], isA<double>());
  });

}

/// Closed vocabulary of every string this tool may emit.
const Set<String> _literals = {
  'baseline',
  'candidate',
  'complete',
  'partial',
  'not_applicable',
  'incomplete',
  'delete',
  'wal',
  'macos',
  'linux',
  'windows',
  'production_write_funnel_includes_projection',
  'pinned_insert_statement',
  'all tool gates pass; g9 remains an operator check',
  'the arms do not describe the same experiment; no verdict',
  'a run recorded an error and is rejected; no verdict',
  'tool gates failed; see failed_gates',
  'tool gates not measured; see unmeasured_gates',
  'tool',
  'operator',
  'g1_candidate_p95_le_1s',
  'g1b_candidate_p99_le_3s',
  'g2_improvement_ge_10x',
  'g3_cold_le_3s',
  'g4_semantics_exact',
  'g5_pagination_exact',
  'g6_concurrency_p95_le_200ms',
  'g7_write_regression_le_10pct',
  'g8_partial_arm_exact_and_affordable',
  'g8b_partial_arm_per_term_hits',
  'g9_index_capability_fallback',
};

final RegExp _digest = RegExp(r'^[0-9a-f]{64}$');
final RegExp _version = RegExp(r'^\d+\.\d+\.\d+$');
final RegExp _timestamp = RegExp(
  r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$',
);

void _expectAggregateOnly(Object? node, String label) {
  if (node is Map) {
    for (final entry in node.entries) {
      _expectAggregateOnly(entry.value, label);
    }
    return;
  }
  if (node is List) {
    for (final value in node) {
      _expectAggregateOnly(value, label);
    }
    return;
  }
  if (node == null || node is num || node is bool) return;
  expect(node, isA<String>(), reason: '$label emitted a non-scalar value');
  final text = node as String;
  final allowed =
      _literals.contains(text) ||
      _digest.hasMatch(text) ||
      _version.hasMatch(text) ||
      _timestamp.hasMatch(text);
  expect(
    allowed,
    isTrue,
    reason: '$label emitted a free-form string outside the closed vocabulary',
  );
}

void _createLegacyDatabase(
String path,
List<String> sessionIds,
List<String> titles,
List<String> contents,
) {
  final state = AgentStateDatabase.externalFile(path);
  try {
    final db = SessionDB.fromState(state);
    final at = DateTime.utc(2026, 1, 1);
    for (var index = 0; index < sessionIds.length; index++) {
      db.saveSession(
        SessionState(
          sessionId: sessionIds[index],
          model: 'model-1',
          title: titles[index],
          createdAt: at,
          updatedAt: at,
          lastUserMessageAt: at,
        ),
      );
      db.replaceMessages(sessionIds[index], [
        Message(role: MessageRole.user, content: contents[index]),
        Message(
          role: MessageRole.assistant,
          content: 'answer ${contents[index]}',
        ),
      ]);
    }
    db.dispose();
  } finally {
    state.dispose();
  }
  // Remove the projection so the fixture is exactly a database written before
  // Issue 479: the arm must migrate it, and every session must start on the
  // fallback path.
  final raw = sqlite3.open(path);
  try {
    raw.execute('DROP TABLE IF EXISTS search_surfaces');
    raw.execute('DROP TABLE IF EXISTS search_projection_state');
    raw.execute('PRAGMA journal_mode = DELETE');
  } finally {
    raw.dispose();
  }
  // The WAL -> DELETE conversion leaves a stale shared-memory file behind.
  // It is not a live writer, and `prepare` refuses a live sidecar, so clearing
  // it is what makes the fixture look like an operator's own clean copy.
  for (final suffix in ['-wal', '-shm', '-journal']) {
    final leftover = File('$path$suffix');
    if (leftover.existsSync()) leftover.deleteSync();
  }
}

