import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/runtime_notice_card.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  Widget host(
    RuntimeNotice notice, {
    VoidCallback? onRetry,
    VoidCallback? onStop,
    VoidCallback? onChangeProvider,
    Locale? locale,
  }) => MaterialApp(
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Builder(
        builder: (context) => RuntimeNoticeCard(
          notice: notice,
          borderColor: const Color(0xFF888888),
          inputBgColor: const Color(0xFFFFFFFF),
          dimTextColor: const Color(0xFF555555),
          onRetry: onRetry,
          onStop: onStop,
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
    final sameDay = local.year == now.year && local.month == now.month && local.day == now.day;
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
          providerMessage: 'Wait or switch provider.',
          resumeAt: DateTime.now().add(const Duration(seconds: 45)),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Continuing automatically in'), findsOneWidget);
    expect(find.textContaining('Retry scheduled for'), findsNothing);
  });

  testWidgets('shows the received message as the main text with one hint', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        const RuntimeNotice(
          sessionId: 'session-1',
          requestId: 'req-1',
          status: 'blocked',
          reason: 'model_not_found',
          title: 'Model not found',
          message: 'The model "fast-1" does not exist.',
          actions: ['stop', 'change_provider', 'retry'],
        ),
        onStop: () {},
        onRetry: () {},
        onChangeProvider: () {},
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('runtime_notice_message')), findsOneWidget);
    expect(find.text('The model "fast-1" does not exist.'), findsOneWidget);
    expect(find.byKey(const Key('runtime_notice_hint')), findsOneWidget);
    expect(find.text('Choose another model or provider.'), findsOneWidget);
  });

  testWidgets('a reason without a hint shows none', (tester) async {
    await tester.pumpWidget(
      host(
        const RuntimeNotice(
          sessionId: 'session-1',
          status: 'blocked',
          reason: 'unknown',
          title: 'Error',
          message: 'Unexpected provider response.',
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Unexpected provider response.'), findsOneWidget);
    expect(find.byKey(const Key('runtime_notice_hint')), findsNothing);
  });

  testWidgets('a waiting notice shows the attempt beside the countdown', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        RuntimeNotice(
          sessionId: 'session-1',
          status: 'waiting',
          reason: 'rate_limit',
          title: 'Too many requests',
          message: 'Slow down.',
          providerMessage: 'Slow down.',
          resumeAt: DateTime.now().add(const Duration(seconds: 45)),
          retryAttempt: 2,
          retryBudget: 5,
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Continuing automatically in'), findsOneWidget);
    expect(find.byKey(const Key('runtime_notice_attempt')), findsOneWidget);
    expect(find.text('Attempt 2 of 5'), findsOneWidget);
  });

  testWidgets('a notice without attempt counters shows no attempt text', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        RuntimeNotice(
          sessionId: 'session-1',
          status: 'waiting',
          reason: 'rate_limit',
          title: 'Too many requests',
          message: 'Slow down.',
          providerMessage: 'Slow down.',
          resumeAt: DateTime.now().add(const Duration(seconds: 45)),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Continuing automatically in'), findsOneWidget);
    expect(find.byKey(const Key('runtime_notice_attempt')), findsNothing);
  });

  testWidgets(
    'an unavailable model puts Change model/provider first and keeps Retry',
    (tester) async {
      var retries = 0;
      var providerChanges = 0;
      await tester.pumpWidget(
        host(
          const RuntimeNotice(
            sessionId: 'session-1',
            requestId: 'req-1',
            status: 'blocked',
            reason: 'model_not_found',
            title: 'Model not found',
            actions: ['stop', 'change_provider', 'retry'],
          ),
          onStop: () {},
          onRetry: () => retries++,
          onChangeProvider: () => providerChanges++,
        ),
      );
      await tester.pump();

      final chipOrder = tester
          .widgetList<OutlinedButton>(find.byType(OutlinedButton))
          .map((button) => button.key)
          .toList();
      expect(chipOrder, [
        const Key('runtime_notice_change_provider'),
        const Key('runtime_notice_stop'),
        const Key('runtime_notice_retry'),
      ]);

      await tester.tap(find.byKey(const Key('runtime_notice_retry')));
      await tester.tap(find.byKey(const Key('runtime_notice_change_provider')));
      expect(retries, 1);
      expect(providerChanges, 1);
    },
  );

  testWidgets('another failure keeps the existing action order', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        const RuntimeNotice(
          sessionId: 'session-1',
          requestId: 'req-1',
          status: 'blocked',
          reason: 'timeout',
          title: 'Request timed out',
          actions: ['stop', 'retry', 'change_provider'],
        ),
        onStop: () {},
        onRetry: () {},
        onChangeProvider: () {},
      ),
    );
    await tester.pump();

    final chipOrder = tester
        .widgetList<OutlinedButton>(find.byType(OutlinedButton))
        .map((button) => button.key)
        .toList();
    expect(chipOrder, [
      const Key('runtime_notice_stop'),
      const Key('runtime_notice_retry'),
      const Key('runtime_notice_change_provider'),
    ]);
  });

  testWidgets('an attempt beyond its budget shows no attempt text', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        RuntimeNotice(
          sessionId: 'session-1',
          status: 'waiting',
          reason: 'rate_limit',
          title: 'Too many requests',
          providerMessage: 'Slow down.',
          resumeAt: DateTime.now().add(const Duration(seconds: 45)),
          retryAttempt: 6,
          retryBudget: 5,
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('runtime_notice_attempt')), findsNothing);
  });

  testWidgets('an English message stays LTR inside the Arabic card', (
    tester,
  ) async {
    const message =
        'The provider rejected this request because the model does not exist. '
        'Check the model identifier in your settings, then choose another model '
        'or provider and try again.';
    await tester.pumpWidget(
      host(
        const RuntimeNotice(
          sessionId: 'session-1',
          status: 'blocked',
          reason: 'model_not_found',
          title: 'Model not found',
          message: message,
        ),
        locale: const Locale('ar'),
      ),
    );
    await tester.pump();

    final text = tester.widget<SelectableText>(
      find.byKey(const Key('runtime_notice_message')),
    );
    expect(text.textDirection, TextDirection.ltr);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Arabic RTL renders the localized hint and attempt', (
    tester,
  ) async {
    final ar = lookupAppLocalizations(const Locale('ar'));
    await tester.pumpWidget(
      host(
        RuntimeNotice(
          sessionId: 'session-1',
          status: 'waiting',
          reason: 'rate_limit',
          title: 'Too many requests',
          providerMessage: 'Slow down.',
          resumeAt: DateTime.now().add(const Duration(seconds: 45)),
          retryAttempt: 2,
          retryBudget: 5,
        ),
        locale: const Locale('ar'),
      ),
    );
    await tester.pump();

    expect(find.text(ar.runtimeHintRateLimit), findsOneWidget);
    expect(find.text(ar.runtimeRetryAttempt(2, 5)), findsOneWidget);
  });

  testWidgets('every known reason shows its localized title in both languages', (
    tester,
  ) async {
    // English must equal the Agent's own title (RecoveryNoticeCopy) so the card
    // says the same thing in both directions; Arabic is read from the ARB.
    final ar = lookupAppLocalizations(const Locale('ar'));
    final cases = <String, (String, String Function(AppLocalizations))>{
      'auth': ('Authentication failed', (l) => l.runtimeTitleAuth),
      'billing': ('Insufficient credits', (l) => l.runtimeTitleBilling),
      'rate_limit': ('Rate limit reached', (l) => l.runtimeTitleRateLimit),
      'upstream_rate_limit': (
        'Rate limit reached',
        (l) => l.runtimeTitleRateLimit,
      ),
      'overloaded': ('Provider overloaded', (l) => l.runtimeTitleOverloaded),
      'provider_unavailable': (
        'Provider unavailable',
        (l) => l.runtimeTitleProviderUnavailable,
      ),
      'timeout': ('Request timed out', (l) => l.runtimeTitleTimeout),
      'network_error': ('Connection failed', (l) => l.runtimeTitleNetwork),
      'tls_certificate': ('SSL certificate error', (l) => l.runtimeTitleTls),
      'context_overflow': (
        'Context too long',
        (l) => l.runtimeTitleContextOverflow,
      ),
      'payload_too_large': (
        'Request too large',
        (l) => l.runtimeTitlePayloadTooLarge,
      ),
      'invalid_request': ('Invalid request', (l) => l.runtimeTitleInvalidRequest),
      'model_not_found': ('Model not found', (l) => l.runtimeTitleModelNotFound),
      'model_unavailable': (
        'Model unavailable',
        (l) => l.runtimeTitleModelUnavailable,
      ),
      'content_policy_blocked': (
        'Blocked by content policy',
        (l) => l.runtimeTitleContentPolicy,
      ),
      'tool_runtime_error': (
        'Tool execution failed',
        (l) => l.runtimeTitleToolRuntime,
      ),
      'local_runtime_error': (
        'Runtime error',
        (l) => l.runtimeTitleLocalRuntime,
      ),
      'storage_full': ('Storage full', (l) => l.runtimeTitleStorageFull),
      'empty_reply': ('Empty reply', (l) => l.runtimeTitleEmptyReply),
    };
    for (final entry in cases.entries) {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        await tester.pumpWidget(
          host(
            RuntimeNotice(
              sessionId: 'session-1',
              status: 'blocked',
              reason: entry.key,
              title: 'Agent title',
            ),
            locale: locale,
          ),
        );
        await tester.pump();
        final expected = locale.languageCode == 'ar'
            ? entry.value.$2(ar)
            : entry.value.$1;
        expect(
          find.text(expected),
          findsOneWidget,
          reason: '${entry.key} in ${locale.languageCode}',
        );
      }
    }
  });

  testWidgets('an unmapped reason keeps the Agent title as sent', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        const RuntimeNotice(
          sessionId: 'session-1',
          status: 'blocked',
          reason: 'unknown',
          title: 'OpenCodeGo Error',
        ),
        locale: const Locale('ar'),
      ),
    );
    await tester.pump();

    expect(find.text('OpenCodeGo Error'), findsOneWidget);
  });

  testWidgets('the provider name stays as sent inside the localized title', (
    tester,
  ) async {
    final ar = lookupAppLocalizations(const Locale('ar'));
    await tester.pumpWidget(
      host(
        const RuntimeNotice(
          sessionId: 'session-1',
          status: 'blocked',
          reason: 'provider_unavailable',
          title: 'OpenCodeGo Provider unavailable',
          providerDisplayName: 'OpenCodeGo',
        ),
        locale: const Locale('ar'),
      ),
    );
    await tester.pump();

    expect(
      find.text(ar.runtimeTitleWithProvider('OpenCodeGo', ar.runtimeTitleProviderUnavailable)),
      findsOneWidget,
    );
  });

  testWidgets('an old payload keeps the Agent text and adds no sentence', (
    tester,
  ) async {
    // Same shape an older Agent sends: no provider_message, the retry sentence
    // inside message, counters beside it.
    final notice = RuntimeNotice.fromJson({
      'session_id': 'session-1',
      'status': 'waiting',
      'reason': 'rate_limit',
      'title': 'Rate limit reached',
      'message': 'Too many requests. Retrying automatically in 30s (attempt 1 of 3).',
      'resume_at': DateTime.now()
          .add(const Duration(seconds: 30))
          .toUtc()
          .toIso8601String(),
      'retry_attempt': 1,
      'retry_budget': 3,
    });
    await tester.pumpWidget(host(notice, locale: const Locale('ar')));
    await tester.pump();

    expect(
      find.textContaining('Retrying automatically in 30s (attempt 1 of 3).'),
      findsOneWidget,
      reason: 'the Agent text is shown as it is',
    );
    expect(find.textContaining('Continuing automatically in'), findsNothing);
    expect(find.byKey(const Key('runtime_notice_attempt')), findsNothing);
    expect(find.byKey(const Key('runtime_notice_gave_up')), findsNothing);
  });

  testWidgets('the countdown uses plural-aware Arabic units', (tester) async {
    final ar = lookupAppLocalizations(const Locale('ar'));
    final resumeAt = DateTime.now().add(
      const Duration(seconds: 8, milliseconds: 500),
    );
    await tester.pumpWidget(
      host(
        RuntimeNotice(
          sessionId: 'session-1',
          status: 'waiting',
          reason: 'overloaded',
          title: 'Provider overloaded',
          message: 'Busy.',
          providerMessage: 'Busy.',
          resumeAt: resumeAt,
          retryAttempt: 1,
          retryBudget: 5,
        ),
        locale: const Locale('ar'),
      ),
    );
    await tester.pump();

    expect(
      find.textContaining(
        ar.runtimeContinuingIn(ar.runtimeDurationSeconds(8)),
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(
      host(
        RuntimeNotice(
          sessionId: 'session-1',
          status: 'waiting',
          reason: 'overloaded',
          title: 'Provider overloaded',
          message: 'Busy.',
          providerMessage: 'Busy.',
          resumeAt: DateTime.now().add(
            const Duration(seconds: 90, milliseconds: 500),
          ),
          retryAttempt: 2,
          retryBudget: 5,
        ),
        locale: const Locale('ar'),
      ),
    );
    await tester.pump();

    expect(
      find.textContaining(
        ar.runtimeContinuingIn(ar.runtimeDurationMinutesSeconds(1, 30)),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a restored retry keeps its last attempt (5 of 5)', (
    tester,
  ) async {
    final ar = lookupAppLocalizations(const Locale('ar'));
    final notice = RuntimeNotice.fromJson({
      'session_id': 'session-1',
      'status': 'waiting',
      'reason': 'timeout',
      'title': 'Request timed out',
      'message': 'The request took too long. Retrying automatically in 20s (attempt 5 of 5).',
      'provider_message': 'The request took too long.',
      'resume_at': DateTime.now()
          .add(const Duration(seconds: 20))
          .toUtc()
          .toIso8601String(),
      'retry_attempt': 5,
      'retry_budget': 5,
    });
    await tester.pumpWidget(host(notice, locale: const Locale('ar')));
    await tester.pump();

    expect(
      find.text(ar.runtimeRetryAttemptLast(5, 5)),
      findsOneWidget,
      reason: 'a restored ladder is still the last attempt, not a new one',
    );
    expect(find.textContaining('(attempt 5 of 5)'), findsNothing);
  });

  testWidgets('an exhausted retry says it gave up, in both languages', (
    tester,
  ) async {
    final ar = lookupAppLocalizations(const Locale('ar'));
    final notice = RuntimeNotice.fromJson({
      'session_id': 'session-1',
      'status': 'blocked',
      'reason': 'provider_unavailable',
      'title': 'Provider unavailable',
      'message': 'Down. Automatic retry gave up after 5 attempts; retry manually or choose another provider.',
      'provider_message': 'Down.',
      'retry_attempt': 5,
      'retry_budget': 5,
    });
    await tester.pumpWidget(host(notice, locale: const Locale('ar')));
    await tester.pump();

    expect(find.text(ar.runtimeRetryGaveUp(5)), findsOneWidget);
    expect(
      find.textContaining('Automatic retry gave up'),
      findsNothing,
      reason: 'the English sentence inside the Agent text is not shown twice',
    );

    await tester.pumpWidget(host(notice, locale: const Locale('en')));
    await tester.pump();

    expect(
      find.text(
        'Automatic retry gave up after 5 attempts; retry manually or choose '
        'another provider.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a parked turn never promises another automatic attempt', (
    tester,
  ) async {
    final en = lookupAppLocalizations(const Locale('en'));
    for (final (reason, hint) in [
      ('overloaded', en.runtimeHintOverloaded),
      ('rate_limit', en.runtimeHintRateLimit),
      ('upstream_rate_limit', en.runtimeHintRateLimit),
    ]) {
      for (final (status, shown) in [
        ('waiting', findsOneWidget),
        ('blocked', findsNothing),
      ]) {
        final notice = RuntimeNotice.fromJson({
          'session_id': 'session-1',
          'status': status,
          'reason': reason,
          'title': 'Busy',
          'message': 'Busy.',
          'provider_message': 'Busy.',
          'retry_attempt': 5,
          'retry_budget': 5,
        });
        await tester.pumpWidget(host(notice, locale: const Locale('en')));
        await tester.pump();

        expect(find.text(hint), shown, reason: '$reason while $status');
      }
    }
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

  testWidgets(
    'model_unavailable shows title, hint, countdown 1 of 1, then Change first',
    (tester) async {
      for (final locale in const [Locale('en'), Locale('ar')]) {
        final l10n = lookupAppLocalizations(locale);
        await tester.pumpWidget(
          host(
            RuntimeNotice(
              sessionId: 'session-1',
              requestId: 'req-1',
              status: 'waiting',
              reason: 'model_unavailable',
              title: 'OpenCodeGo Model unavailable',
              message:
                  'Upstream request failed: Model is unavailable.\n\nRetrying automatically in 2s (attempt 1 of 1).',
              providerMessage: 'Upstream request failed: Model is unavailable.',
              providerDisplayName: 'OpenCodeGo',
              resumeAt: DateTime.now().add(const Duration(seconds: 2)),
              retryAttempt: 1,
              retryBudget: 1,
              actions: const ['stop', 'change_provider'],
            ),
            locale: locale,
            onStop: () {},
            onChangeProvider: () {},
          ),
        );
        await tester.pump();

        expect(
          find.text(
            l10n.runtimeTitleWithProvider(
              'OpenCodeGo',
              l10n.runtimeTitleModelUnavailable,
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.text('Upstream request failed: Model is unavailable.'),
          findsOneWidget,
        );
        expect(find.text(l10n.runtimeHintModelUnavailable), findsOneWidget);
        expect(find.text(l10n.runtimeRetryAttemptLast(1, 1)), findsOneWidget);

        var retries = 0;
        var providerChanges = 0;
        await tester.pumpWidget(
          host(
            const RuntimeNotice(
              sessionId: 'session-1',
              requestId: 'req-1',
              status: 'blocked',
              reason: 'model_unavailable',
              title: 'OpenCodeGo Model unavailable',
              message: 'Fallback notice message',
              providerMessage: 'Upstream request failed: Model is unavailable.',
              providerDisplayName: 'OpenCodeGo',
              retryAttempt: 1,
              retryBudget: 1,
              actions: ['stop', 'change_provider', 'retry'],
            ),
            locale: locale,
            onStop: () {},
            onRetry: () => retries++,
            onChangeProvider: () => providerChanges++,
          ),
        );
        await tester.pump();

        expect(
          find.text('Upstream request failed: Model is unavailable.'),
          findsOneWidget,
        );
        expect(find.text('Fallback notice message'), findsNothing);
        final change = find.byKey(const Key('runtime_notice_change_provider'));
        final retry = find.byKey(const Key('runtime_notice_retry'));
        expect(find.text(l10n.changeModelOrProvider), findsOneWidget);
        final chipOrder = tester
            .widgetList<OutlinedButton>(find.byType(OutlinedButton))
            .map((button) => button.key)
            .toList();
        expect(chipOrder, [
          const Key('runtime_notice_change_provider'),
          const Key('runtime_notice_stop'),
          const Key('runtime_notice_retry'),
        ]);
        expect(
          tester.getCenter(change).dx,
          locale.languageCode == 'ar'
              ? greaterThan(tester.getCenter(retry).dx)
              : lessThan(tester.getCenter(retry).dx),
        );
        await tester.tap(change);
        await tester.tap(retry);
        expect(providerChanges, 1);
        expect(retries, 1);
      }
    },
  );

  testWidgets(
    'an older Client receiving an unknown token still shows a sensible card',
    (tester) async {
      // Simulates an older Client that does not recognize the new reason token.
      await tester.pumpWidget(
        host(
          RuntimeNotice.fromJson({
            'session_id': 'session-1',
            'request_id': 'req-1',
            'status': 'blocked',
            'reason': 'future_model_unavailable_token',
            'title': 'OpenCodeGo Model unavailable',
            'message': 'Upstream request failed: Model is unavailable.',
            'provider_message': 'Upstream request failed: Model is unavailable.',
            'retry_attempt': 1,
            'retry_budget': 1,
            'actions': ['stop', 'change_provider', 'retry'],
          }),
          locale: const Locale('ar'),
          onStop: () {},
          onRetry: () {},
          onChangeProvider: () {},
        ),
      );
      await tester.pump();

      expect(find.text('OpenCodeGo Model unavailable'), findsOneWidget);
      expect(
        find.text('Upstream request failed: Model is unavailable.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('runtime_notice_hint')), findsNothing);
      expect(find.byKey(const Key('runtime_notice_change_provider')), findsOneWidget);
      expect(find.byKey(const Key('runtime_notice_retry')), findsOneWidget);
      expect(find.byKey(const Key('runtime_notice_stop')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a newer Client receiving an older Agent token shows a sensible card',
    (tester) async {
      // Simulates an older Agent that still emits provider_unavailable for a
      // "Model is unavailable." body.
      final l10n = lookupAppLocalizations(const Locale('en'));
      await tester.pumpWidget(
        host(
          RuntimeNotice.fromJson({
            'session_id': 'session-1',
            'request_id': 'req-1',
            'status': 'blocked',
            'reason': 'provider_unavailable',
            'title': 'OpenCodeGo Provider unavailable',
            'message': 'Upstream request failed: Model is unavailable.',
            'provider_message': 'Upstream request failed: Model is unavailable.',
            'provider_display_name': 'OpenCodeGo',
            'retry_attempt': 5,
            'retry_budget': 5,
            'actions': ['stop', 'retry', 'change_provider'],
          }),
          onStop: () {},
          onRetry: () {},
          onChangeProvider: () {},
        ),
      );
      await tester.pump();

      expect(
        find.text('OpenCodeGo Provider unavailable'),
        findsOneWidget,
      );
      expect(
        find.text('Upstream request failed: Model is unavailable.'),
        findsOneWidget,
      );
      expect(find.text(l10n.runtimeHintProviderUnavailable), findsOneWidget);
      expect(find.byKey(const Key('runtime_notice_change_provider')), findsOneWidget);
      expect(find.byKey(const Key('runtime_notice_retry')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('overloaded card offers Change Provider when advertised', (
    tester,
  ) async {
    var changed = 0;
    await tester.pumpWidget(
      host(
        const RuntimeNotice(
          sessionId: 'session-1',
          requestId: 'req-1',
          status: 'blocked',
          reason: 'overloaded',
          title: 'Provider overloaded',
          providerMessage: 'The server is overloaded.',
          actions: ['stop', 'change_provider', 'retry'],
        ),
        onStop: () {},
        onRetry: () {},
        onChangeProvider: () => changed++,
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('runtime_notice_change_provider')), findsOneWidget);
    await tester.tap(find.byKey(const Key('runtime_notice_change_provider')));
    expect(changed, 1);
  });
}
