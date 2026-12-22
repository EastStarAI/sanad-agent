import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/activity/activity_dots_indicator.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/compaction_event_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/compaction_event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  testWidgets('shows centered manual compacting label while started', (tester) async {
    await tester.pumpWidget(
      _localized(
        Scaffold(
          body: CompactionEventTile(
            snapshot: CompactionEventSnapshot(
              sessionId: 'session-1',
              compactionId: 'cmp-1',
              status: EventStatus.running,
              trigger: CompactionTriggerKind.manual,
            ),
          ),
        ),
      ),
    );

    expect(find.text('Context compacting'), findsOneWidget);
    expect(find.byType(ActivityDotsIndicator), findsOneWidget);
  });

  testWidgets('shows auto completed label with check icon', (tester) async {
    await tester.pumpWidget(
      _localized(
        Scaffold(
          body: CompactionEventTile(
            snapshot: CompactionEventSnapshot(
              sessionId: 'session-1',
              compactionId: 'cmp-2',
              status: EventStatus.done,
              trigger: CompactionTriggerKind.auto,
            ),
          ),
        ),
      ),
    );

    expect(find.text('Auto context compacted'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
  });

  testWidgets('renders a cancelled compaction as a distinct neutral terminal', (
    tester,
  ) async {
    await tester.pumpWidget(
      _localized(
        Scaffold(
          body: CompactionEventTile(
            snapshot: CompactionEventSnapshot(
              sessionId: 'session-1',
              compactionId: 'cmp-cancelled',
              status: EventStatus.cancelled,
              trigger: CompactionTriggerKind.manual,
            ),
          ),
        ),
      ),
    );

    expect(find.text('Context compaction cancelled'), findsOneWidget);
    expect(find.byIcon(Icons.block), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsNothing);
    expect(find.byIcon(Icons.check_circle_outline), findsNothing);
    expect(find.byType(ActivityDotsIndicator), findsNothing);
  });

  testWidgets('a running compaction tile owns no Stop control', (tester) async {
    await tester.pumpWidget(
      _localized(
        Scaffold(
          body: CompactionEventTile(
            snapshot: CompactionEventSnapshot(
              sessionId: 'session-1',
              compactionId: 'cmp-running',
              status: EventStatus.running,
              trigger: CompactionTriggerKind.manual,
            ),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.stop_circle_outlined), findsNothing);
    expect(find.text('Stop'), findsNothing);
  });

  testWidgets('a tool event never renders the compaction tile', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: EventTile(
            event: CanonicalEvent(
              id: 'tool-1',
              kind: EventKind.toolCall,
              status: EventStatus.done,
              text: 'search',
              timestamp: DateTime.utc(2026, 8, 29),
              toolCallId: 'call-1',
              tool: const {'tool': 'search', 'output': 'ok'},
            ),
          ),
        ),
      ),
    );

    expect(find.byType(CompactionEventTile), findsNothing);
  });

  testWidgets('dividers consume the full row around the intrinsic label', (
    tester,
  ) async {
    await tester.pumpWidget(
      _localized(
        Scaffold(
          body: SizedBox(
            width: 800,
            child: CompactionEventTile(
              snapshot: CompactionEventSnapshot(
                sessionId: 'session-1',
                compactionId: 'cmp-wide',
                status: EventStatus.done,
                trigger: CompactionTriggerKind.auto,
              ),
            ),
          ),
        ),
      ),
    );

    final dividers = find.byType(Divider);
    expect(dividers, findsNWidgets(2));
    final widths = [
      tester.getSize(dividers.at(0)).width,
      tester.getSize(dividers.at(1)).width,
    ];
    expect(widths[0], greaterThan(200));
    expect((widths[0] - widths[1]).abs(), lessThan(1));
  });

  testWidgets('replaces the provisional after estimate when confirmed', (
    tester,
  ) async {
    await tester.pumpWidget(
      _localized(
        Scaffold(
          body: CompactionEventTile(
            snapshot: CompactionEventSnapshot(
              sessionId: 'session-1',
              compactionId: 'cmp-confirmed',
              status: EventStatus.done,
              trigger: CompactionTriggerKind.auto,
              contextWindowTokens: 400000,
              effectiveInputBudgetTokens: 394880,
              autoThresholdTokens: 315904,
              estimatedRequestTokensBefore: 318066,
              estimatedRequestTokensAfter: 57630,
              beforeMeasurementKind: 'mixed',
              providerConfirmedRequestTokensAfter: 34922,
              retainedTailTokens: 38073,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(InkWell));
    await tester.pump();
    expect(
      find.textContaining('After compaction: 34,922 tokens (8.7%) ✓ Confirmed'),
      findsOneWidget,
    );
    expect(find.textContaining('57,630'), findsNothing);
    expect(
      find.textContaining('Context reclaimed: 283,144 tokens (89.0%)'),
      findsOneWidget,
    );
    expect(find.textContaining('Before compaction: 318,066 tokens (79.5%)'), findsOneWidget);
    expect(find.textContaining('Retained tail: ~34,922 tokens'), findsOneWidget);
    expect(find.textContaining('Auto threshold: 315,904 tokens (79.0%)'), findsOneWidget);
    // Task 118: every public percentage uses the full window W; the internal
    // usable-input budget is not shown.
    expect(find.textContaining('Usable input'), findsNothing);
    expect(find.textContaining('Context window: 400,000 tokens'), findsOneWidget);
    expect(find.textContaining('Trigger:'), findsNothing);
    expect(find.textContaining('Status:'), findsNothing);
  });

  testWidgets('enforces mathematical invariant: retained tail never exceeds after compaction', (
    tester,
  ) async {
    await tester.pumpWidget(
      _localized(
        Scaffold(
          body: CompactionEventTile(
            snapshot: CompactionEventSnapshot(
              sessionId: 'session-1',
              compactionId: 'cmp-clamp',
              status: EventStatus.done,
              trigger: CompactionTriggerKind.manual,
              contextWindowTokens: 128000,
              effectiveInputBudgetTokens: 120000,
              estimatedRequestTokensBefore: 150000, // over budget -> history
              estimatedRequestTokensAfter: 25000,
              providerConfirmedRequestTokensAfter: 19363,
              retainedTailTokens: 44156, // was estimated larger than after
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(InkWell));
    await tester.pump();

    // After compaction confirmed
    expect(
      find.textContaining('After compaction: 19,363 tokens (15.1%) ✓ Confirmed'),
      findsOneWidget,
    );
    // Retained tail must be clamped to after compaction tokens (19,363), not 44,156
    expect(find.textContaining('Retained tail: ~19,363 tokens'), findsOneWidget);
    expect(find.textContaining('44,156'), findsNothing);
    // Over budget before compaction labeled with (history)
    expect(
      find.textContaining('Before compaction (history): 150,000 tokens (117.2%)'),
      findsOneWidget,
    );
  });

  testWidgets('keeps the timeline interaction at least 44 logical pixels high', (
    tester,
  ) async {
    await tester.pumpWidget(
      _localized(
        Scaffold(
          body: CompactionEventTile(
            snapshot: CompactionEventSnapshot(
              sessionId: 'session-1',
              compactionId: 'cmp-touch-target',
              status: EventStatus.error,
              trigger: CompactionTriggerKind.overflow,
              failureReason: 'projection_still_over_budget',
            ),
          ),
        ),
      ),
    );

    expect(tester.getSize(find.byType(InkWell)).height, greaterThanOrEqualTo(44));
  });

  testWidgets('tap and keyboard focus expose the same redacted details', (
    tester,
  ) async {
    const details =
        'Before compaction: 80,000 tokens (80.0%)\n'
        'After compaction: 20,000 tokens (20.0%)\n'
        'Context reclaimed: 60,000 tokens (75.0%)\n'
        'Retained tail: ~5,000 tokens\n'
        'Context window: 100,000 tokens\n'
        'Failure: Context history remains over budget after pruning.\n'
        'Next action: Shorten earlier messages or start a new session.';
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: CompactionEventTile(
            snapshot: CompactionEventSnapshot(
              sessionId: 'session-1',
              compactionId: 'cmp-details',
              status: EventStatus.error,
              trigger: CompactionTriggerKind.overflow,
              contextWindowTokens: 100000,
              estimatedRequestTokensBefore: 80000,
              estimatedRequestTokensAfter: 20000,
              retainedTailTokens: 5000,
              startedAt: DateTime.utc(2026, 8, 29, 2),
              completedAt: DateTime.utc(2026, 8, 29, 2, 0, 2),
              durationMs: 2000,
              failureReason: 'projection_still_over_budget',
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(InkWell));
    await tester.pump();
    expect(find.text(details), findsOneWidget);
    expect(find.textContaining('N/A'), findsNothing);
    expect(find.textContaining('summary'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    await mouse.moveTo(tester.getCenter(find.byType(InkWell)));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text(details), findsOneWidget);

    await mouse.moveTo(Offset.zero);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    tester.binding.focusManager.primaryFocus?.unfocus();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(find.text(details), findsOneWidget);
  });

  testWidgets('only the centered label opens details, not the divider row', (
    tester,
  ) async {
    await tester.pumpWidget(
      _localized(
        Scaffold(
          body: SizedBox(
            width: 800,
            child: CompactionEventTile(
              snapshot: CompactionEventSnapshot(
                sessionId: 'session-1',
                compactionId: 'cmp-hit-target',
                status: EventStatus.done,
                trigger: CompactionTriggerKind.auto,
                contextWindowTokens: 400000,
              ),
            ),
          ),
        ),
      ),
    );

    final row = find.byType(CompactionEventTile);
    final rowRect = tester.getRect(row);
    await tester.tapAt(Offset(rowRect.left + 20, rowRect.center.dy));
    await tester.pump();
    expect(find.textContaining('Context window: 400,000 tokens'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('compaction-label-cmp-hit-target')),
    );
    await tester.pump();
    expect(find.textContaining('Context window: 400,000 tokens'), findsOneWidget);
  });

  testWidgets('renders all terminal labels without narrow-layout overflow', (
    tester,
  ) async {
    final cases = <(EventStatus, CompactionTriggerKind, String)>[
      (
        EventStatus.running,
        CompactionTriggerKind.manual,
        'Context compacting',
      ),
      (
        EventStatus.running,
        CompactionTriggerKind.auto,
        'Auto context compacting',
      ),
      (
        EventStatus.done,
        CompactionTriggerKind.manual,
        'Context compacted',
      ),
      (
        EventStatus.done,
        CompactionTriggerKind.auto,
        'Auto context compacted',
      ),
      (
        EventStatus.error,
        CompactionTriggerKind.manual,
        'Context compaction failed',
      ),
      (
        EventStatus.error,
        CompactionTriggerKind.overflow,
        'Auto context compaction failed',
      ),
      (
        EventStatus.cancelled,
        CompactionTriggerKind.manual,
        'Context compaction cancelled',
      ),
      (
        EventStatus.cancelled,
        CompactionTriggerKind.auto,
        'Auto context compaction cancelled',
      ),
    ];

    for (final (status, trigger, label) in cases) {
      await tester.pumpWidget(
        _localized(
          Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 280,
                child: CompactionEventTile(
                  snapshot: CompactionEventSnapshot(
                    sessionId: 'session-1',
                    compactionId: 'cmp-$label',
                    status: status,
                    trigger: trigger,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text(label), findsOneWidget);
      expect(tester.takeException(), isNull);
      if (status != EventStatus.running) {
        expect(find.byType(CircularProgressIndicator), findsNothing);
      }
    }
  });

  testWidgets('supports large text on a narrow timeline', (tester) async {
    await tester.pumpWidget(
      _localized(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 280,
                child: CompactionEventTile(
                  snapshot: CompactionEventSnapshot(
                    sessionId: 'session-1',
                    compactionId: 'cmp-large-text',
                    status: EventStatus.error,
                    trigger: CompactionTriggerKind.overflow,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Auto context compaction failed'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(InkWell)).height, greaterThanOrEqualTo(44));
  });

  testWidgets('displays thinking capability rejection with explanatory feedback', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: CompactionEventTile(
            snapshot: const CompactionEventSnapshot(
              sessionId: 'session-1',
              compactionId: 'cmp-thinking-unsupported',
              status: EventStatus.error,
              trigger: CompactionTriggerKind.manual,
              failureStage: 'preparation',
              failureCause: 'thinking_capability_unsupported',
              failureReason: 'summarization_failed',
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(InkWell));
    await tester.pump();
    expect(
      find.text(
        'Failure: Selected thinking mode is not supported by the active model or route.\n'
        'Next action: Select a supported thinking mode or route and try again.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('displays provider timeout with actionable feedback', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: CompactionEventTile(
            snapshot: const CompactionEventSnapshot(
              sessionId: 'session-1',
              compactionId: 'cmp-timeout',
              status: EventStatus.error,
              trigger: CompactionTriggerKind.auto,
              failureStage: 'provider',
              failureCause: 'timeout',
              failureReason: 'summarization_failed',
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byType(InkWell));
    await tester.pump();
    expect(
      find.text(
        'Failure: Provider timed out during context summarization.\n'
        'Next action: Check network connection or try again.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('displays Arabic localized failure and next action', (tester) async {
    late AppLocalizations arabicL10n;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            arabicL10n = AppLocalizations.of(context)!;
            return const Scaffold(
              body: CompactionEventTile(
                snapshot: CompactionEventSnapshot(
                  sessionId: 'session-1',
                  compactionId: 'cmp-ar',
                  status: EventStatus.error,
                  trigger: CompactionTriggerKind.manual,
                  failureStage: 'preparation',
                  failureCause: 'thinking_capability_unsupported',
                ),
              ),
            );
          },
        ),
      ),
    );

    expect(arabicL10n.localeName, 'ar');
    await tester.tap(find.byType(InkWell));
    await tester.pump();
    // Expectations derive from the localization system: the root contract
    // forbids Arabic literals in handwritten Dart, including tests.
    expect(
      find.text(
        '${arabicL10n.compactionFailurePrefix(arabicL10n.compactionFailureThinkingUnsupported)}\n'
        '${arabicL10n.compactionNextActionPrefix(arabicL10n.compactionActionThinkingUnsupported)}',
      ),
      findsOneWidget,
    );
  });

  testWidgets('renders the cancelled labels through the Arabic localization', (
    tester,
  ) async {
    late AppLocalizations arabicL10n;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            arabicL10n = AppLocalizations.of(context)!;
            return const Scaffold(
              body: Column(
                children: [
                  CompactionEventTile(
                    snapshot: CompactionEventSnapshot(
                      sessionId: 'session-1',
                      compactionId: 'cmp-ar-manual',
                      status: EventStatus.cancelled,
                      trigger: CompactionTriggerKind.manual,
                    ),
                  ),
                  CompactionEventTile(
                    snapshot: CompactionEventSnapshot(
                      sessionId: 'session-1',
                      compactionId: 'cmp-ar-auto',
                      status: EventStatus.cancelled,
                      trigger: CompactionTriggerKind.auto,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );

    expect(arabicL10n.localeName, 'ar');
    // Expectations derive from the localization system: the root contract
    // forbids Arabic literals in handwritten Dart, including tests.
    expect(find.text(arabicL10n.contextCompactionCancelled), findsOneWidget);
    expect(find.text(arabicL10n.autoContextCompactionCancelled), findsOneWidget);
    expect(find.text('Context compaction cancelled'), findsNothing);
  });

  testWidgets('renders every timeline state and trigger label in Arabic', (
    tester,
  ) async {
    late AppLocalizations arabicL10n;
    final cases =
        <(EventStatus, CompactionTriggerKind, String Function(AppLocalizations))>[
          (EventStatus.running, CompactionTriggerKind.manual, (l) => l.contextCompacting),
          (EventStatus.running, CompactionTriggerKind.auto, (l) => l.autoContextCompacting),
          (EventStatus.done, CompactionTriggerKind.manual, (l) => l.contextCompacted),
          (EventStatus.done, CompactionTriggerKind.auto, (l) => l.autoContextCompacted),
          (EventStatus.error, CompactionTriggerKind.manual, (l) => l.contextCompactionFailed),
          (EventStatus.error, CompactionTriggerKind.overflow, (l) => l.autoContextCompactionFailed),
          (EventStatus.cancelled, CompactionTriggerKind.manual, (l) => l.contextCompactionCancelled),
          (EventStatus.cancelled, CompactionTriggerKind.auto, (l) => l.autoContextCompactionCancelled),
        ];

    for (final (status, trigger, label) in cases) {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) {
              arabicL10n = AppLocalizations.of(context)!;
              return Scaffold(
                body: CompactionEventTile(
                  snapshot: CompactionEventSnapshot(
                    sessionId: 'session-1',
                    compactionId: 'cmp-ar-${trigger.name}-${status.name}',
                    status: status,
                    trigger: trigger,
                  ),
                ),
              );
            },
          ),
        ),
      );

      expect(arabicL10n.localeName, 'ar');
      expect(find.text(label(arabicL10n)), findsOneWidget);
    }

    final triggerLabels = <CompactionTriggerKind, String>{
      CompactionTriggerKind.manual: arabicL10n.compactionTriggerManual,
      CompactionTriggerKind.auto: arabicL10n.compactionTriggerAuto,
      CompactionTriggerKind.overflow: arabicL10n.compactionTriggerOverflow,
    };
    final semanticsHandle = tester.ensureSemantics();
    for (final entry in triggerLabels.entries) {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) {
              arabicL10n = AppLocalizations.of(context)!;
              return Scaffold(
                body: CompactionEventTile(
                  snapshot: CompactionEventSnapshot(
                    sessionId: 'session-1',
                    compactionId: 'cmp-ar-trigger-${entry.key.name}',
                    status: EventStatus.done,
                    trigger: entry.key,
                  ),
                ),
              );
            },
          ),
        ),
      );

      final node = tester.getSemantics(
        find.byKey(
          ValueKey('compaction-label-cmp-ar-trigger-${entry.key.name}'),
        ),
      );
      final timelineLabel = entry.key == CompactionTriggerKind.manual
          ? arabicL10n.contextCompacted
          : arabicL10n.autoContextCompacted;
      expect(
        node.label,
        startsWith('$timelineLabel, ${entry.value}'),
        reason: 'the trigger label must follow the timeline label',
      );
    }
    semanticsHandle.dispose();
  });
}

Widget _localized(Widget home) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: home,
);
