// The benchmark CLI itself, on a synthetic database.
//
// The defect this guards: only `--arm candidate` used the shipped read path, so
// `--arm partial` silently executed the pinned pre-479 statement. `compare` then
// compared the pinned statement with itself, and gates 8 and 8b looked satisfied
// while proving nothing. The regression drives the real entry point and requires
// the aggregate witnesses that show which path each arm actually ran.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/constants.dart';
import 'package:test/test.dart';

import '../support/compiled_agent_cli.dart';
import '../support/synthetic_search_bench_fixture.dart';

void main() {
  late Directory root;
  late Directory temp;
  late Directory home;
  late String source;
  late String out;
  late String terms;
  late CompiledAgentCli cli;

  setUpAll(() async {
    final created = await Directory.systemTemp.createTemp('sanad-bench-cli');
    root = Directory(created.resolveSymbolicLinksSync());
  });

  tearDownAll(() async {
    if (root.existsSync()) await root.delete(recursive: true);
  });

  var fixtureCount = 0;

  setUp(() async {
    fixtureCount++;
    temp = Directory(p.join(root.path, 'cli-$fixtureCount'))..createSync();
    setSanadStateHomeOverride(p.join(temp.path, 'state-home'));
    home = Directory(p.join(temp.path, 'home'))..createSync();
    final operatorDirectory = Directory(p.join(temp.path, 'operator'))
      ..createSync();
    source = p.join(operatorDirectory.path, 'state.db');
    out = p.join(temp.path, 'out');
    Directory(out).createSync();
    terms = p.join(out, 'terms.txt');
    File(terms).writeAsStringSync('needle\nrelease\n');
    createLegacySearchDatabase(source);
    cli = CompiledAgentCli(temp, entrypoint: 'tool/search_479_bench.dart');
  });

  tearDown(() {
    setSanadStateHomeOverride(null);
  });

  Future<void> cliRun(List<String> arguments) async {
    final result = await cli.run(arguments, home: home);
    expect(
      result.exitCode,
      0,
      reason:
          '${arguments.first} failed with ${result.exitCode}: '
          '${result.stderr}',
    );
  }

  Map<String, Object?> readJson(String path) =>
      jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

  test('the CLI partial arm runs the shipped read path over a real backlog',
      () async {
    final prepared = await cli.start(['prepare', '--out', out], home: home);
    prepared.stdin.writeln(source);
    await prepared.stdin.close();
    expect(
      await prepared.exitCode,
      0,
      reason: 'prepare must accept the fixture copy',
    );

    await cliRun(['arm', '--out', out, '--arm', 'baseline']);
    await cliRun(['arm', '--out', out, '--arm', 'candidate']);
    await cliRun([
      'arm',
      '--out',
      out,
      '--arm',
      'partial',
      '--chunk',
      '1',
    ]);
    for (final arm in const ['baseline', 'candidate', 'partial']) {
      await cliRun([
        'run',
        '--out',
        out,
        '--arm',
        arm,
        '--terms',
        terms,
        '--repeat',
        '1',
        '--warmup',
        '0',
      ]);
    }

    // The write gate has its own short run and its own artifacts. The old
    // embedded block is refused outright, so a run can never produce a write
    // number that the corrected comparator would have to reject.
    for (final arm in const ['baseline', 'candidate']) {
      await cliRun([
        'write',
        '--out',
        out,
        '--arm',
        arm,
        '--messages',
        '4',
        '--warmup',
        '0',
      ]);
    }
    final refused = await cli.run([
      'run',
      '--out',
      out,
      '--arm',
      'baseline',
      '--terms',
      terms,
      '--repeat',
      '1',
      '--write-inserts',
      '1',
    ], home: home);
    expect(
      refused.exitCode,
      isNot(0),
      reason: 'the embedded write block is not a comparable measurement',
    );

    await cliRun(['compare', '--out', out]);

    final partialArm = readJson(p.join(out, 'arms', 'partial.json'));
    final partialMetrics = readJson(p.join(out, 'metrics-partial.json'));
    final baselineMetrics = readJson(p.join(out, 'metrics-baseline.json'));
    final candidateMetrics = readJson(p.join(out, 'metrics-candidate.json'));
    final verdict = readJson(p.join(out, 'compare.json'));
    final pendingAfter = partialArm['projection_pending_after'] as int;

    // Which path each arm ran. The partial arm is asserted first because it is
    // the arm that used to execute the pinned statement by mistake.
    expect(partialMetrics['read_path'], 'shipped');
    expect(candidateMetrics['read_path'], 'shipped');
    expect(baselineMetrics['read_path'], 'pinned');

    // The partial database really had sessions left to project, and every read
    // observed exactly that count — not a matched-session count, and not zero.
    expect(pendingAfter, greaterThan(0));
    expect(partialMetrics['pending_sessions_min'], pendingAfter);
    expect(partialMetrics['pending_sessions_max'], pendingAfter);

    // Shipped rows carry `match_source_field`; no measured term got the pinned
    // row shape. A no-match term contributes to neither count.
    expect(partialMetrics['pinned_row_terms'], 0);
    expect(partialMetrics['shipped_row_terms'], greaterThan(0));

    // The gates that depend on that arm are therefore not vacuous.
    final gates = verdict['gates'] as Map;
    expect(gates['g4_semantics_exact'], isTrue);
    expect(gates['g8b_partial_arm_per_term_hits'], isTrue);
    expect(
      gates['g7_write_regression_le_10pct'],
      isA<bool>(),
      reason: 'the standalone write run must feed gate 7',
    );
    expect((verdict['write_evidence'] as Map)['comparable'], isTrue);
    expect(verdict['partial_read_path'], 'shipped');
    expect(verdict['partial_pending_min'], pendingAfter);
  }, timeout: cliTestTimeout);
}
