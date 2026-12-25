import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_activity_bar.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_status_bar.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/background_tasks_status_indicator.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

class _FakeRandom implements Random {
  final int fixedValue;
  const _FakeRandom(this.fixedValue);

  @override
  int nextInt(int max) => fixedValue;

  @override
  bool nextBool() => false;

  @override
  double nextDouble() => 0.0;
}

void main() {
  testWidgets('displays first line of reasoning when activity is reasoning', (tester) async {
    final reasoningEvent = CanonicalEvent(
      id: 'reasoning-1',
      kind: EventKind.reasoning,
      text: 'First line of model reasoning\nSecond line of model reasoning',
      status: EventStatus.running,
      timestamp: DateTime(2026, 1, 1),
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationActivityBar(
            activity: ConversationActivity.reasoning(reasoningEvent),
            latestDescription: 'Some tool description',
          ),
        ),
      ),
    );

    // Priority 1: reasoning first line must be displayed
    expect(find.text('First line of model reasoning'), findsOneWidget);
    expect(find.text('Some tool description'), findsNothing);
  });

  testWidgets('displays latest description when reasoning is absent', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationActivityBar(
            latestDescription: 'Opening terminal to list files',
          ),
        ),
      ),
    );

    expect(find.text('Opening terminal to list files'), findsOneWidget);
    expect(find.byKey(const Key('conversation_activity_progress')), findsOneWidget);
  });

  testWidgets('displays rotating English phrases when app locale is English', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationActivityBar(
            random: _FakeRandom(0), // 0 + 3 = 3s
          ),
        ),
      ),
    );

    expect(find.text(ConversationActivityBar.englishPhrases[0]), findsOneWidget);

    // Advance 3 seconds for phrase cycle
    await tester.pump(const Duration(seconds: 3));
    expect(find.text(ConversationActivityBar.englishPhrases[1]), findsOneWidget);
  });

  testWidgets('displays rotating Arabic phrases when app locale is Arabic', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('ar'),
        home: Scaffold(
          body: ConversationActivityBar(
            random: _FakeRandom(0), // 0 + 3 = 3s
          ),
        ),
      ),
    );

    expect(find.text(ConversationActivityBar.arabicPhrases[0]), findsOneWidget);

    // Advance 3 seconds for phrase cycle
    await tester.pump(const Duration(seconds: 3));
    expect(find.text(ConversationActivityBar.arabicPhrases[1]), findsOneWidget);
  });

  testWidgets('truncates model reasoning first line to max 7 words with ellipsis', (tester) async {
    final reasoningEvent = CanonicalEvent(
      id: 'reasoning-long',
      kind: EventKind.reasoning,
      text: 'One two three four five six seven eight nine ten\nSecond line',
      status: EventStatus.running,
      timestamp: DateTime(2026, 1, 1),
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationActivityBar(
            activity: ConversationActivity.reasoning(reasoningEvent),
          ),
        ),
      ),
    );

    expect(find.text('One two three four five six seven...'), findsOneWidget);
  });

  testWidgets('keeps the indicator beside the activity and shows it alone when idle', (tester) async {
    const indicator = Text('indicator', key: Key('test_waiting_indicator'));

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationActivityBar(waitingIndicator: indicator),
        ),
      ),
    );

    expect(find.byKey(const Key('conversation_activity_progress')), findsOneWidget);
    expect(find.byKey(const Key('conversation_activity_text')), findsOneWidget);
    expect(find.byKey(const Key('test_waiting_indicator')), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationActivityBar(
            showActivity: false,
            waitingIndicator: indicator,
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('conversation_activity_progress')), findsNothing);
    expect(find.byKey(const Key('conversation_activity_text')), findsNothing);
    expect(find.byKey(const Key('conversation_activity_elapsed')), findsNothing);
    expect(find.byKey(const Key('test_waiting_indicator')), findsOneWidget);
    expect(find.byKey(const Key('conversation_waiting_only_label')), findsOneWidget);
    expect(find.text(lookupAppLocalizations(const Locale('en')).backgroundTasksWaitingSection), findsOneWidget);
    expect(find.byIcon(Icons.front_hand_outlined), findsOneWidget);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('status bar keeps the indicator pill whole above the composer in ${locale.languageCode}', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 700);
      addTearDown(tester.view.reset);
      final clock = ValueNotifier<DateTime>(DateTime.utc(2026, 1, 1, 12));
      addTearDown(clock.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(
              children: [
                const Expanded(child: SizedBox.shrink()),
                ConversationStatusBar(
                  clock: clock,
                  messages: const [],
                  activityEligible: true,
                  executionSnapshot: null,
                  waitingIndicator: BackgroundTasksStatusIndicator(
                    runningCount: 2,
                    waitingCount: 3,
                    onTap: () {},
                  ),
                ),
                Container(
                  key: const Key('composer_placeholder'),
                  height: 64,
                  color: Colors.black,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final barRect = tester.getRect(find.byKey(const Key('conversation_status_bar')));
      final indicatorRect = tester.getRect(find.byKey(const Key('background_tasks_status_indicator')));
      final composerRect = tester.getRect(find.byKey(const Key('composer_placeholder')));
      expect(barRect.contains(indicatorRect.topLeft), isTrue);
      expect(barRect.contains(indicatorRect.bottomRight), isTrue);
      expect(indicatorRect.height, greaterThanOrEqualTo(20));
      expect(barRect.bottom, lessThanOrEqualTo(composerRect.top + 0.01));
      for (final key in const [
        Key('background_tasks_status_indicator_running_count'),
        Key('background_tasks_status_indicator_waiting_count'),
      ]) {
        final textRect = tester.getRect(find.byKey(key));
        expect(indicatorRect.contains(textRect.topLeft), isTrue);
        expect(indicatorRect.contains(textRect.bottomRight), isTrue);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a background-only idle bar shows its pill without the waiting hand or label', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationActivityBar(
            showActivity: false,
            waitingCount: 0,
            waitingIndicator: BackgroundTasksStatusIndicator(runningCount: 2, waitingCount: 0),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('background_tasks_status_indicator')), findsOneWidget);
    expect(find.byKey(const Key('conversation_waiting_only_label')), findsNothing);
    expect(find.byIcon(Icons.front_hand_outlined), findsNothing);
  });

  testWidgets('an idle bar with nothing to show stays hidden', (tester) async {
    final clock = ValueNotifier<DateTime>(DateTime.utc(2026, 1, 1, 12));
    addTearDown(clock.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationStatusBar(
            clock: clock,
            messages: const [],
            activityEligible: false,
            executionSnapshot: null,
            waitingCount: 0,
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('conversation_status_bar')), findsNothing);
    expect(find.byKey(const Key('fixed_conversation_activity_bar')), findsNothing);
  });

  test('formatElapsed keeps seconds visible across seconds, minutes, and hours', () {
    expect(ConversationActivityBar.formatElapsed(const Duration(seconds: 1)), '1s');
    expect(ConversationActivityBar.formatElapsed(const Duration(minutes: 1, seconds: 1)), '1m 1s');
    expect(ConversationActivityBar.formatElapsed(const Duration(hours: 1, minutes: 1, seconds: 1)), '1h 1m 1s');
  });

  testWidgets('the real indicator fits a 360-wide Arabic bar at double text size', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);

    Widget bar({required bool showActivity}) => MaterialApp(
      locale: const Locale('ar'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: ConversationActivityBar(
            showActivity: showActivity,
            random: const _FakeRandom(0),
            waitingIndicator: const BackgroundTasksStatusIndicator(
              runningCount: 12,
              waitingCount: 34,
            ),
          ),
        ),
      ),
    );

    // Beside the activity text.
    await tester.pumpWidget(bar(showActivity: true));
    await tester.pump();
    expect(tester.takeException(), isNull);

    // Alone on the idle bar.
    await tester.pumpWidget(bar(showActivity: false));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
