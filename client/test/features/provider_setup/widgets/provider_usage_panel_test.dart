import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';
import 'package:sanad_client/features/provider_setup/presentation/widgets/provider_usage_panel.dart';

const _localDeviceId = 'hardware-1';

/// Task 1282: the reset-credit and window rules that lived in the deleted
/// provider_usage_section tests, moved to the panel that now renders them
/// on the Manage page and the Models list. The widget tests seed the cubit
/// state directly so this client is never called on the wire except for an
/// explicit reset tap.
class _NoopClient implements ProviderSetupClient {
  final List<ProviderUsageResetResultDto> resetResults = [];
  final List<String?> confirmationTokens = [];
  final List<String?> creditIds = [];

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async => ProviderUsageResultDto(
    status: 'available',
    providerInstanceId: providerInstanceId,
    snapshot: ProviderUsageSnapshotDto(
      providerInstanceId: providerInstanceId,
      providerTemplateId: 'openai-codex',
      source: 'test',
      fetchedAt: DateTime.now().toUtc(),
      windows: const [],
    ),
  );

  @override
  Future<ProviderUsageResetResultDto> usageReset({
    required String providerInstanceId,
    required String idempotencyKey,
    String? confirmationToken,
    String? creditId,
    DeviceConfig? agent,
  }) async {
    confirmationTokens.add(confirmationToken);
    creditIds.add(creditId);
    return resetResults.removeAt(0);
  }

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async => ProviderUsageSupportDto(support: const {});

  @override
  noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

Widget _wrap(ProviderUsageCubit cubit, {String locale = 'en'}) {
  return MaterialApp(
    locale: Locale(locale),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: const [Locale('en'), Locale('ar')],
    home: Scaffold(
      body: BlocProvider.value(
        value: cubit,
        child: SingleChildScrollView(
          child: ProviderUsagePanel(agent: null, instanceId: 'a', cubit: cubit),
        ),
      ),
    ),
  );
}

ProviderUsageSnapshotDto _snapshot({
  List<ProviderUsageWindowDto> windows = const [
    ProviderUsageWindowDto(
      type: 'weekly',
      label: 'Weekly',
      usedPercent: 40,
      remainingPercent: 60,
    ),
  ],
  int availableResets = 0,
  int? applicableResets,
  List<ProviderUsageResetCreditDto> resetCredits = const [],
}) => ProviderUsageSnapshotDto(
  providerInstanceId: 'a',
  providerTemplateId: 'openai-codex',
  source: 'test',
  fetchedAt: DateTime.now().toUtc(),
  windows: windows,
  availableResets: availableResets,
  applicableResets: applicableResets,
  resetCredits: resetCredits,
);

ProviderUsageEntry _entry(ProviderUsageSnapshotDto snapshot) => ProviderUsageEntry(
  phase: ProviderUsagePhase.fresh,
  fetchedAt: DateTime.now(),
  result: ProviderUsageResultDto(
    status: 'available',
    providerInstanceId: 'a',
    snapshot: snapshot,
  ),
);

void main() {
  late _NoopClient client;
  late ProviderUsageCubit cubit;
  setUp(() {
    client = _NoopClient();
    cubit = ProviderUsageCubit(client: client, localDeviceId: _localDeviceId);
    addTearDown(cubit.close);
  });

  void seed(ProviderUsageEntry entry) {
    cubit.emit(cubit.state.upsertEntry(_localDeviceId, 'a', entry));
  }

  testWidgets('window labels localize by typed window type with a label '
      'fallback', (tester) async {
    seed(_entry(_snapshot(windows: const [
      ProviderUsageWindowDto(
        type: 'weekly',
        label: 'Weekly',
        usedPercent: 42,
        remainingPercent: 58,
      ),
      ProviderUsageWindowDto(
        type: 'session',
        label: 'Session',
        usedPercent: 5,
        remainingPercent: 95,
      ),
      ProviderUsageWindowDto(
        type: 'rolling',
        label: 'Rolling window',
        usedPercent: 1,
        remainingPercent: 99,
      ),
    ])));
    await tester.pumpWidget(_wrap(cubit, locale: 'ar'));
    await tester.pump();

    expect(find.text('الأسبوع'), findsOneWidget);
    expect(find.text('الجلسة'), findsOneWidget);
    expect(find.text('Weekly'), findsNothing);
    // An unknown future type still renders the daemon's label instead of
    // disappearing.
    expect(find.text('Rolling window'), findsOneWidget);
  });

  testWidgets('bar and percent show the used share, amber at 80 and red at 95', (
    tester,
  ) async {
    seed(_entry(_snapshot(windows: const [
      ProviderUsageWindowDto(type: 'session', label: 'Session', usedPercent: 30),
      ProviderUsageWindowDto(type: 'weekly', label: 'Weekly', remainingPercent: 70),
      ProviderUsageWindowDto(type: 'monthly', label: 'Monthly', usedPercent: 80),
      ProviderUsageWindowDto(type: 'extra', label: 'Extra', usedPercent: 95),
      ProviderUsageWindowDto(type: 'unknown', label: 'Unknown'),
    ])));
    await tester.pumpWidget(_wrap(cubit));
    await tester.pump();

    double barValue(String type) => tester
        .widget<LinearProgressIndicator>(
          find.byKey(Key('provider_usage_panel_bar_a_$type')),
        )
        .value!;
    String percentText(String type) => tester
        .widget<Text>(find.byKey(Key('provider_usage_panel_percent_a_$type')))
        .data!;
    Color barColor(String type) => (tester
            .widget<LinearProgressIndicator>(
              find.byKey(Key('provider_usage_panel_bar_a_$type')),
            )
            .valueColor
        as AlwaysStoppedAnimation<Color>)
        .value;

    expect(barValue('session'), 0.3);
    expect(percentText('session'), '30%');
    // Only the remaining share sent: used is derived as 100 - remaining.
    expect(barValue('weekly'), 0.3);
    expect(percentText('weekly'), '30%');
    expect(barColor('monthly'), const Color(0xFFB45309));
    expect(percentText('monthly'), '80%');
    final error = Theme.of(
      tester.element(find.byKey(const Key('provider_usage_panel_window_a_extra'))),
    ).colorScheme.error;
    expect(barColor('extra'), error);
    expect(percentText('extra'), '95%');
    // No value at all: an empty bar, never a full one.
    expect(barValue('unknown'), 0);
    expect(percentText('unknown'), '0%');
  });

  testWidgets('Refresh is disabled while a request is in flight', (
    tester,
  ) async {
    seed(
      ProviderUsageEntry(
        phase: ProviderUsagePhase.staleRefreshing,
        backgroundRefreshing: true,
        fetchedAt: DateTime.now(),
        result: ProviderUsageResultDto(
          status: 'available',
          providerInstanceId: 'a',
          snapshot: _snapshot(
            windows: const [
              ProviderUsageWindowDto(
                type: 'weekly',
                label: 'Weekly',
                usedPercent: 42.0,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpWidget(_wrap(cubit));
    await tester.pump();

    expect(find.text('Refreshing…'), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const Key('provider_usage_panel_percent_a_weekly')))
          .data,
      '42%',
    );
    final refresh = tester.widget<IconButton>(
      find.byKey(const Key('provider_usage_panel_refresh_a')),
    );
    expect(refresh.onPressed, isNull);
  });

  testWidgets(
    'reset credits stack title over a relative expiry and each row redeems itself',
    (tester) async {
      final now = DateTime.now();
      seed(_entry(_snapshot(
        availableResets: 2,
        resetCredits: [
          ProviderUsageResetCreditDto(
            expiresAt: now
                .add(const Duration(days: 2, hours: 5, minutes: 30))
                .toUtc(),
            creditId: 'credit-first',
          ),
          ProviderUsageResetCreditDto(
            expiresAt: now
                .add(const Duration(days: 10, hours: 3, minutes: 30))
                .toUtc(),
            creditId: 'credit-second',
          ),
        ],
      )));
      client.resetResults.addAll([
        const ProviderUsageResetResultDto(
          status: 'confirmation_required',
          providerInstanceId: 'a',
          message: 'Resetting now may waste this credit.',
          confirmationToken: 'confirm-first',
        ),
        const ProviderUsageResetResultDto(
          status: 'confirmation_required',
          providerInstanceId: 'a',
          message: 'Resetting now may waste this credit.',
          confirmationToken: 'confirm-second',
        ),
      ]);
      await tester.pumpWidget(_wrap(cubit));
      await tester.pump();

      expect(find.byKey(const Key('provider_usage_reset_credit_a_0')), findsOneWidget);
      expect(find.byKey(const Key('provider_usage_reset_credit_a_1')), findsOneWidget);
      expect(find.text('Reset credit'), findsNWidgets(2));
      expect(find.text('Expires in 2 d 5 h'), findsOneWidget);
      expect(find.text('Expires in 10 d 3 h'), findsOneWidget);
      expect(find.text('2 resets available'), findsNothing);
      expect(
        find.byKey(const Key('provider_usage_panel_reset_a_0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('provider_usage_panel_reset_a_1')),
        findsOneWidget,
      );

      // Pressing a row spends that row's credit, not the earliest one.
      await tester.tap(find.byKey(const Key('provider_usage_panel_reset_a_1')));
      await tester.pumpAndSettle();
      expect(client.creditIds, ['credit-second']);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('provider_usage_panel_reset_a_0')));
      await tester.pumpAndSettle();
      expect(client.creditIds, ['credit-second', 'credit-first']);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('reset credit expiry is localized in Arabic', (tester) async {
    final now = DateTime.now();
    // 2 days → the Arabic dual form; 5 days → the "few" plural form.
    seed(_entry(_snapshot(
      availableResets: 2,
      resetCredits: [
        ProviderUsageResetCreditDto(
          expiresAt: now.add(const Duration(days: 2, minutes: 30)).toUtc(),
          creditId: 'credit-dual',
        ),
        ProviderUsageResetCreditDto(
          expiresAt: now.add(const Duration(days: 5, minutes: 30)).toUtc(),
          creditId: 'credit-few',
        ),
      ],
    )));
    await tester.pumpWidget(_wrap(cubit, locale: 'ar'));
    await tester.pump();

    expect(find.text('رصيد إعادة ضبط'), findsNWidgets(2));
    expect(find.text('ينتهي بعد يومين'), findsOneWidget);
    expect(find.text('ينتهي بعد 5 أيام'), findsOneWidget);
  });

  testWidgets(
    'the combined count stays visible when the credit rows disagree with it',
    (tester) async {
      final now = DateTime.now();
      seed(_entry(_snapshot(
        // One credit is dropped while parsing, so the detail rows and
        // the authoritative count disagree.
        availableResets: 3,
        resetCredits: [
          ProviderUsageResetCreditDto(
            expiresAt: now.add(const Duration(days: 2, minutes: 30)).toUtc(),
            creditId: 'credit-first',
          ),
          ProviderUsageResetCreditDto(
            expiresAt: now.add(const Duration(days: 5, minutes: 30)).toUtc(),
            creditId: 'credit-second',
          ),
        ],
      )));
      await tester.pumpWidget(_wrap(cubit));
      await tester.pump();

      expect(find.text('3 resets available'), findsOneWidget);
      expect(
        find.byKey(const Key('provider_usage_panel_reset_count_a')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('provider_usage_reset_credit_a_0')), findsOneWidget);
      expect(find.byKey(const Key('provider_usage_reset_credit_a_1')), findsOneWidget);
      // Two rows, two actions: the count disagreement never hides a row.
      expect(find.text('Reset limits'), findsNWidgets(2));
    },
  );

  testWidgets('an inapplicable credit keeps the rows and disables every action', (
    tester,
  ) async {
    final now = DateTime.now();
    seed(_entry(_snapshot(
      availableResets: 2,
      // The credits exist and must stay visible, but the provider
      // reports that none can be applied right now.
      applicableResets: 0,
      resetCredits: [
        ProviderUsageResetCreditDto(
          expiresAt: now.add(const Duration(days: 3, minutes: 30)).toUtc(),
          creditId: 'credit-first',
        ),
        ProviderUsageResetCreditDto(
          expiresAt: now.add(const Duration(days: 6, minutes: 30)).toUtc(),
          creditId: 'credit-second',
        ),
      ],
    )));
    await tester.pumpWidget(_wrap(cubit));
    await tester.pump();

    // Both credit rows survive the inapplicable state.
    expect(find.byKey(const Key('provider_usage_reset_credit_a_0')), findsOneWidget);
    expect(find.byKey(const Key('provider_usage_reset_credit_a_1')), findsOneWidget);
    expect(
      find.text('This reset credit cannot be applied right now.'),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('provider_usage_panel_reset_blocked_a')),
      findsOneWidget,
    );

    // Every row's action is disabled, not just the first one.
    for (final key in ['provider_usage_panel_reset_a_0', 'provider_usage_panel_reset_a_1']) {
      final button = tester.widget<OutlinedButton>(find.byKey(Key(key)));
      expect(button.onPressed, isNull, reason: '$key is disabled');
    }

    // A disabled action never reaches the daemon.
    await tester.tap(find.byKey(const Key('provider_usage_panel_reset_a_0')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('provider_usage_panel_reset_a_1')));
    await tester.pump();
    expect(client.confirmationTokens, isEmpty);
    expect(client.creditIds, isEmpty);
    expect(client.resetResults, isEmpty);

    // The same hint is localized.
    await tester.pumpWidget(_wrap(cubit, locale: 'ar'));
    await tester.pumpAndSettle();
    expect(find.text('لا يمكن استخدام رصيد إعادة الضبط الآن.'), findsOneWidget);
  });

  testWidgets(
    'credits without an id fall back to the single action on the first row',
    (tester) async {
      // A previous-generation daemon sends the rows without their opaque ids.
      // Advertising a per-row action would promise a target it cannot honour,
      // so the panel keeps the original single action.
      final now = DateTime.now();
      seed(_entry(_snapshot(
        availableResets: 2,
        resetCredits: [
          ProviderUsageResetCreditDto(
            expiresAt: now.add(const Duration(days: 2)).toUtc(),
          ),
          ProviderUsageResetCreditDto(
            expiresAt: now.add(const Duration(days: 5)).toUtc(),
          ),
        ],
      )));
      client.resetResults.add(
        const ProviderUsageResetResultDto(
          status: 'confirmation_required',
          providerInstanceId: 'a',
          message: 'Resetting now may waste this credit.',
          confirmationToken: 'confirm-a',
        ),
      );
      await tester.pumpWidget(_wrap(cubit));
      await tester.pump();

      // Both rows still render, but only the first one carries the action.
      expect(find.byKey(const Key('provider_usage_reset_credit_a_1')), findsOneWidget);
      expect(find.text('Reset limits'), findsOneWidget);
      expect(
        find.byKey(const Key('provider_usage_panel_reset_a_0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('provider_usage_panel_reset_a_1')),
        findsNothing,
      );

      // The single action keeps the original untargeted request.
      await tester.tap(find.byKey(const Key('provider_usage_panel_reset_a_0')));
      await tester.pumpAndSettle();
      expect(client.creditIds, [null]);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets('an expired credit reads Expired and cannot be redeemed', (
    tester,
  ) async {
    final now = DateTime.now();
    seed(_entry(_snapshot(
      availableResets: 1,
      // The adapter drops these; an older daemon may still send one.
      resetCredits: [
        ProviderUsageResetCreditDto(
          expiresAt: now.subtract(const Duration(hours: 1)).toUtc(),
          creditId: 'credit-stale',
        ),
      ],
    )));
    await tester.pumpWidget(_wrap(cubit));
    await tester.pump();

    // Past expiry must never read as imminent.
    expect(find.text('Expired'), findsOneWidget);
    expect(find.text('Expires in a moment'), findsNothing);

    final button = tester.widget<OutlinedButton>(
      find.byKey(const Key('provider_usage_panel_reset_a_0')),
    );
    expect(button.onPressed, isNull, reason: 'an expired credit is unspendable');
    await tester.tap(find.byKey(const Key('provider_usage_panel_reset_a_0')));
    await tester.pump();
    expect(client.creditIds, isEmpty);

    // The same fact is localized.
    await tester.pumpWidget(_wrap(cubit, locale: 'ar'));
    await tester.pumpAndSettle();
    expect(find.text('منتهٍ'), findsOneWidget);
  });

  testWidgets('reset count is conditional and Reset anyway reuses confirmation', (
    tester,
  ) async {
    seed(_entry(_snapshot(availableResets: 0)));
    await tester.pumpWidget(_wrap(cubit));
    await tester.pump();
    expect(find.text('Reset limits'), findsNothing);

    seed(_entry(_snapshot(availableResets: 2)));
    client.resetResults.addAll([
      const ProviderUsageResetResultDto(
        status: 'confirmation_required',
        providerInstanceId: 'a',
        message: 'Resetting now may waste this credit.',
        confirmationToken: 'confirm-a',
      ),
      const ProviderUsageResetResultDto(
        status: 'reset',
        providerInstanceId: 'a',
        message: 'Usage limits were reset successfully.',
      ),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('2 resets available'), findsOneWidget);
    await tester.tap(find.text('Reset limits'));
    await tester.pumpAndSettle();
    expect(find.text('Reset anyway'), findsOneWidget);
    await tester.tap(find.text('Reset anyway'));
    await tester.pumpAndSettle();

    expect(client.confirmationTokens, [null, 'confirm-a']);
  });
}
