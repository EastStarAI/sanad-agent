// `ComposerModelChip` must work outside the conversation composer: a caller
// supplies the state and receives the pick, so the schedule form reuses it
// instead of forking the model selector.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_model_chip.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/model_picker_dialog.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_cubit.dart';
import 'package:sanad_client/utils/app_platform.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

const _providerId = 'provider-instance-1';
const _modelId = 'gpt-4o';
final _agent = DeviceConfig(id: 'agent-1', name: 'SanadAgent', isOnline: true);

void main() {
  late _FakeProviderClient client;
  late ProviderUsageCubit usageCubit;

  setUp(() async {
    await getIt.reset();
    client = _FakeProviderClient();
    getIt.registerSingleton<ProviderSetupClient>(client);
    usageCubit = ProviderUsageCubit(localDeviceId: 'hardware-1', client: client);
    getIt.registerSingleton<ProviderUsageCubit>(usageCubit);
  });

  tearDown(() async {
    await usageCubit.close();
    await getIt.reset();
  });

  Widget chip({
    DeviceConfig? agent,
    String? providerId = _providerId,
    String? modelId = _modelId,
    required void Function(String providerId, String modelId) onModelSelected,
    bool inComposerRow = true,
  }) {
    return MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Center(
          child: ComposerModelChip(
            activeAgent: agent ?? _agent,
            providerId: providerId,
            modelId: modelId,
            contextUsage: null,
            session: null,
            dimTextColor: Colors.black54,
            chipBgColor: Colors.grey.shade200,
            borderColor: Colors.grey,
            onModelSelected: onModelSelected,
            inComposerRow: inComposerRow,
          ),
        ),
      ),
    );
  }

  testWidgets('renders the composer key and the caller route with no conversation cubits', (tester) async {
    // The chip tolerates a deployment without the shared usage owner, exactly
    // as the composer does today.
    await getIt.unregister<ProviderUsageCubit>();

    await tester.pumpWidget(chip(onModelSelected: (_, _) {}));
    await tester.pump();

    // Same key the composer's model selector carries.
    expect(find.byKey(const Key('model_selector_btn')), findsOneWidget);
    // No session and no usage catalog: the model stays on top and the
    // humanized provider id sits under it.
    expect(find.text('gpt-4o'), findsOneWidget);
    expect(find.text('Provider Instance 1'), findsOneWidget);
  });

  testWidgets('shared chip keeps the schedule editor single-line layout on a wide screen', (tester) async {
    await getIt.unregister<ProviderUsageCubit>();
    AppPlatform.overrideIsMobile = false;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    await tester.pumpWidget(chip(inComposerRow: false, onModelSelected: (_, _) {}));
    expect(find.text('Provider Instance 1 | gpt-4o'), findsOneWidget);
  });

  testWidgets('long model name keeps its characters left to right and cuts at the end', (tester) async {
    await getIt.unregister<ProviderUsageCubit>();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 130,
                child: ComposerModelChip(
                  inComposerRow: true,
                  activeAgent: _agent,
                  providerId: _providerId,
                  modelId: 'deepseek-v4.1-flash',
                  contextUsage: null,
                  session: null,
                  dimTextColor: Colors.black54,
                  chipBgColor: Colors.grey.shade200,
                  borderColor: Colors.grey,
                  onModelSelected: (_, _) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final modelText = find.text('deepseek-v4.1-flash');
    expect(modelText, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(modelText);
    expect(paragraph.textDirection, TextDirection.ltr);
    expect(paragraph.didExceedMaxLines, isTrue, reason: 'the long model name truncates inside the chip');
    expect(tester.getSize(find.byKey(const Key('model_selector_btn'))).width, lessThanOrEqualTo(130));
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows Select model when the caller holds no route', (tester) async {
    await tester.pumpWidget(
      chip(providerId: null, modelId: null, onModelSelected: (_, _) {}),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('model_selector_btn')), findsOneWidget);
    expect(find.text('Select model'), findsOneWidget);
  });

  testWidgets('selecting a model calls onModelSelected with the provider instance and model', (tester) async {
    final picks = <(String, String)>[];
    await tester.pumpWidget(chip(onModelSelected: (providerId, modelId) => picks.add((providerId, modelId))));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('model_selector_btn')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('o3-mini'));
    await tester.pumpAndSettle();

    expect(picks, [(_providerId, 'o3-mini')]);
    expect(client.recentRecords, [(_providerId, 'o3-mini')]);
  });

  testWidgets('a device change closes the picker and the next pick writes the bound device', (tester) async {
    final picks = <(String, String)>[];
    final agentB = DeviceConfig(id: 'agent-2', name: 'Other', isOnline: true);
    await tester.pumpWidget(chip(onModelSelected: (providerId, modelId) => picks.add((providerId, modelId))));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('model_selector_btn')));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsOneWidget);

    await tester.pumpWidget(
      chip(agent: agentB, onModelSelected: (providerId, modelId) => picks.add((providerId, modelId))),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsNothing);
    expect(picks, isEmpty);
    expect(client.recentRecords, isEmpty);

    await tester.tap(find.byKey(const Key('model_selector_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('o3-mini'));
    await tester.pumpAndSettle();
    expect(picks, [(_providerId, 'o3-mini')]);
    expect(client.recentRecords, [(_providerId, 'o3-mini')]);
    expect(client.recentAgents, [agentB]);
  });

  testWidgets('removing the chip while the picker is open closes it without an exception', (tester) async {
    await tester.pumpWidget(chip(onModelSelected: (_, _) {}));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('model_selector_btn')));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsOneWidget);

    // The button goes away (its dispose nulls the device scope the open
    // window listens to) while the window is still on screen.
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ModelPickerDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a device change also closes a confirmation nested above the picker', (tester) async {
    final picks = <(String, String)>[];
    final agentB = DeviceConfig(id: 'agent-2', name: 'Other', isOnline: true);
    await tester.pumpWidget(chip(onModelSelected: (p, m) => picks.add((p, m))));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('model_selector_btn')));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerDialog), findsOneWidget);

    final pickerContext = tester.element(find.byType(ModelPickerDialog));
    unawaited(
      showDialog<bool>(
        context: pickerContext,
        builder: (_) => const AlertDialog(key: Key('nested_confirm'), title: Text('Confirm?')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nested_confirm')), findsOneWidget);

    await tester.pumpWidget(chip(agent: agentB, onModelSelected: (p, m) => picks.add((p, m))));
    await tester.pumpAndSettle();

    expect(find.byType(ModelPickerDialog), findsNothing);
    expect(find.byKey(const Key('nested_confirm')), findsNothing);
    expect(find.byKey(const Key('model_selector_btn')), findsOneWidget, reason: 'the route below the picker is never popped');
    expect(picks, isEmpty);
    expect(client.recentRecords, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('provider usage progress and display name follow the caller provider id', (tester) async {
    client.usage = ProviderUsageResultDto(
      status: 'available',
      providerInstanceId: _providerId,
      snapshot: ProviderUsageSnapshotDto(
        providerInstanceId: _providerId,
        providerTemplateId: 'openai',
        source: 'test',
        fetchedAt: DateTime.utc(2026, 1, 1),
        windows: const [
          ProviderUsageWindowDto(type: 'five_hour', label: '5h', usedPercent: 50),
        ],
      ),
    );
    client.support = ProviderUsageSupportDto(support: {_providerId: true});

    await tester.pumpWidget(chip(onModelSelected: (_, _) {}));
    await tester.pumpAndSettle();

    // The daemon-owned display name replaces the humanized provider id once
    // the shared usage owner has loaded it for the caller's device.
    expect(find.text('gpt-4o'), findsOneWidget);
    expect(find.text('Provider One'), findsOneWidget);

    final progress = tester.widgetList<FractionallySizedBox>(find.byType(FractionallySizedBox));
    expect(progress, isNotEmpty, reason: 'a supported provider with a visible snapshot shows its usage fill');
    expect(progress.first.widthFactor, 0.5);
  });
}

/// A minimal provider client: a model catalog, the recent-model write, and the
/// usage answers the shared `ProviderUsageCubit` asks for.
class _FakeProviderClient extends ProviderSetupClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
  final List<(String, String)> recentRecords = [];
  final List<DeviceConfig?> recentAgents = [];
  ProviderUsageSupportDto support = const ProviderUsageSupportDto(support: {});
  ProviderUsageResultDto usage = const ProviderUsageResultDto(status: 'unavailable');

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    return const ModelCacheSnapshotDto(
      instances: [
        ModelCacheInstanceDto(
          id: _providerId,
          displayName: 'Provider One',
          status: 'ready',
          isDefault: true,
          cacheStatus: 'fetched',
          models: [
            ModelCacheModelDto(id: _modelId),
            ModelCacheModelDto(id: 'o3-mini'),
          ],
        ),
      ],
      recent: [],
    );
  }

  @override
  Stream<ModelCacheUpdateEvent> get modelUpdates => const Stream<ModelCacheUpdateEvent>.empty();

  @override
  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent}) async => const [];

  @override
  Future<void> modelRecentRecord({
    required String providerInstanceId,
    required String modelId,
    DeviceConfig? agent,
  }) async {
    recentRecords.add((providerInstanceId, modelId));
    recentAgents.add(agent);
  }

  @override
  Future<ProviderUsageSupportDto> usageSupport({
    required List<String> providerInstanceIds,
    DeviceConfig? agent,
  }) async => support;

  @override
  Future<ProviderUsageResultDto> usageGet({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) async => usage;
}
