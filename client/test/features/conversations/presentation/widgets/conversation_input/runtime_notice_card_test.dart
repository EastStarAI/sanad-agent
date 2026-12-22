import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/runtime_notice_card.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  Widget host(
    RuntimeNotice notice, {
    VoidCallback? onStop,
    VoidCallback? onRetry,
    VoidCallback? onChangeProvider,
  }) => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Builder(
        builder: (context) => RuntimeNoticeCard(
          notice: notice,
          borderColor: const Color(0xFF888888),
          inputBgColor: const Color(0xFFFFFFFF),
          dimTextColor: const Color(0xFF555555),
          onStop: onStop,
          onRetry: onRetry,
          onChangeProvider: onChangeProvider,
        ),
      ),
    ),
  );

  RuntimeNotice usageWindowNotice({
    required String status,
    DateTime? resumeAt,
  }) => RuntimeNotice(
    sessionId: 'session-1',
    status: status,
    reason: 'rate_limit',
    title: 'Usage limit reached',
    message: 'The ChatGPT usage limit is reached.',
    resumeAt: resumeAt,
    waitKind: RuntimeNotice.usageResetWaitKind,
  );

  /// The locale-aware time the card renders: locale time on the same local
  /// day, locale medium date and time otherwise.
  String expectedTime(BuildContext context, DateTime at) {
    final local = at.toLocal();
    final now = DateTime.now();
    final material = MaterialLocalizations.of(context);
    final time = material.formatTimeOfDay(
      TimeOfDay.fromDateTime(local),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final sameDay =
        local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
    return sameDay ? time : '${material.formatMediumDate(local)} $time';
  }

  testWidgets('a waiting usage window shows the absolute reset time', (
    tester,
  ) async {
    final resetAt = DateTime.now().add(const Duration(hours: 5));
    await tester.pumpWidget(
      host(usageWindowNotice(status: 'waiting', resumeAt: resetAt)),
    );
    await tester.pump();
    final context = tester.element(find.byType(RuntimeNoticeCard));

    expect(
      find.textContaining(
        'Retry scheduled for ${expectedTime(context, resetAt)}',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Continuing automatically'), findsNothing);
  });

  testWidgets('a blocked usage window says the limit resets at that time', (
    tester,
  ) async {
    final resetAt = DateTime.now().add(const Duration(hours: 5));
    await tester.pumpWidget(
      host(usageWindowNotice(status: 'blocked', resumeAt: resetAt)),
    );
    await tester.pump();
    final context = tester.element(find.byType(RuntimeNoticeCard));

    expect(
      find.textContaining(
        'Limit resets at ${expectedTime(context, resetAt)}',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Continuing automatically'), findsNothing);
  });

  testWidgets('a future reset uses the locale medium date, not d/M', (
    tester,
  ) async {
    final resetAt = DateTime.now().add(const Duration(days: 2, hours: 5));
    await tester.pumpWidget(
      host(usageWindowNotice(status: 'waiting', resumeAt: resetAt)),
    );
    await tester.pump();
    final context = tester.element(find.byType(RuntimeNoticeCard));
    final local = resetAt.toLocal();
    final mediumDate = MaterialLocalizations.of(
      context,
    ).formatMediumDate(local);

    expect(
      find.textContaining('Retry scheduled for $mediumDate'),
      findsOneWidget,
      reason: 'the date follows the active locale, not a fixed d/M pattern',
    );
  });

  testWidgets('a rejected reset renders no fabricated deadline', (tester) async {
    await tester.pumpWidget(host(usageWindowNotice(status: 'blocked')));
    await tester.pump();

    expect(find.textContaining('Limit resets at'), findsNothing);
    expect(find.textContaining('Retry scheduled for'), findsNothing);
  });

  testWidgets(
    'every provider-failure class renders Retry and it dispatches',
    (tester) async {
      // The action lists the Agent publishes for each failure class after the
      // O3 rule: Retry is present for every class while the turn is parked.
      const actionSets = <String, List<String>>{
        'auth': ['stop', 'changeProvider', 'openProviderSettings', 'retry'],
        'billing': ['stop', 'changeProvider', 'openProviderSettings', 'retry'],
        'rate_limit': ['stop', 'changeProvider', 'retry'],
        'invalid_request': ['stop', 'changeProvider', 'retry'],
        'timeout': ['stop', 'retry', 'changeProvider'],
        'unknown': ['stop', 'retry', 'changeProvider'],
        'content_policy': ['stop', 'retry'],
      };
      for (final entry in actionSets.entries) {
        var retries = 0;
        await tester.pumpWidget(
          host(
            RuntimeNotice(
              sessionId: 'session-1',
              requestId: 'req-1',
              status: 'blocked',
              reason: entry.key,
              title: 'Failure',
              actions: entry.value,
            ),
            onRetry: () => retries++,
          ),
        );
        await tester.pump();

        expect(
          find.text('Retry'),
          findsOneWidget,
          reason: '${entry.key} must show Retry',
        );
        await tester.tap(find.text('Retry'));
        expect(retries, 1, reason: '${entry.key} Retry dispatches once');
      }
    },
  );

  testWidgets('every notice action is tappable through its stable key', (
    tester,
  ) async {
    var stops = 0;
    var retries = 0;
    var providerChanges = 0;
    await tester.pumpWidget(
      host(
        const RuntimeNotice(
          sessionId: 'session-1',
          requestId: 'req-1',
          status: 'blocked',
          reason: 'auth',
          title: 'Authentication failed',
          actions: ['stop', 'change_provider', 'retry'],
        ),
        onStop: () => stops++,
        onRetry: () => retries++,
        onChangeProvider: () => providerChanges++,
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('runtime_notice_retry')), findsOneWidget);
    expect(find.byKey(const Key('runtime_notice_stop')), findsOneWidget);
    expect(
      find.byKey(const Key('runtime_notice_change_provider')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('runtime_notice_retry')));
    await tester.tap(find.byKey(const Key('runtime_notice_stop')));
    await tester.tap(find.byKey(const Key('runtime_notice_change_provider')));

    expect(retries, 1);
    expect(stops, 1);
    expect(providerChanges, 1);
  });

  testWidgets('an ordinary retry wait keeps its continuing countdown', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        RuntimeNotice(
          sessionId: 'session-1',
          status: 'waiting',
          reason: 'rate_limit',
          title: 'Too many requests',
          message: 'Wait or switch provider.',
          resumeAt: DateTime.now().add(const Duration(seconds: 45)),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Continuing automatically in'), findsOneWidget);
    expect(find.textContaining('Retry scheduled for'), findsNothing);
  });

  testWidgets('a compaction-owned wait renders the existing Stop and Change provider actions', (
    tester,
  ) async {
    var stopped = 0;
    var changed = 0;
    await tester.pumpWidget(
      host(
        const RuntimeNotice(
          sessionId: 'session-1',
          requestId: 'req-compaction-wait',
          status: 'waiting',
          reason: 'provider_rate_limit',
          title: 'Waiting for provider',
          retryAfterMs: 30000,
          actions: ['stop', 'change_provider'],
        ),
        onStop: () => stopped += 1,
        onChangeProvider: () => changed += 1,
      ),
    );
    await tester.pump();

    expect(find.text('Stop'), findsOneWidget);
    expect(find.text('Change Provider'), findsOneWidget);

    await tester.tap(find.text('Stop'));
    await tester.tap(find.text('Change Provider'));
    expect(stopped, 1);
    expect(changed, 1);
  });

  testWidgets('a notice with no actions renders no action chips', (tester) async {
    await tester.pumpWidget(
      host(
        const RuntimeNotice(
          sessionId: 'session-1',
          status: 'waiting',
          reason: 'provider_rate_limit',
          title: 'Waiting for provider',
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Stop'), findsNothing);
    expect(find.text('Change Provider'), findsNothing);
  });
}
