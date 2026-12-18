import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FrameTiming, Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';

import '../../../integration_test/perf/markdown_parity_oracle.dart';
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

String _writeFixture(Directory temp, String name, Object data) {
  final file = File('${temp.path}/$name')..writeAsStringSync(jsonEncode(data));
  return file.path;
}

void main() {
  test('synthetic fixture loads four allowlisted workloads with chunks and cadence', () {
    final path = File(
      'integration_test/perf/fixtures/synthetic_markdown_benchmark.json',
    ).absolute.path;
    final fixture = loadMarkdownPerfFixture(path);
    expect(
      fixture.answers.map((answer) => answer.workload).toList(),
      MarkdownPerfWorkload.values,
    );
    expect(
      fixture.answers.map((answer) => answer.workloadIndex).toList(),
      <int>[0, 1, 2, 3],
    );
    for (final answer in fixture.answers) {
      expect(answer.chunks, isNotEmpty);
      expect(answer.chunks.any((chunk) => chunk.isNotEmpty), isTrue);
      expect(answer.cadenceMs, greaterThan(0));
    }
  });

  test('fixture validation rejects malformed and arbitrary workload labels', () {
    expect(() => loadMarkdownPerfFixture(''), throwsFormatException);
    expect(() => loadMarkdownPerfFixture('relative.json'), throwsFormatException);
    final temp = Directory.systemTemp.createTempSync('markdown_bench_fixture_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final empty = File('${temp.path}/empty.json')..writeAsStringSync('[]');
    expect(() => loadMarkdownPerfFixture(empty.path), throwsFormatException);
    final badCadence = _writeFixture(temp, 'bad_cadence.json', <Map<String, Object>>[
      <String, Object>{
        'chunks': <String>['text'],
        'cadenceMs': 0,
      },
    ]);
    expect(() => loadMarkdownPerfFixture(badCadence), throwsFormatException);
    final badChunks = _writeFixture(temp, 'bad_chunks.json', <Map<String, Object>>[
      <String, Object>{
        'chunks': <Object>['text', 7],
        'cadenceMs': 16,
      },
    ]);
    expect(() => loadMarkdownPerfFixture(badChunks), throwsFormatException);
    final arbitrary = _writeFixture(temp, 'arbitrary_label.json', <Map<String, Object>>[
      <String, Object>{
        'workload': '/private/secret/path',
        'chunks': <String>['text'],
        'cadenceMs': 16,
      },
    ]);
    expect(
      () => loadMarkdownPerfFixture(arbitrary),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          isNot(contains('/private/secret')),
        ),
      ),
    );
    final objectLabel = _writeFixture(temp, 'object_label.json', <Map<String, Object>>[
      <String, Object>{
        'workload': <String, Object>{'secret': 'private'},
        'chunks': <String>['text'],
        'cadenceMs': 16,
      },
    ]);
    expect(
      () => loadMarkdownPerfFixture(objectLabel),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          isNot(contains('private')),
        ),
      ),
    );
    final omittedLabels = _writeFixture(temp, 'omitted_labels.json', <Map<String, Object>>[
      for (var index = 0; index < MarkdownPerfWorkload.values.length; index++)
        <String, Object>{
          'chunks': <String>['chunk $index'],
          'cadenceMs': 16,
        },
    ]);
    expect(
      loadMarkdownPerfFixture(omittedLabels).answers.map((answer) => answer.workload).toList(),
      MarkdownPerfWorkload.values,
    );
  });

  test('external fixtures reject network-backed media before rendering', () {
    final temp = Directory.systemTemp.createTempSync('markdown_bench_media_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final cases = <String, List<String>>{
      'inline_image.json': <String>['![remote](https://example.com/image.png)'],
      'protocol_relative_image.json': <String>['![remote](//example.com/image.png)'],
      'reference_image.json': <String>[
        '![remote][pic]\n\n',
        '[pic]: https://example.com/image.png\n',
      ],
      'html_image.json': <String>['<img src="https://example.com/image.png">'],
    };
    for (final entry in cases.entries) {
      final path = _writeFixture(temp, entry.key, <Map<String, Object>>[
        <String, Object>{
          'workload': 'short_control',
          'chunks': entry.value,
          'cadenceMs': 30,
        },
      ]);
      expect(() => loadMarkdownPerfFixture(path), throwsFormatException, reason: entry.key);
    }
    final inertLink = _writeFixture(temp, 'safe_link.json', <Map<String, Object>>[
      <String, Object>{
        'workload': 'short_control',
        'chunks': <String>['[safe link](https://example.com/page)'],
        'cadenceMs': 30,
      },
    ]);
    expect(
      loadMarkdownPerfFixture(inertLink).answers.single.chunks.single,
      contains('safe link'),
    );
  });

  test('prefix-only network-backed image is rejected before later chunks invalidate it', () {
    final temp = Directory.systemTemp.createTempSync('markdown_bench_prefix_');
    addTearDown(() => temp.deleteSync(recursive: true));
    final path = _writeFixture(temp, 'prefix_only_reference_image.json', <Map<String, Object>>[
      <String, Object>{
        'workload': 'short_control',
        'cadenceMs': 30,
        'chunks': <String>[
          '![sample][ref]\n\n[ref]: https://example.invalid/p.png',
          ' invalid',
        ],
      },
    ]);
    expect(
      () => loadMarkdownPerfFixture(path),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('rendered prefix 0'),
        ),
      ),
    );
  });

  test('frame aggregates, pacing, rows and summary are separated and aggregate-only', () {
    final streamingTimings = <FrameTiming>[
      _frame(number: 1, buildUs: 1000, rasterUs: 2000),
      _frame(number: 2, buildUs: 5000, rasterUs: 13000),
    ];
    final terminalTiming = _frame(number: 3, buildUs: 2000, rasterUs: 3000);
    final root = MarkdownRenderProbe();
    final before = MarkdownProbeSnapshot.fromProbe(root);
    root
      ..recordParse(12)
      ..recordBuild(12, tail: true)
      ..recordHit()
      ..recordFallbackRevision(reason: 'list_marker')
      ..recordFallbackRevision(reason: 'list_marker')
      ..recordFallbackRevision(reason: 'reference_definition');
    final after = MarkdownProbeSnapshot.fromProbe(root);
    final settleBefore = after;
    root
      ..recordBuild(12, tail: false)
      ..recordFallbackRevision(reason: 'reference_definition');
    final settleAfter = MarkdownProbeSnapshot.fromProbe(root);
    final pass = buildMarkdownPerfPassSummary(
      workload: MarkdownPerfWorkload.shortControl,
      workloadIndex: 3,
      cacheState: 'cold',
      cadenceMs: 30,
      chunkCount: 2,
      chunkLatenessUs: const <int>[1000, 2000],
      settleLatenessUs: 3000,
      mountedRows: 1,
      visibleRows: 1,
      scrollMode: MarkdownPerfScrollMode.followTail,
      scrollJumps: 2,
      probe: after.minus(before),
      settleWork: settleAfter.minus(settleBefore),
      streamingFrameTimings: streamingTimings,
      terminalFrameTimings: <FrameTiming>[terminalTiming],
    );
    final streaming = pass['streaming_frames'] as Map<String, Object>;
    expect(streaming['count'], 2);
    expect(streaming['over_budget_frames'], 1);
    final streamingBuild = streaming['build_us'] as Map<String, Object>;
    expect(streamingBuild.keys, containsAll(<String>['mean', 'p50', 'p95', 'max', 'total']));
    expect(streamingBuild['total'], 6000);
    expect((streaming['raster_us'] as Map<String, Object>)['total'], 15000);
    final terminal = pass['terminal_frame'] as Map<String, Object>;
    expect(terminal['count'], 1);
    expect(terminal['over_budget_frames'], 0);
    expect((terminal['build_us'] as Map<String, Object>)['total'], 2000);
    expect((terminal['raster_us'] as Map<String, Object>)['total'], 3000);
    expect((terminal['raster_us'] as Map<String, Object>)['p95'], 3000);
    expect(pass['rows'], <String, Object>{'mounted': 1, 'visible': 1});
    expect(
      pass['scroll_work'],
      <String, Object>{'mode': 'follow', 'jumps': 2},
    );
    final pacing = pass['pacing'] as Map<String, Object>;
    expect(pacing['deadline_tolerance_us'], markdownBenchCadenceToleranceMicros);
    expect(pacing['streaming_deadlines'], 2);
    expect(pacing['missed_deadlines'], 0);
    expect(pacing['eligible'], isTrue);
    expect((pacing['streaming_lateness_us'] as Map<String, Object>)['total'], 3000);
    expect((pacing['settle_lateness_us'] as Map<String, Object>)['total'], 3000);
    expect(pass['workload'], 'short_control');
    expect(pass['workload_index'], 3);

    final summary = buildMarkdownPerfSummary(
      arm: 'before',
      scrollMode: MarkdownPerfScrollMode.followTail,
      passes: <Map<String, Object>>[pass],
      pacingSamples: const <MarkdownPerfPacingSample>[
        MarkdownPerfPacingSample(
          chunkLatenessUs: <int>[1000, 2000],
          settleLatenessUs: 3000,
        ),
      ],
      peakMemoryBytes: 12345,
    );
    expect(summary['schema'], 'sanad.markdown_bench.v3');
    expect(summary['arm'], 'before');
    expect(summary['scroll_mode'], 'follow');
    expect(summary['peak_memory_bytes'], 12345);
    final topPacing = summary['pacing'] as Map<String, Object>;
    expect(topPacing['eligible'], isTrue);
    expect(topPacing['missed_deadlines'], 0);
    final passes = summary['passes'] as List<Map<String, Object>>;
    expect(passes, hasLength(1));
    final probe = passes.single['probe'] as Map<String, Object>;
    expect(probe['parse_calls'], 1);
    expect(probe['build_calls'], 1);
    expect(probe['tail_builds'], 1);
    expect(probe['cache_hits'], 1);
    expect(probe['fallback_revisions'], 3);
    expect(
      probe['fallback_reasons'],
      <String, int>{'list_marker': 2, 'reference_definition': 1},
    );
    final settle = passes.single['settle_work'] as Map<String, Object>;
    expect(settle['build_calls'], 1);
    expect(settle['completed_block_builds'], 1);
    expect(settle['fallback_revisions'], 1);
    expect(
      settle['fallback_reasons'],
      <String, int>{'reference_definition': 1},
    );
    final encoded = jsonEncode(summary);
    expect(encoded, contains('"fallback_reasons":{"list_marker":2,"reference_definition":1}'));
    expect(encoded, contains('"workload":"short_control"'));
    expect(encoded, contains('"workload_index":3'));
    expect(encoded, isNot(contains('private')));
    expect(
      () => buildMarkdownPerfSummary(
        arm: 'other',
        scrollMode: MarkdownPerfScrollMode.followTail,
        passes: <Map<String, Object>>[pass],
        pacingSamples: const <MarkdownPerfPacingSample>[
          MarkdownPerfPacingSample(
            chunkLatenessUs: <int>[1000, 2000],
            settleLatenessUs: 3000,
          ),
        ],
        peakMemoryBytes: 1,
      ),
      throwsArgumentError,
    );
    expect(
      () => buildMarkdownPerfSummary(
        arm: 'after',
        scrollMode: MarkdownPerfScrollMode.followTail,
        passes: <Map<String, Object>>[pass],
        pacingSamples: const <MarkdownPerfPacingSample>[],
        peakMemoryBytes: 1,
      ),
      throwsArgumentError,
    );
    expect(
      () => buildMarkdownPerfSummary(
        arm: 'after',
        scrollMode: MarkdownPerfScrollMode.staticView,
        passes: <Map<String, Object>>[pass],
        pacingSamples: const <MarkdownPerfPacingSample>[
          MarkdownPerfPacingSample(
            chunkLatenessUs: <int>[1000, 2000],
            settleLatenessUs: 3000,
          ),
        ],
        peakMemoryBytes: 1,
      ),
      throwsArgumentError,
    );
    expect(
      () => buildMarkdownPerfPassSummary(
        workload: MarkdownPerfWorkload.shortControl,
        workloadIndex: 3,
        cacheState: 'cold',
        cadenceMs: 30,
        chunkCount: 2,
        chunkLatenessUs: const <int>[1000, 2000],
        settleLatenessUs: 3000,
        mountedRows: 1,
        visibleRows: 1,
        scrollMode: MarkdownPerfScrollMode.staticView,
        scrollJumps: 1,
        probe: after.minus(before),
        settleWork: settleAfter.minus(settleBefore),
        streamingFrameTimings: streamingTimings,
        terminalFrameTimings: <FrameTiming>[terminalTiming],
      ),
      throwsArgumentError,
    );
  });

  test('scroll mode defaults to follow and accepts static explicitly', () {
    expect(MarkdownPerfScrollMode.parse('follow'), MarkdownPerfScrollMode.followTail);
    expect(MarkdownPerfScrollMode.parse('static'), MarkdownPerfScrollMode.staticView);
    expect(() => MarkdownPerfScrollMode.parse('other'), throwsFormatException);
  });

  test('cadence tolerance boundary marks missed deadlines ineligible', () {
    final eligible = summarizeMarkdownPacing(const <MarkdownPerfPacingSample>[
      MarkdownPerfPacingSample(
        chunkLatenessUs: <int>[5000, 0],
        settleLatenessUs: 5000,
      ),
    ]);
    expect(eligible['deadline_tolerance_us'], markdownBenchCadenceToleranceMicros);
    expect(eligible['streaming_missed_deadlines'], 0);
    expect(eligible['settle_missed_deadlines'], 0);
    expect(eligible['eligible'], isTrue);
    final missed = summarizeMarkdownPacing(const <MarkdownPerfPacingSample>[
      MarkdownPerfPacingSample(
        chunkLatenessUs: <int>[5001, 0],
        settleLatenessUs: 5001,
      ),
    ]);
    expect(missed['streaming_missed_deadlines'], 1);
    expect(missed['settle_missed_deadlines'], 1);
    expect(missed['missed_deadlines'], 2);
    expect(missed['total_deadlines'], 3);
    expect(missed['eligible'], isFalse);
  });

  test('visible row counts require non-empty viewport intersection', () {
    const viewport = Rect.fromLTWH(0, 0, 900, 700);
    expect(
      countVisibleRowRects(<Rect>[
        const Rect.fromLTWH(0, 0, 900, 100),
        const Rect.fromLTWH(0, 750, 900, 100),
        const Rect.fromLTWH(0, 650, 900, 100),
        Rect.zero,
      ], viewport),
      2,
    );
  });

  test('prefix parity oracle checks every chunk prefix and leaks no fixture text', () {
    final temp = Directory.systemTemp.createTempSync('markdown_bench_parity_');
    addTearDown(() => temp.deleteSync(recursive: true));
    const secret = 'PRIVATE_FIXTURE_SENTINEL_9384';
    final chunks = <String>[
      'Intro paragraph with $secret.\n\n',
      '```dart\n[ref]: https://example.invalid/secret-path\n',
      '```\n\n',
      '| A | B |\n| --- | --- |\n',
      '| 1 | 2 |\n\n',
      'Inline <br> and <https://example.invalid/page> link.\n',
    ];
    final path = _writeFixture(temp, 'fixture.json', <Map<String, Object>>[
      <String, Object>{
        'workload': 'long_safe_multiblock',
        'chunks': chunks,
        'cadenceMs': 30,
      },
    ]);
    final fixture = loadMarkdownPerfFixture(path);
    final parity = checkMarkdownFixtureParity(fixture);
    expect(parity.prefixesChecked, chunks.length);
    expect(parity.mismatchCount, 0);
    expect(parity.firstMismatchWorkload, isNull);
    expect(parity.firstMismatchWorkloadIndex, isNull);
    expect(parity.firstMismatchChunkIndex, isNull);
    expect(parity.firstMismatchReason, isNull);
    expect(parity.passed, isTrue);
    parity.requirePassed();
    final summary = buildMarkdownPerfParitySummary(
      arm: 'after',
      scrollMode: MarkdownPerfScrollMode.followTail,
      parity: parity,
    );
    expect(summary['schema'], 'sanad.markdown_bench.v3');
    expect(summary['mode'], 'parity');
    expect(summary['arm'], 'after');
    expect(summary['scroll_mode'], 'follow');
    final parityJson = summary['parity'] as Map<String, Object?>;
    expect(parityJson['prefixes_checked'], chunks.length);
    expect(parityJson['mismatch_count'], 0);
    expect(parityJson['first_mismatch_workload'], isNull);
    final encoded = jsonEncode(summary);
    expect(encoded, isNot(contains(secret)));
    expect(encoded, isNot(contains('https://example.invalid')));
    expect(encoded, isNot(contains(temp.path)));
  });

  test('parity tracker keeps only the first mismatch and requires zero mismatches', () {
    final tracker = MarkdownParityTracker();
    tracker.recordComparison(
      matches: true,
      workload: MarkdownPerfWorkload.shortControl,
      workloadIndex: 0,
      chunkIndex: 0,
      mismatchReason: 'incremental_ast_mismatch',
    );
    tracker.recordComparison(
      matches: false,
      workload: MarkdownPerfWorkload.longSafeMultiblock,
      workloadIndex: 1,
      chunkIndex: 4,
      mismatchReason: 'incremental_ast_mismatch',
    );
    tracker.recordComparison(
      matches: false,
      workload: MarkdownPerfWorkload.crossDocumentFallback,
      workloadIndex: 2,
      chunkIndex: 7,
      mismatchReason: 'incremental_ast_mismatch',
    );
    final result = tracker.toResult();
    expect(result.prefixesChecked, 3);
    expect(result.mismatchCount, 2);
    expect(result.firstMismatchWorkload, 'long_safe_multiblock');
    expect(result.firstMismatchWorkloadIndex, 1);
    expect(result.firstMismatchChunkIndex, 4);
    expect(result.firstMismatchReason, 'incremental_ast_mismatch');
    expect(result.passed, isFalse);
    expect(
      () => result.requirePassed(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('mismatch_count=2'),
        ),
      ),
    );
    final summary = buildMarkdownPerfParitySummary(
      arm: 'after',
      scrollMode: MarkdownPerfScrollMode.followTail,
      parity: result,
    );
    final parity = summary['parity'] as Map<String, Object?>;
    expect(parity['prefixes_checked'], 3);
    expect(parity['mismatch_count'], 2);
    expect(parity['first_mismatch_workload'], 'long_safe_multiblock');
    expect(parity['first_mismatch_workload_index'], 1);
    expect(parity['first_mismatch_chunk_index'], 4);
    expect(parity['first_mismatch_reason'], 'incremental_ast_mismatch');
    expect(
      () => buildMarkdownPerfParitySummary(
        arm: 'other',
        scrollMode: MarkdownPerfScrollMode.followTail,
        parity: result,
      ),
      throwsArgumentError,
    );
  });


  group('instrumented smoothness accounting', () {
    List<MarkdownSmoothnessFrame> validFrames() => const <MarkdownSmoothnessFrame>[
      MarkdownSmoothnessFrame(
        elapsedUs: 0,
        offsetPx: 0,
        tailResidualPx: 80,
        renderedPrefixCommits: 1,
        backlogUnits: 120,
        structuralReleases: 0,
        terminal: false,
        visibleTextUnits: 10,
        canonicalTextUnits: 200,
        firstTerminalParity: false,
        arrivalToVisibleUs: 8000,
      ),
      MarkdownSmoothnessFrame(
        elapsedUs: 16000,
        offsetPx: 12,
        tailResidualPx: 56,
        renderedPrefixCommits: 1,
        backlogUnits: 100,
        structuralReleases: 0,
        terminal: false,
        visibleTextUnits: 30,
        canonicalTextUnits: 200,
        firstTerminalParity: false,
        arrivalToVisibleUs: 12000,
      ),
      MarkdownSmoothnessFrame(
        elapsedUs: 32000,
        offsetPx: 24,
        tailResidualPx: 20,
        renderedPrefixCommits: 1,
        backlogUnits: 20,
        structuralReleases: 1,
        terminal: false,
        visibleTextUnits: 160,
        canonicalTextUnits: 200,
        firstTerminalParity: false,
        arrivalToVisibleUs: 9000,
      ),
      MarkdownSmoothnessFrame(
        elapsedUs: 48000,
        offsetPx: 44,
        tailResidualPx: 0,
        renderedPrefixCommits: 1,
        backlogUnits: 0,
        structuralReleases: 0,
        terminal: true,
        visibleTextUnits: 200,
        canonicalTextUnits: 200,
        firstTerminalParity: true,
        arrivalToVisibleUs: 6000,
      ),
    ];

    test('reports rendered commits, bounded steps, lag, structural and convergence fields', () {
      final summary = buildMarkdownSmoothnessSummary(
        frames: validFrames(),
        scrollMode: MarkdownPerfScrollMode.followTail,
        followEnabled: true,
        cadenceEligible: true,
      );
      expect(summary['schema'], 'sanad.markdown_bench.smoothness.v1');
      expect(summary['scroll_mode'], 'follow');
      expect(summary['follow_enabled'], isTrue);
      expect(summary['rendered_prefix_commits'], 4);
      expect(summary['streaming_rendered_prefix_commits'], 3);
      expect(summary['terminal_rendered_prefix_commits'], 1);
      expect(summary['max_prefix_commits_per_frame'], 1);
      final offsets = summary['successive_offsets'] as Map<String, Object>;
      expect(offsets['max_step_px'], 20.0);
      expect(offsets['steady_max_step_px'], 12.0);
      expect(offsets['discontinuities_over_24px'], 0);
      expect(offsets['discontinuities_per_second'], 0.0);
      expect(offsets['nonzero_motion_frames'], 2);
      expect(offsets['nonzero_motion_coverage'], greaterThan(0));
      expect(offsets['discontinuity_denominator_seconds'], closeTo(0.048, 0.0001));
      final lag = summary['arrival_to_visible_lag_us'] as Map<String, Object>;
      expect(lag['samples'], 4);
      expect(lag['max'], 12000);
      final structural = summary['structural_releases'] as Map<String, Object>;
      expect(structural['total'], 1);
      expect(structural['frames'], 1);
      expect(summary['preflush_revealed_fraction'], closeTo(0.8, 0.0001));
      expect(summary['first_terminal_parity'], isTrue);
      final follow = summary['follow'] as Map<String, Object>;
      expect(follow['converged'], isTrue);
      expect(follow['final_residual_px'], 0.0);
    });

    test('aggregated passes ignore pass-reset scroll transitions', () {
      final secondPass = <MarkdownSmoothnessFrame>[
        for (final frame in validFrames())
          MarkdownSmoothnessFrame(
            elapsedUs: frame.elapsedUs,
            offsetPx: frame.offsetPx,
            tailResidualPx: frame.tailResidualPx,
            renderedPrefixCommits: frame.renderedPrefixCommits,
            backlogUnits: frame.backlogUnits,
            structuralReleases: frame.structuralReleases,
            terminal: frame.terminal,
            visibleTextUnits: frame.visibleTextUnits,
            canonicalTextUnits: frame.canonicalTextUnits,
            firstTerminalParity: frame.firstTerminalParity,
            arrivalToVisibleUs: frame.arrivalToVisibleUs,
            passStart: frame.elapsedUs == 0,
          ),
      ];
      final summary = buildMarkdownSmoothnessSummary(
        frames: <MarkdownSmoothnessFrame>[
          ...validFrames(),
          MarkdownSmoothnessFrame(
            elapsedUs: 0,
            offsetPx: 0,
            tailResidualPx: secondPass.first.tailResidualPx,
            renderedPrefixCommits: 0,
            backlogUnits: 0,
            structuralReleases: 0,
            terminal: false,
            visibleTextUnits: 0,
            canonicalTextUnits: 0,
            firstTerminalParity: false,
            passStart: true,
          ),
          ...secondPass.skip(1),
        ],
        scrollMode: MarkdownPerfScrollMode.followTail,
        followEnabled: true,
        cadenceEligible: true,
      );
      final offsets = summary['successive_offsets'] as Map<String, Object>;
      expect(offsets['max_step_px'], 20.0);
      expect(offsets['steady_max_step_px'], 12.0);
    });

    test('rejects absent samples, disabled follow, delayed reveal, missed cadence and multiple commits', () {
      expect(
        () => buildMarkdownSmoothnessSummary(
          frames: const <MarkdownSmoothnessFrame>[],
          scrollMode: MarkdownPerfScrollMode.followTail,
          followEnabled: true,
          cadenceEligible: true,
        ),
        throwsStateError,
      );
      expect(
        () => buildMarkdownSmoothnessSummary(
          frames: validFrames(),
          scrollMode: MarkdownPerfScrollMode.followTail,
          followEnabled: false,
          cadenceEligible: true,
        ),
        throwsStateError,
      );
      expect(
        () => buildMarkdownSmoothnessSummary(
          frames: validFrames(),
          scrollMode: MarkdownPerfScrollMode.followTail,
          followEnabled: true,
          cadenceEligible: false,
        ),
        throwsStateError,
      );
      final delayed = <MarkdownSmoothnessFrame>[
        for (final frame in validFrames())
          MarkdownSmoothnessFrame(
            elapsedUs: frame.elapsedUs,
            offsetPx: frame.offsetPx,
            tailResidualPx: frame.tailResidualPx,
            renderedPrefixCommits: frame.terminal ? 1 : 0,
            backlogUnits: frame.backlogUnits,
            structuralReleases: frame.structuralReleases,
            terminal: frame.terminal,
            visibleTextUnits: frame.visibleTextUnits,
            canonicalTextUnits: frame.canonicalTextUnits,
            firstTerminalParity: frame.firstTerminalParity,
            arrivalToVisibleUs: frame.arrivalToVisibleUs,
          ),
      ];
      expect(
        () => buildMarkdownSmoothnessSummary(
          frames: delayed,
          scrollMode: MarkdownPerfScrollMode.followTail,
          followEnabled: true,
          cadenceEligible: true,
        ),
        throwsStateError,
      );
      final doubleCommit = <MarkdownSmoothnessFrame>[
        const MarkdownSmoothnessFrame(
          elapsedUs: 0,
          offsetPx: 0,
          tailResidualPx: 20,
          renderedPrefixCommits: 2,
          backlogUnits: 10,
          structuralReleases: 0,
          terminal: false,
          visibleTextUnits: 5,
          canonicalTextUnits: 100,
          firstTerminalParity: false,
          arrivalToVisibleUs: 1000,
        ),
        ...validFrames().skip(1),
      ];
      expect(
        () => buildMarkdownSmoothnessSummary(
          frames: doubleCommit,
          scrollMode: MarkdownPerfScrollMode.followTail,
          followEnabled: true,
          cadenceEligible: true,
        ),
        throwsStateError,
      );
    });

    test('static mode zeros only follow metrics while keeping commit and terminal accounting', () {
      final summary = buildMarkdownSmoothnessSummary(
        frames: validFrames(),
        scrollMode: MarkdownPerfScrollMode.staticView,
        followEnabled: false,
        cadenceEligible: true,
      );
      expect(summary['follow_enabled'], isFalse);
      expect(summary['rendered_prefix_commits'], 4);
      expect(summary['terminal_rendered_prefix_commits'], 1);
      final offsets = summary['successive_offsets'] as Map<String, Object>;
      expect(offsets['max_step_px'], 0.0);
      expect(offsets['steady_max_step_px'], 0.0);
      expect(offsets['discontinuities_over_24px'], 0);
      expect(offsets['discontinuities_per_second'], 0.0);
      expect(offsets['nonzero_motion_frames'], 0);
      final follow = summary['follow'] as Map<String, Object>;
      expect(follow['converged'], isTrue);
      expect(follow['final_residual_px'], 0.0);
      expect(follow['follow_frames'], 0);
      expect(summary['first_terminal_parity'], isTrue);
    });
  });
}
