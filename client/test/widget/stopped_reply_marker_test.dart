import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/stopped_reply_marker.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

CanonicalEvent _answer({required Map<String, dynamic>? metadata}) =>
    CanonicalEvent(
      id: 'answer_step-1',
      kind: EventKind.finalAnswer,
      status: EventStatus.done,
      text: 'the part already shown',
      timestamp: DateTime.utc(2026, 12, 30),
      runId: 'run-1',
      modelStepId: 'step-1',
      metadata: metadata,
    );

Future<void> _pumpEvent(
  WidgetTester tester,
  CanonicalEvent event, {
  required Locale locale,
}) =>
    tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: EventTile(key: const ValueKey('event-tile'), event: event),
          ),
        ),
      ),
    );

void main() {
  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets(
      'a stopped reply shows its muted outlined mark (${locale.languageCode})',
      (tester) async {
        await _pumpEvent(
          tester,
          _answer(metadata: const {'stopped': true}),
          locale: locale,
        );
        await tester.pump();

        final l10n = lookupAppLocalizations(locale);
        expect(find.text('the part already shown'), findsOneWidget);
        expect(find.text(l10n.replyStoppedHere), findsOneWidget);

        final marker = find.byType(StoppedReplyMarker);
        expect(marker, findsOneWidget);
        final icon = tester.widget<Icon>(
          find.descendant(of: marker, matching: find.byType(Icon)),
        );
        expect(icon.icon, Icons.stop_outlined);
        expect(icon.size, lessThanOrEqualTo(14));
        // A statement, never a control: nothing that paints a background,
        // reacts to a press or hover, offers a tooltip, or takes focus.
        for (final control in const [
          Material,
          InkWell,
          InkResponse,
          Tooltip,
          FocusableActionDetector,
          IconButton,
          GestureDetector,
        ]) {
          expect(
            find.descendant(of: marker, matching: find.byType(control)),
            findsNothing,
            reason: '$control must not wrap the stopped mark',
          );
        }
      },
    );
  }

  testWidgets('an ordinary answer shows no stopped mark', (tester) async {
    await _pumpEvent(tester, _answer(metadata: null), locale: const Locale('en'));
    await tester.pump();

    expect(find.text('the part already shown'), findsOneWidget);
    expect(find.byType(StoppedReplyMarker), findsNothing);
  });

  testWidgets('the stopped mark wraps inside a narrow bubble', (tester) async {
    const locale = Locale('en');
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: 120,
            child: EventTile(
              key: const ValueKey('event-tile'),
              event: _answer(metadata: const {'stopped': true}),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(
      find.text(lookupAppLocalizations(locale).replyStoppedHere),
      findsOneWidget,
    );
  });
}
