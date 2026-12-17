import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_arm.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_probe.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_render_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/markdown_row_measurement.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

CanonicalEvent _event({
  required String id,
  required EventKind kind,
  required EventStatus status,
  String? text,
  StreamTextView? view,
}) {
  final base = CanonicalEvent(
    id: id,
    kind: kind,
    status: status,
    timestamp: DateTime.utc(2026, 12, 17),
    sessionId: 'session-secret-canary',
    runId: 'run-secret-canary',
    modelStepId: 'step-secret-canary',
  );
  if (view != null) return base.copyWith(textView: view);
  return base.copyWith(text: text ?? '');
}

Future<void> _pumpScopeChild(
  WidgetTester tester, {
  required MarkdownRenderProbe probe,
  required Widget child,
}) {
  return tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SizedBox(
          width: 600,
          child: MarkdownRenderScope(
            scopeKey: 'device-1|session-secret-canary|0|user-1',
            probe: probe,
            child: child,
          ),
        ),
      ),
    ),
  );
}

Future<void> _pumpRow(
  WidgetTester tester, {
  required MarkdownRenderProbe probe,
  required CanonicalEvent event,
  bool expanded = false,
}) {
  return _pumpScopeChild(
    tester,
    probe: probe,
    child: EventTile(
      key: ValueKey('tile-${event.id}'),
      event: event,
      isExpanded: expanded ? true : null,
    ),
  );
}

void main() {
  late List<String> messages;
  late Level previousLevel;
  late StreamSubscription<LogRecord> subscription;

  setUp(() {
    messages = <String>[];
    previousLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    subscription = Logger.root.onRecord.listen((record) {
      if (record.loggerName == ConversationLatencyTrace.loggerName) {
        messages.add(record.message);
      }
    });
    ConversationLatencyTrace.instance
      ..resetForTesting()
      ..enabled = true;
  });

  tearDown(() async {
    await subscription.cancel();
    Logger.root.level = previousLevel;
    ConversationLatencyTrace.instance
      ..resetForTesting()
      ..enabled = ConversationLatencyTrace.defaultEnabled;
  });

  test('row measurement forwards counters and emits elapsed timing once', () {
    var micros = 1000;
    final root = MarkdownRenderProbe();
    final measurement = MarkdownRowMeasurement(
      rootProbe: root,
      lockedArm: true,
      monotonicMicros: () => micros,
    );
    measurement.probe
      ..recordParse(12)
      ..recordMiss('tail')
      ..recordHit()
      ..recordBuild(12, tail: true)
      ..recordMaterialization(8)
      ..recordDirectionScan()
      ..recordFallbackRevision()
      ..recordPromotion();
    micros = 26000;
    measurement.finish();
    measurement.finish();

    final rows = messages
        .where((message) => message.contains('marker=markdown.row'))
        .toList();
    expect(rows, hasLength(1));
    expect(rows.single, contains('arm=before '));
    expect(rows.single, contains('elapsed_ms=25 '));
    expect(rows.single, contains('parse=1 parse_u=12 '));
    expect(rows.single, contains('build=1 built_u=12 '));
    expect(rows.single, contains('mat=1 mat_u=8 '));
    expect(rows.single, contains('dir=1 fallback=1 '));
    expect(rows.single, contains('hits=1 misses=1 promo=1 '));
    expect(rows.single, contains('completed=0 tail=1'));
    expect(root.parseCalls, 1);
    expect(root.parsedSourceUnits, 12);
    expect(root.buildCalls, 1);
    expect(root.builtSourceUnits, 12);
    expect(root.materializationReads, 1);
    expect(root.materializedSourceUnits, 8);
    expect(root.directionScans, 1);
    expect(root.fallbackRevisions, 1);
    expect(root.cacheHits, 1);
    expect(root.cacheMisses, 1);
    expect(root.missReasons['tail'], 1);
    expect(root.promotions, 1);
    expect(root.completedBlockBuilds, 0);
    expect(root.tailBuilds, 1);
  });

  test('row aggregate is silent while the trace channel is disabled', () {
    ConversationLatencyTrace.instance.enabled = false;
    final measurement = MarkdownRowMeasurement(
      rootProbe: MarkdownRenderProbe(),
      lockedArm: false,
      monotonicMicros: () => 5000,
    );
    measurement.probe.recordParse(4);
    measurement.finish();
    expect(messages, isEmpty);
  });

  test('Home probe factory follows the compile-time trace opt-in', () {
    const expectedEnabled =
        !kReleaseMode && bool.fromEnvironment('SANAD_LATENCY_TRACE');
    expect(markdownRowProbeCollectionEnabled, expectedEnabled);
    expect(createMarkdownHomeProbe(), expectedEnabled ? isNotNull : isNull);
  });

  testWidgets('completed history row mount and remount emit no finished sample', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    const canary = 'body-canary-7f3c9a';
    final event = _event(
      id: 'answer-step-canary',
      kind: EventKind.finalAnswer,
      status: EventStatus.done,
      text: 'First paragraph $canary.\n\nSecond **paragraph**.',
    );
    await _pumpRow(tester, probe: probe, event: event);
    await tester.pump();
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      isEmpty,
    );
    expect(probe.parseCalls, greaterThan(0));
    expect(probe.materializationReads, 1);

    await _pumpScopeChild(tester, probe: probe, child: const SizedBox.shrink());
    await tester.pump();
    await _pumpRow(tester, probe: probe, event: event);
    await tester.pump();
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      isEmpty,
    );
  });

  testWidgets('live row emits one aggregate when terminal state arrives while mounted', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final accumulator = StreamTextAccumulator()
      ..append('Streaming **first** body-canary.');
    await _pumpRow(
      tester,
      probe: probe,
      event: _event(
        id: 'thinking-step-canary',
        kind: EventKind.thinking,
        status: EventStatus.running,
        view: accumulator.view,
      ),
    );
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      isEmpty,
    );
    accumulator.append('\n\nSecond revision with body-canary.');
    await _pumpRow(
      tester,
      probe: probe,
      event: _event(
        id: 'thinking-step-canary',
        kind: EventKind.thinking,
        status: EventStatus.running,
        view: accumulator.view,
      ),
    );
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      isEmpty,
    );

    final terminal = _event(
      id: 'thinking-step-canary',
      kind: EventKind.thinking,
      status: EventStatus.done,
      text: 'Streaming **first** body-canary.\n\nSecond revision with body-canary.',
    );
    await _pumpRow(tester, probe: probe, event: terminal);
    await tester.pump();
    final rows = messages
        .where((message) => message.contains('marker=markdown.row'))
        .toList();
    expect(rows, hasLength(1));
    final line = rows.single;
    expect(line, contains('arm=${useLockedMarkdownArm ? 'before' : 'after'} '));
    expect(line, contains('elapsed_ms='));
    expect(line, contains('parse=${probe.parseCalls} '));
    expect(line, contains('parse_u=${probe.parsedSourceUnits} '));
    expect(line, contains('build=${probe.buildCalls} '));
    expect(line, contains('built_u=${probe.builtSourceUnits} '));
    expect(line, contains('mat=${probe.materializationReads} '));
    expect(line, contains('mat_u=${probe.materializedSourceUnits} '));
    expect(line, contains('dir=${probe.directionScans} '));
    expect(line, contains('fallback=${probe.fallbackRevisions} '));
    expect(line, contains('hits=${probe.cacheHits} '));
    expect(line, contains('misses=${probe.cacheMisses} '));
    expect(line, contains('promo=${probe.promotions} '));
    expect(line, contains('completed=${probe.completedBlockBuilds} '));
    expect(line, contains('tail=${probe.tailBuilds}'));
    expect(line.length, lessThanOrEqualTo(ConversationLatencyTrace.maxLineLength));
    expect(line.contains('\n'), isFalse);
    expect(line, isNot(contains('body-canary')));
    expect(line, isNot(contains('thinking-step-canary')));
    expect(line, isNot(contains('session-secret-canary')));

    await _pumpRow(tester, probe: probe, event: terminal);
    await tester.pump();
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      hasLength(1),
    );
  });

  testWidgets('running row unmount emits no finished sample', (tester) async {
    final probe = MarkdownRenderProbe();
    final accumulator = StreamTextAccumulator()
      ..append('Streaming **first** body-canary.');
    await _pumpRow(
      tester,
      probe: probe,
      event: _event(
        id: 'thinking-step-canary',
        kind: EventKind.thinking,
        status: EventStatus.running,
        view: accumulator.view,
      ),
    );
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      isEmpty,
    );
    expect(probe.parseCalls, greaterThan(0));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      isEmpty,
    );
  });

  testWidgets('running row scrolled out of viewport emits no finished sample', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final event = _event(
      id: 'thinking-scroll-canary',
      kind: EventKind.thinking,
      status: EventStatus.running,
      text: 'Streaming **body-scroll-canary**.',
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 400,
            child: MarkdownRenderScope(
              scopeKey: 'device-1|session-secret-canary|0|user-1',
              probe: probe,
              child: ListView(
                controller: controller,
                children: [
                  EventTile(key: ValueKey('tile-${event.id}'), event: event),
                  const SizedBox(height: 2000),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(EventTile), findsOneWidget);
    expect(probe.parseCalls, greaterThan(0));

    controller.jumpTo(1600);
    await tester.pump();
    expect(find.byType(EventTile), findsNothing);
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      isEmpty,
    );
  });

  testWidgets('measured distinct-ID settle emits one aggregate for the settled final answer', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    const canary = 'body-settle-canary-9b2d';
    final accumulator = StreamTextAccumulator()
      ..append('Completed paragraph $canary.\n\nTail paragraph.');
    await _pumpRow(
      tester,
      probe: probe,
      event: _event(
        id: 'thinking-step-canary',
        kind: EventKind.thinking,
        status: EventStatus.running,
        view: accumulator.view,
      ),
    );
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      isEmpty,
    );

    final finalEvent = _event(
      id: 'answer-step-canary',
      kind: EventKind.finalAnswer,
      status: EventStatus.done,
      text: 'Completed paragraph $canary.\n\nTail paragraph.',
    );
    await _pumpRow(tester, probe: probe, event: finalEvent);
    await tester.pump();
    expect(
      find.byKey(const Key('assistant_message_body:answer-step-canary')),
      findsOneWidget,
    );
    final rows = messages
        .where((message) => message.contains('marker=markdown.row'))
        .toList();
    expect(rows, hasLength(1));
    final line = rows.single;
    expect(line, contains('arm=${useLockedMarkdownArm ? 'before' : 'after'} '));
    expect(line, contains('elapsed_ms='));
    expect(line, matches(RegExp(r'parse=\d+ ')));
    expect(line, matches(RegExp(r'build=[1-9]\d* ')));
    expect(line.length, lessThanOrEqualTo(ConversationLatencyTrace.maxLineLength));
    expect(line.contains('\n'), isFalse);
    expect(line, isNot(contains(canary)));
    expect(line, isNot(contains('answer-step-canary')));
    expect(line, isNot(contains('session-secret-canary')));

    await _pumpScopeChild(tester, probe: probe, child: const SizedBox.shrink());
    await tester.pump();
    await _pumpRow(tester, probe: probe, event: finalEvent);
    await tester.pump();
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      hasLength(1),
    );
  });

  testWidgets('static Markdown rows never emit assistant row aggregates', (
    tester,
  ) async {
    final probe = MarkdownRenderProbe();
    await _pumpRow(
      tester,
      probe: probe,
      expanded: true,
      event: _event(
        id: 'static-canary',
        kind: EventKind.error,
        status: EventStatus.error,
        text: 'Static **paragraph**.',
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(
      messages.where((message) => message.contains('marker=markdown.row')),
      isEmpty,
    );
    expect(probe.parseCalls, 0);
  });
}
