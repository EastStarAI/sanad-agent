import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FrameTiming;

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';

import '../../../integration_test/perf/markdown_perf_fixture.dart';
import '../../../integration_test/perf/markdown_perf_metrics.dart';

FrameTiming _frame({
  required int number,
  required int buildUs,
  required int rasterUs,
  int vsyncOverheadUs = 0,
}) {
  final buildStart = vsyncOverheadUs;
  final buildFinish = buildStart + buildUs;
  final rasterFinish = buildFinish + rasterUs;
  return FrameTiming(
    vsyncStart: 0,
    buildStart: buildStart,
    buildFinish: buildFinish,
    rasterStart: buildFinish,
    rasterFinish: rasterFinish,
    rasterFinishWallTime: rasterFinish,
    frameNumber: number,
  );
}

void main() {
  test('synthetic fixture loads four labelled answers with chunks and cadence', () {
    final path = File(
      'integration_test/perf/fixtures/synthetic_markdown_benchmark.json',
    ).absolute.path;
    final fixture = loadMarkdownPerfFixture(path);
    expect(
      fixture.answers.map((answer) => answer.workload).toList(),
      <String>[
        'long_safe_multiblock',
        'single_huge_tail',
        'cross_document_fallback',
        'short_control',
      ],
    );
    for (final answer in fixture.answers) {
      expect(answer.chunks, isNotEmpty);
      expect(answer.chunks.any((chunk) => chunk.isNotEmpty), isTrue);
      expect(answer.cadenceMs, greaterThan(0));
    }
  });

  test('fixture validation rejects empty, relative and malformed fixtures', () {
    expect(() => loadMarkdownPerfFixture(''), throwsFormatException);
    expect(() => loadMarkdownPerfFixture('relative.json'), throwsFormatException);
    final temp = Directory.systemTemp.createTempSync('markdown_bench_fixture_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final empty = File('${temp.path}/empty.json')..writeAsStringSync('[]');
    expect(() => loadMarkdownPerfFixture(empty.path), throwsFormatException);
    final badCadence = File('${temp.path}/bad_cadence.json')
      ..writeAsStringSync(jsonEncode(<String, Object>{
        'chunks': <String>['text'],
        'cadenceMs': 0,
      }));
    expect(() => loadMarkdownPerfFixture(badCadence.path), throwsFormatException);
    final badChunks = File('${temp.path}/bad_chunks.json')
      ..writeAsStringSync(jsonEncode(<String, Object>{
        'chunks': <Object>['text', 7],
        'cadenceMs': 16,
      }));
    expect(() => loadMarkdownPerfFixture(badChunks.path), throwsFormatException);
  });

  test('frame aggregates and summary expose counters only', () {
    final timings = <FrameTiming>[
      _frame(number: 1, buildUs: 1000, rasterUs: 2000),
      _frame(number: 2, buildUs: 5000, rasterUs: 13000),
      _frame(number: 3, buildUs: 2000, rasterUs: 3000),
    ];
    final frameSummary = summarizeFrameTimings(timings);
    expect(frameSummary['count'], 3);
    expect(frameSummary['refresh_budget_us'], markdownBenchRefreshBudgetMicros);
    expect(frameSummary['over_budget_frames'], 1);
    final buildStats = frameSummary['build_us'] as Map<String, Object>;
    expect(buildStats['total'], 8000);
    expect(buildStats['max'], 5000);
    final rasterStats = frameSummary['raster_us'] as Map<String, Object>;
    expect(rasterStats['total'], 18000);
    expect(rasterStats['p50'], 3000);

    final root = MarkdownRenderProbe();
    final before = MarkdownProbeSnapshot.fromProbe(root);
    root
      ..recordParse(12)
      ..recordBuild(12, tail: true)
      ..recordHit();
    final after = MarkdownProbeSnapshot.fromProbe(root);
    final settleBefore = after;
    root.recordBuild(12, tail: false);
    final settleAfter = MarkdownProbeSnapshot.fromProbe(root);
    final pass = buildMarkdownPerfPassSummary(
      workload: 'short_control',
      cacheState: 'cold',
      cadenceMs: 30,
      chunkCount: 2,
      probe: after.minus(before),
      settleWork: settleAfter.minus(settleBefore),
      frameTimings: timings,
    );
    final summary = buildMarkdownPerfSummary(
      arm: 'before',
      passes: <Map<String, Object>>[pass],
      peakMemoryBytes: 12345,
    );
    expect(summary['schema'], 'sanad.markdown_bench.v1');
    expect(summary['arm'], 'before');
    expect(summary['peak_memory_bytes'], 12345);
    final passes = summary['passes'] as List<Map<String, Object>>;
    expect(passes, hasLength(1));
    final probe = passes.single['probe'] as Map<String, Object>;
    expect(probe['parse_calls'], 1);
    expect(probe['build_calls'], 1);
    expect(probe['tail_builds'], 1);
    expect(probe['cache_hits'], 1);
    final settle = passes.single['settle_work'] as Map<String, Object>;
    expect(settle['build_calls'], 1);
    expect(settle['completed_block_builds'], 1);
    expect(() => buildMarkdownPerfSummary(
      arm: 'other',
      passes: <Map<String, Object>>[pass],
      peakMemoryBytes: 1,
    ), throwsArgumentError);
  });
}
