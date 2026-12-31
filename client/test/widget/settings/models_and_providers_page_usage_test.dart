import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/models_page_widgets.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/provider_manage_page.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/providers_page.dart';
import 'package:sanad_client/features/settings/data/provider_page_client.dart';

import '../../helpers/pump_app.dart';
import 'support/models_page_fixtures.dart';

/// Scripted usage answers for the Models and Providers list (card 796).
class _UsageSetup extends FakeProviderSetup {
  _UsageSetup({required super.instances});

  final Map<String, bool> support = {};
  final Map<String, ProviderUsageResultDto> results = {};
  final List<String> getCalls = [];
  final List<List<String>> supportCalls = [];
  Completer<void>? gate;
  final Set<String> hangIds = {};
  Map<String, ProviderUsageResultDto> Function(DeviceConfig? agent)? resultForAgent;
  void Function()? onRemoved;

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async {
    supportCalls.add(List.of(providerInstanceIds));
    return ProviderUsageSupportDto(
      support: {
        for (final id in providerInstanceIds) id: support[id] ?? false,
      },
    );
  }

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    getCalls.add(providerInstanceId);
    if (hangIds.contains(providerInstanceId)) {
      await Completer<void>().future;
    }
    if (gate != null) await gate!.future;
    final byAgent = resultForAgent?.call(agent);
    final result = byAgent?[providerInstanceId] ?? results[providerInstanceId];
    if (result == null) throw StateError('no usage script for $providerInstanceId');
    return result;
  }

  @override
  Future<void> removeInstance({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async {
    instances.removeWhere((entry) => entry['id'] == providerInstanceId);
    onRemoved?.call();
  }
}

ProviderUsageWindowDto _win(String type, double remaining, Duration reset) => ProviderUsageWindowDto(
  type: type,
  label: type,
  remainingPercent: remaining,
  resetAt: DateTime.now().add(reset),
);

ProviderUsageResultDto _avail(String id, List<ProviderUsageWindowDto> windows) => ProviderUsageResultDto(
  status: 'available',
  providerInstanceId: id,
  snapshot: ProviderUsageSnapshotDto(
    providerInstanceId: id,
    providerTemplateId: 'tpl',
    source: 'test',
    fetchedAt: DateTime.now().toUtc(),
    windows: windows,
  ),
);

Map<String, dynamic> _sanadRow() => providerJson(
  id: 'sanad',
  kind: 'built_in',
  name: 'Sanad',
  templateId: '',
  place: 'inside_sanad',
  state: 'ready',
  installedModels: 2,
  abilities: const [
    {'ability': 'transcription', 'enabled': true, 'executable': true},
  ],
);

Map<String, dynamic> _payload(List<Map<String, dynamic>> providers) {
  final page = pageJson();
  page['providers'] = providers;
  return modelsPayload(page: page);
}

List<Map<String, dynamic>> _normalProviders() => [
  _sanadRow(),
  providerJson(
    id: 'go',
    name: 'OpenCode Go',
    place: 'cloud',
    state: 'ready',
    defaultModel: 'deepseek-v4.1-flash',
    isDefault: true,
  ),
  providerJson(
    id: 'work',
    name: 'ChatGPT Work',
    place: 'cloud',
    state: 'ready',
    accountLabel: 'work@example.com',
  ),
  providerJson(
    id: 'personal',
    name: 'ChatGPT Personal',
    place: 'cloud',
    state: 'ready',
    accountLabel: 'me@example.com',
  ),
  providerJson(
    id: 'ollama',
    name: 'Ollama',
    templateId: 'ollama',
    place: 'local',
    state: 'ready',
  ),
];

_UsageSetup _normalSetup() {
  final setup = _UsageSetup(instances: instanceJsons());
  setup.support.addAll({'go': true, 'work': true, 'personal': true});
  setup.results['go'] = _avail('go', [
    _win('session', 97, const Duration(hours: 4)),
    _win('weekly', 51, const Duration(days: 3)),
    _win('monthly', 62, const Duration(days: 18, hours: 5)),
  ]);
  setup.results['work'] = _avail('work', [
    _win('session', 25, const Duration(hours: 1)),
    _win('weekly', 88, const Duration(days: 5)),
  ]);
  setup.results['personal'] = _avail('personal', [
    _win('session', 0, const Duration(hours: 2)),
    _win('weekly', 14, const Duration(days: 2)),
  ]);
  return setup;
}

Key _bar(String id, String type) => Key('provider_usage_panel_bar_${id}_$type');
Key _window(String id, String type) => Key('provider_usage_panel_window_${id}_$type');
Key _percent(String id, String type) => Key('provider_usage_panel_percent_${id}_$type');

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump();
  }
}

void main() {
  for (final width in [360.0, 402.0, 1100.0]) {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('usage windows at ${width.toInt()} $locale', (tester) async {
        final setup = _normalSetup();
        await pumpModelsPage(
          tester,
          payload: _payload(_normalProviders()),
          setup: setup,
          locale: locale,
          size: Size(width, 2400),
        );
        await _settle(tester);

        // The sentence above the list, only because usage is shown.
        final note = locale == const Locale('ar')
            ? 'نسبة الاستهلاك هي المتبقي، وبجانبها موعد إعادة الضبط.'
            : 'The percent is what is left, with the reset time beside it';
        expect(find.text(note), findsOneWidget);
        expect(
          find.byKey(const Key('models_usage_remaining_note')),
          findsOneWidget,
        );

        for (final type in ['session', 'weekly', 'monthly']) {
          expect(find.byKey(_window('go', type)), findsOneWidget);
        }
        for (final type in ['session', 'weekly']) {
          expect(find.byKey(_window('work', type)), findsOneWidget);
          expect(find.byKey(_window('personal', type)), findsOneWidget);
        }
        expect(find.text('97%'), findsOneWidget);
        expect(find.text('62%'), findsOneWidget);
        expect(find.text('0%'), findsOneWidget);
        expect(find.text('14%'), findsOneWidget);

        // Every bar starts and ends at the same place, two or three windows.
        final bars = [
          for (final id in ['go', 'work', 'personal'])
            for (final type in ['session', 'weekly', 'monthly'])
              if (find.byKey(_bar(id, type)).evaluate().isNotEmpty) tester.getRect(find.byKey(_bar(id, type))),
        ];
        expect(bars.length, 7);
        for (final rect in bars.skip(1)) {
          expect(rect.left, closeTo(bars.first.left, 0.5));
          expect(rect.right, closeTo(bars.first.right, 0.5));
        }

        // Unsupported provider shows nothing for usage.
        expect(find.byKey(_window('ollama', 'session')), findsNothing);
        expect(find.byKey(_window('sanad', 'session')), findsNothing);

        // One request per supported provider; support asked once.
        expect(setup.getCalls.toSet(), {'go', 'work', 'personal'});
        expect(setup.getCalls.length, 3);
        expect(setup.supportCalls.length, 1);

        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('percent colours follow the Manage limits', (tester) async {
    await pumpModelsPage(
      tester,
      payload: _payload(_normalProviders()),
      setup: _normalSetup(),
      size: const Size(1100, 2400),
    );
    await _settle(tester);
    Color percentColor(String id, String type) => tester.widget<Text>(find.byKey(_percent(id, type))).style!.color!;
    final error = Theme.of(
      tester.element(find.byKey(_window('personal', 'session'))),
    ).colorScheme.error;
    expect(percentColor('personal', 'session'), error); // 0% red
    expect(
      percentColor('personal', 'weekly'),
      const Color(0xFFB45309),
    ); // 14% amber (light theme of pumpTestApp)
    final normal = percentColor('go', 'session');
    expect(normal, isNot(error));
    expect(normal, isNot(const Color(0xFFB45309)));
    expect(tester.takeException(), isNull);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('attention states $locale', (tester) async {
      final setup = _UsageSetup(instances: instanceJsons());
      setup.support.addAll({'work': true, 'kimi': true});
      setup.results['work'] = const ProviderUsageResultDto(
        status: 'auth_required',
        providerInstanceId: 'work',
      );
      setup.results['kimi'] = const ProviderUsageResultDto(
        status: 'failed',
        providerInstanceId: 'kimi',
      );
      final providers = [
        _sanadRow(),
        providerJson(
          id: 'work',
          name: 'ChatGPT Work',
          place: 'cloud',
          state: 'needs_auth',
          accountLabel: 'work@example.com',
        ),
        providerJson(
          id: 'groq',
          name: 'Groq',
          place: 'cloud',
          state: 'draft',
        ),
        providerJson(
          id: 'kimi',
          name: 'Kimi',
          place: 'cloud',
          state: 'ready',
          defaultModel: 'kimi-k3',
        ),
        providerJson(
          id: 'ollama',
          name: 'Ollama',
          templateId: 'ollama',
          place: 'local',
          state: 'ready',
        ),
      ];
      await pumpModelsPage(
        tester,
        payload: _payload(providers),
        setup: setup,
        locale: locale,
        size: const Size(402, 2400),
      );
      await _settle(tester);
      final ar = locale == const Locale('ar');
      expect(find.text(ar ? 'انتهى تسجيل الدخول' : 'Sign-in ended'), findsOneWidget);
      expect(find.text(ar ? 'الإعداد لم يكتمل' : 'Setup is not complete'), findsOneWidget);
      expect(
        find.text(ar ? 'تعذر تحميل الاستهلاك.' : 'Usage could not be loaded.'),
        findsOneWidget,
      );
      // No usage row shows yet, so no sentence above the list.
      expect(find.byKey(const Key('models_usage_remaining_note')), findsNothing);
      // Row actions carry Relink / Complete (existing provider.state mapping).
      expect(
        find.descendant(
          of: find.byKey(ModelsPageKeys.providerRow('work')),
          matching: find.text(ar ? 'إعادة الربط' : 'Relink'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(ModelsPageKeys.providerRow('groq')),
          matching: find.text(ar ? 'إكمال' : 'Complete'),
        ),
        findsOneWidget,
      );
      // Unsupported ready provider: no attention line, no usage.
      expect(
        find.byKey(Key('models_provider_attention_ollama')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);

      // Retry in blue refetches only that provider and then shows windows.
      setup.results['kimi'] = _avail('kimi', [
        _win('session', 77, const Duration(hours: 3)),
      ]);
      final retry = find.byKey(const Key('models_provider_usage_retry_kimi'));
      expect(retry, findsOneWidget);
      final ButtonStyle? retryStyle = tester.widget<TextButton>(retry).style;
      final Color? retryColor = retryStyle?.foregroundColor?.resolve(<WidgetState>{});
      expect(retryColor, isNotNull);
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await _settle(tester);
      expect(find.byKey(_window('kimi', 'session')), findsOneWidget);
      expect(find.text('77%'), findsOneWidget);
      expect(setup.getCalls.where((id) => id == 'kimi').length, 2);
      expect(setup.getCalls.where((id) => id == 'work').length, 1);
      expect(
        find.byKey(const Key('models_usage_remaining_note')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('eight providers, one never answers', (tester) async {
    final setup = _UsageSetup(instances: instanceJsons());
    final providers = <Map<String, dynamic>>[_sanadRow()];
    final ids = ['go', 'work', 'personal', 'kimi', 'groq', 'openai', 'ollama'];
    for (final id in ids) {
      providers.add(
        providerJson(
          id: id,
          name: 'Provider $id',
          place: 'cloud',
          state: 'ready',
        ),
      );
      setup.support[id] = true;
      setup.results[id] = _avail(id, [
        _win('session', 50, const Duration(hours: 2)),
      ]);
    }
    setup.hangIds.add('kimi');
    await pumpModelsPage(
      tester,
      payload: _payload(providers),
      setup: setup,
      size: const Size(402, 3000),
    );
    await _settle(tester);
    for (final id in ids.where((id) => id != 'kimi')) {
      expect(find.byKey(_window(id, 'session')), findsOneWidget, reason: id);
    }
    expect(find.byKey(_window('kimi', 'session')), findsNothing);
    expect(find.byKey(const Key('models_usage_remaining_note')), findsOneWidget);
    expect(setup.getCalls.length, ids.length);

    // Rebuilds and resizes issue no new requests.
    tester.view.physicalSize = const Size(1100, 3000);
    await tester.pump();
    await _settle(tester);
    tester.view.physicalSize = const Size(402, 3000);
    await tester.pump();
    await _settle(tester);
    expect(setup.getCalls.length, ids.length);
    expect(setup.supportCalls.length, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('device changed while usage loads shows no foreign numbers', (
    tester,
  ) async {
    final setup = _UsageSetup(instances: instanceJsons());
    setup.support.addAll({'go': true});
    setup.gate = Completer<void>();
    ProviderUsageResultDto forPercent(double value) => _avail('go', [_win('session', value, const Duration(hours: 2))]);
    setup.resultForAgent = (agent) => {
      'go': forPercent(agent?.id == 'dev-2' ? 88 : 11),
    };
    Future<void> pumpFor(DeviceConfig device) async {
      tester.view.physicalSize = const Size(402, 1600);
      tester.view.devicePixelRatio = 1.0;
      await pumpTestApp(
        tester,
        child: ProvidersPage(
          key: const ValueKey('usage-device-page'),
          device: device,
          pageClient: ProviderPageClient(
            FakeModelsCommands(response: _payload(_normalProviders())),
          ),
          settingsClient: FakeModelsSettings(),
          providerSetupClient: setup,
        ),
      );
      await _settle(tester);
    }

    await pumpFor(modelsPageDevice);
    expect(find.text('11%'), findsNothing);
    await pumpFor(
      DeviceConfig(
        id: 'dev-2',
        name: 'Other Mac',
        hardwareId: 'hw-2',
        isOnline: true,
      ),
    );
    setup.gate!.complete();
    setup.gate = null;
    await _settle(tester);
    expect(find.text('88%'), findsOneWidget);
    expect(find.text('11%'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('back from Manage after relink shows usage, after delete row goes', (
    tester,
  ) async {
    final setup = _UsageSetup(
      instances: [
        {
          'id': 'work',
          'template_id': 'openai-codex',
          'display_name': 'ChatGPT Work',
          'protocol': 'openai_compatible',
          'auth_method': 'device_code',
          'base_url': null,
          'default_model': 'gpt-6.2-sol',
          'status': 'needs_auth',
          'is_default': false,
          'config_revision': 1,
          'credential_revision': 1,
          'credential': {'account_label': 'work@example.com'},
        },
      ],
    );
    setup.support['work'] = true;
    setup.results['work'] = const ProviderUsageResultDto(
      status: 'auth_required',
      providerInstanceId: 'work',
    );
    final workRow = providerJson(
      id: 'work',
      name: 'ChatGPT Work',
      place: 'cloud',
      state: 'needs_auth',
      accountLabel: 'work@example.com',
    );
    final readyRow = providerJson(
      id: 'work',
      name: 'ChatGPT Work',
      place: 'cloud',
      state: 'ready',
      accountLabel: 'work@example.com',
    );
    final result = await pumpModelsPage(
      tester,
      payload: _payload([_sanadRow(), workRow]),
      setup: setup,
      size: const Size(402, 2000),
    );
    await _settle(tester);
    expect(find.text('Sign-in ended'), findsOneWidget);

    // Open Manage, relink succeeds there, come back.
    await tester.tap(find.byKey(ModelsPageKeys.providerAction('work')));
    await _settle(tester);
    expect(find.byType(ProviderManagePage), findsOneWidget);
    setup.results['work'] = _avail('work', [
      _win('session', 66, const Duration(hours: 2)),
    ]);
    result.commands.response = _payload([_sanadRow(), readyRow]);
    await tester.tap(find.byKey(ProviderManageKeys.back));
    await _settle(tester);
    expect(find.text('Sign-in ended'), findsNothing);
    expect(find.byKey(_window('work', 'session')), findsOneWidget);
    expect(find.text('66%'), findsOneWidget);

    // Delete from Manage; the row is gone on return.
    setup.onRemoved = () {
      result.commands.response = _payload([_sanadRow()]);
    };
    await tester.tap(find.byKey(ModelsPageKeys.providerAction('work')));
    await _settle(tester);
    await tester.ensureVisible(find.byKey(ProviderManageKeys.deleteButton));
    await tester.tap(find.byKey(ProviderManageKeys.deleteButton));
    await _settle(tester);
    await tester.tap(find.byKey(ProviderManageKeys.deleteConfirm));
    await _settle(tester);
    expect(find.byKey(ModelsPageKeys.providerRow('work')), findsNothing);
    expect(find.byKey(_window('work', 'session')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('reset time is one rounded unit at 360 $locale', (tester) async {
      final setup = _UsageSetup(instances: instanceJsons());
      final deltas = [
        const Duration(hours: 23, minutes: 40),
        const Duration(hours: 47),
        const Duration(hours: 71),
        const Duration(minutes: 59),
        const Duration(days: 17, hours: 23),
      ];
      final providers = <Map<String, dynamic>>[_sanadRow()];
      for (var i = 0; i < deltas.length; i++) {
        final id = 'r$i';
        providers.add(
          providerJson(
            id: id,
            name: 'Reset $id',
            place: 'cloud',
            state: 'ready',
          ),
        );
        setup.support[id] = true;
        setup.results[id] = _avail(id, [_win('session', 50, deltas[i])]);
      }
      await pumpModelsPage(
        tester,
        payload: _payload(providers),
        setup: setup,
        locale: locale,
        size: const Size(360, 2400),
      );
      await _settle(tester);
      final expected = locale == const Locale('ar')
          ? ['بعد يوم', 'بعد يومين', 'بعد 3 أيام', 'بعد 59 دقيقة', 'بعد 18 يوماً']
          : ['In 1 d', 'In 2 d', 'In 3 d', 'In 59 min', 'In 18 d'];
      for (final text in expected) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      // One unit only: no combined days+hours remainder anywhere.
      expect(find.textContaining('23'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('wide row blocks stand in the vertical middle', (tester) async {
    await pumpModelsPage(
      tester,
      payload: _payload(_normalProviders()),
      setup: _normalSetup(),
      size: const Size(1100, 2400),
    );
    await _settle(tester);
    for (final id in ['go', 'work']) {
      final row = tester.getRect(find.byKey(ModelsPageKeys.providerRow(id)));
      final action = tester.getRect(find.byKey(ModelsPageKeys.providerAction(id)));
      expect(
        action.center.dy,
        closeTo(row.center.dy, 3),
        reason: '$id action centred',
      );
      final usage = tester.getRect(find.byKey(ModelsPageKeys.providerUsage(id)));
      expect(
        usage.center.dy,
        closeTo(row.center.dy, 3),
        reason: '$id usage centred',
      );
    }
    // The name block is centred too, not pinned to the row top: with three
    // window lines making the row tall, the name sits well below the top
    // edge and near the row's vertical middle.
    final row = tester.getRect(find.byKey(ModelsPageKeys.providerRow('go')));
    final name = tester.getRect(find.text('OpenCode Go'));
    expect(name.center.dy - row.top, greaterThan(24));
    expect(
      (name.center.dy - row.center.dy).abs(),
      lessThan(20),
      reason: 'name block near the vertical middle',
    );
    expect(tester.takeException(), isNull);
  });
}
