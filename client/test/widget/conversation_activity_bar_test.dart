import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:sanad_client/core/theme/app_themes.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_activity_bar.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_surface.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_status_bar.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/background_tasks_status_indicator.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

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
      // The bar touches the composer: no gap, and nothing hidden behind it.
      expect(barRect.bottom, closeTo(composerRect.top, 0.01));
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

  testWidgets('two or more drafts show the attachment count on an idle status bar', (tester) async {
    final clock = ValueNotifier<DateTime>(DateTime.utc(2026, 1, 1, 12));
    addTearDown(clock.dispose);
    Widget bar(int? count) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ConversationStatusBar(
          clock: clock,
          messages: const [],
          activityEligible: false,
          executionSnapshot: null,
          attachmentCount: count,
        ),
      ),
    );

    await tester.pumpWidget(bar(1));
    expect(find.byKey(const Key('conversation_status_bar')), findsNothing);

    await tester.pumpWidget(bar(3));
    expect(find.byKey(const Key('conversation_status_bar')), findsOneWidget);
    expect(find.byKey(const Key('conversation_attachment_count')), findsOneWidget);
    expect(find.text('3 attachments'), findsOneWidget);
    expect(find.byIcon(Symbols.attach_file), findsOneWidget);
  });

  testWidgets('the attachment count sits at the row end and localizes in Arabic', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 700);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationActivityBar(
            key: const Key('bar_under_test'),
            random: _FakeRandom(0),
            attachmentCount: 3,
          ),
        ),
      ),
    );
    await tester.pump();

    final count = find.byKey(const Key('conversation_attachment_count'));
    expect(find.text('3 مرفقات'), findsOneWidget);
    final barRect = tester.getRect(find.byKey(const Key('bar_under_test')));
    final activityRect = tester.getRect(find.byKey(const Key('conversation_activity_text')));
    final countRect = tester.getRect(count);
    // Reading direction is right to left: the row end is the physical left.
    expect(countRect.left - barRect.left, closeTo(15, 1));
    expect(countRect.right, lessThanOrEqualTo(activityRect.left));
    expect(countRect.right, lessThanOrEqualTo(barRect.right));
    expect(tester.takeException(), isNull);
  });

  testWidgets('elapsed label advances from the authoritative running baseline', (tester) async {
    final baseline = DateTime.utc(2026, 1, 1, 12);
    final clock = ValueNotifier(baseline);
    addTearDown(clock.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationActivityBar(
            clock: clock,
            executionSnapshot: SessionExecutionSnapshot(
              sessionId: 's1',
              state: SessionExecutionState.running,
              workItemId: 'w1',
              requestId: null,
              revision: 1,
              updatedAt: null,
              elapsedMs: 98000,
              baselineReceivedAt: baseline,
            ),
          ),
        ),
      ),
    );

    final label = find.byKey(const Key('conversation_activity_elapsed'));
    expect(tester.widget<Text>(label).data, '1m 38s');
    clock.value = baseline.add(const Duration(seconds: 1));
    await tester.pump();
    expect(tester.widget<Text>(label).data, '1m 39s');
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

  // The bar must read as the composer's own surface grown upward: the shared
  // fill, outline, blur and top radius, square bottom corners, no bottom
  // edge of its own, and its bottom flush with the composer's top.
  for (final (name, theme) in [
    ('light', AppThemes.light),
    ('dark', AppThemes.dark),
    ('midnight', AppThemes.midnight),
    ('sepia', AppThemes.sepia),
  ]) {
    for (final (stateName, bar) in <(String, Widget)>[
      ('working', const ConversationActivityBar(key: Key('bar_under_test'), random: _FakeRandom(0))),
      (
        'waiting',
        const ConversationActivityBar(
          key: Key('bar_under_test'),
          showActivity: false,
          waitingIndicator: Text('pill', key: Key('pill_under_test')),
        ),
      ),
      (
        'background only',
        const ConversationActivityBar(
          key: Key('bar_under_test'),
          showActivity: false,
          waitingCount: 0,
          waitingIndicator: Text('pill', key: Key('pill_under_test')),
        ),
      ),
    ]) {
      testWidgets('bar shares the composer surface in $name while $stateName', (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Column(
                children: [
                  bar,
                  const ComposerSurface(key: Key('composer_under_test'), child: SizedBox(height: 40)),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        BoxDecoration surfaceOf(Finder finder) => tester.widget<Container>(finder).decoration! as BoxDecoration;
        final barSurface = surfaceOf(find.byKey(const Key('conversation_activity_bar_surface')));
        final composerSurface = surfaceOf(
          find.descendant(of: find.byKey(const Key('composer_under_test')), matching: find.byType(Container)).first,
        );
        final scheme = theme.colorScheme;

        // One owner of the fill: the bar paints exactly the composer's fill.
        expect(barSurface.color, composerSurface.color);
        expect(barSurface.color, ComposerSurface.fill(scheme));

        // Top corners take the composer's top radius; the bottom stays square.
        const topRadius = BorderRadius.only(
          topLeft: Radius.circular(26),
          topRight: Radius.circular(26),
        );
        expect(barSurface.borderRadius, topRadius);
        expect(
          tester
              .widget<ClipRRect>(
                find.descendant(of: find.byKey(const Key('bar_under_test')), matching: find.byType(ClipRRect)).first,
              )
              .borderRadius,
          topRadius,
        );

        // The composer's top edge is the seam: no bottom edge of its own.
        final border = barSurface.border! as Border;
        expect(border.bottom.width, 0);
        for (final side in [border.top, border.left, border.right]) {
          expect(side.color, scheme.outline.withValues(alpha: ComposerSurface.outlineAlpha));
          expect(side.width, 1.0);
        }

        // Flush against the composer: touching, nothing behind it.
        final barRect = tester.getRect(find.byKey(const Key('bar_under_test')));
        final composerRect = tester.getRect(find.byKey(const Key('composer_under_test')));
        expect(barRect.bottom, closeTo(composerRect.top, 0.01));
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('bar is solid without blur exactly like the composer', (tester) async {
    final scheme = AppThemes.dark.colorScheme;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemes.dark,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
          body: Column(
            children: [
              ConversationActivityBar(
                key: Key('bar_under_test'),
                random: _FakeRandom(0),
                showComposerBlur: false,
              ),
              ComposerSurface(
                blur: false,
                translucent: false,
                child: SizedBox(height: 40),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    final barSurface =
        tester.widget<Container>(find.byKey(const Key('conversation_activity_bar_surface'))).decoration!
            as BoxDecoration;
    expect(barSurface.color, scheme.surface);
    expect(barSurface.color, ComposerSurface.fill(scheme, translucent: false));
    expect(find.byType(GlassBackdropFilter), findsNothing);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('bar height follows its content at double text size in ${locale.languageCode}', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 700);
      addTearDown(tester.view.reset);
      final snapshot = SessionExecutionSnapshot(
        sessionId: 's1',
        state: SessionExecutionState.running,
        workItemId: 'w1',
        requestId: null,
        revision: 1,
        updatedAt: null,
        elapsedMs: 98000,
        baselineReceivedAt: DateTime.utc(2026, 1, 1, 12),
      );
      Future<Rect> pumpBar(double scale) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            theme: AppThemes.dark,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topCenter,
                child: ConversationActivityBar(
                  key: const Key('bar_under_test'),
                  random: const _FakeRandom(0),
                  executionSnapshot: snapshot,
                  now: () => DateTime.utc(2026, 1, 1, 12),
                  waitingIndicator: const BackgroundTasksStatusIndicator(runningCount: 2, waitingCount: 3),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        return tester.getRect(find.byKey(const Key('bar_under_test')));
      }

      final normalRect = await pumpBar(1);
      final doubledRect = await pumpBar(2);

      // The bar grows with its content instead of clipping it.
      expect(doubledRect.height, greaterThan(normalRect.height));
      for (final key in const [
        Key('conversation_activity_text'),
        Key('conversation_activity_elapsed'),
        Key('background_tasks_status_indicator'),
      ]) {
        final rect = tester.getRect(find.byKey(key));
        expect(doubledRect.contains(rect.topLeft), isTrue, reason: '$key top inside the bar');
        expect(doubledRect.contains(rect.bottomRight), isTrue, reason: '$key bottom inside the bar');
      }
      expect(tester.takeException(), isNull);
    });
  }
}
