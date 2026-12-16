import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Behavioral reuse expectation that compiles against the pre-fix renderer.
///
/// A completed block must keep its rendered widget instance across streaming
/// appends to the trailing block; the old whole-document reparse rebuilds it.
void main() {
  testWidgets('completed block keeps its rendered widget across streaming appends', (
    tester,
  ) async {
    final accumulator = StreamTextAccumulator();
    final base = CanonicalEvent(
      id: 'thinking_step-1',
      kind: EventKind.thinking,
      status: EventStatus.running,
      timestamp: DateTime.utc(2026, 12, 17),
      sessionId: 'session-1',
      runId: 'run-1',
      modelStepId: 'step-1',
    );

    Future<void> pumpCurrent() {
      return tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 600,
              child: EventTile(
                key: const ValueKey('thinking_step-1'),
                event: base.copyWith(textView: accumulator.view),
              ),
            ),
          ),
        ),
      );
    }

    accumulator.append('First block.\n\nSecond block.\n\nTail ');
    await pumpCurrent();

    Finder blockOne() => find.byWidgetPredicate(
      (widget) =>
          widget is RichText && widget.text.toPlainText() == 'First block.',
    );
    Finder blockTwo() => find.byWidgetPredicate(
      (widget) =>
          widget is RichText && widget.text.toPlainText() == 'Second block.',
    );

    expect(blockOne(), findsOneWidget);
    expect(blockTwo(), findsOneWidget);
    final firstBefore = tester.widget<RichText>(blockOne());
    final secondBefore = tester.widget<RichText>(blockTwo());

    accumulator.append('one ');
    await pumpCurrent();

    expect(blockOne(), findsOneWidget);
    expect(blockTwo(), findsOneWidget);
    expect(
      identical(tester.widget<RichText>(blockOne()), firstBefore),
      isTrue,
      reason: 'completed block must not rebuild when only the tail grows',
    );
    expect(
      identical(tester.widget<RichText>(blockTwo()), secondBefore),
      isTrue,
      reason: 'completed block must not rebuild when only the tail grows',
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is RichText &&
            widget.text.toPlainText().contains('Tail one'),
      ),
      findsOneWidget,
    );
  });
}
