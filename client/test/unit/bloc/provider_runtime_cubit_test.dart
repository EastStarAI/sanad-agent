import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/auth_session_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/credential_summary_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_options_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_ability_state_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_instance_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_readiness_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_template_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_runtime_cubit.dart';

class _FakeProviderRuntimeClient extends ProviderSetupClient {
  final List<bool> manualRefreshCalls = [];
  final List<String> callOrder = [];
  int modelSnapshotCalls = 0;
  int modelRecentListCalls = 0;
  bool failRecentList = false;
  int failSnapshotsRemaining = 0;
  List<ModelCacheInstanceDto> snapshotInstances = const [
    ModelCacheInstanceDto(
      id: 'inst-1',
      displayName: 'Z.AI Coding Plan',
      defaultModel: 'glm-5.1',
      status: 'ready',
      isDefault: false,
      cacheStatus: 'fetched',
      models: [
        ModelCacheModelDto(id: 'glm-5.1'),
      ],
    ),
  ];

  @override
  Future<ModelCacheSnapshotDto> modelSnapshot({DeviceConfig? agent}) async {
    modelSnapshotCalls++;
    callOrder.add('snapshot');
    if (failSnapshotsRemaining > 0) {
      failSnapshotsRemaining--;
      throw StateError('snapshot unavailable');
    }
    return ModelCacheSnapshotDto(
      instances: snapshotInstances,
      recent: const [],
    );
  }

  @override
  Future<void> modelRefresh({
    required String providerInstanceId,
    bool manual = false,
    DeviceConfig? agent,
  }) async {
    manualRefreshCalls.add(manual);
    callOrder.add('refresh');
  }

  @override
  Future<List<RecentModelDto>> modelRecentList({DeviceConfig? agent}) async {
    modelRecentListCalls++;
    if (failRecentList) {
      throw StateError('recent list unavailable');
    }
    return const [];
  }

  @override
  Future<ProviderReadinessDto> setupStatus({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(hasProvider: true, runtimeReady: true);

  @override
  Future<ProviderReadinessDto> runtimeCheck({DeviceConfig? agent}) async =>
      const ProviderReadinessDto(hasProvider: true, runtimeReady: true);

  @override
  Future<AuthSessionDto> authStart({
    required String providerId,
    String? providerInstanceId,
    String? templateId,
    String? authMethod,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<AuthPollDto> authPoll({
    required String sessionId,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<AuthPollDto> authSubmit({
    required String sessionId,
    required String code,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<void> authCancel({
    required String sessionId,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<String> authStatus({
    required String providerId,
    String? providerInstanceId,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<List<ModelOptionsDto>> modelOptions({
    String? providerId,
    bool fetchLive = false,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<List<ProviderTemplateDto>> listTemplates({DeviceConfig? agent}) => throw UnimplementedError();

  @override
  Future<List<ProviderInstanceDto>> listInstances({DeviceConfig? agent}) => throw UnimplementedError();

  @override
  Future<ProviderInstanceDto> createInstance({
    required String templateId,
    required String displayName,
    required String authMethod,
    String? protocol,
    String? baseUrl,
    String? defaultModel,
    int? requestsPerMinute,
    bool? allowAutoFailover,
    bool isDefault = false,
    Map<String, bool>? abilities,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<ProviderInstanceDto> updateInstance({
    required String providerInstanceId,
    String? displayName,
    String? defaultModel,
    String? baseUrl,
    String? protocol,
    int? requestsPerMinute,
    bool? allowAutoFailover,
    Map<String, bool>? abilities,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<ProviderInstanceDto> renameInstance({
    required String providerInstanceId,
    required String displayName,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<void> removeInstance({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<void> setInstanceDefault({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<Map<String, dynamic>> testInstanceConnection({
    required String providerInstanceId,
    DeviceConfig? agent,
    bool probe = true,
  }) => throw UnimplementedError();

  @override
  Future<CredentialSummaryDto> updateCredential({
    required String providerInstanceId,
    required String action,
    String? apiKey,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<AuthSessionDto> authReconnect({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<void> authDisconnect({
    required String providerInstanceId,
    DeviceConfig? agent,
  }) => throw UnimplementedError();

  @override
  Future<void> modelRecentRecord({
    required String providerInstanceId,
    required String modelId,
    DeviceConfig? agent,
  }) => throw UnimplementedError();
}

void main() {
  test('refreshModels forces manual refresh for provider instances', () async {
    final client = _FakeProviderRuntimeClient();
    final cubit = ProviderRuntimeCubit(client: client);
    addTearDown(cubit.close);

    await Future<void>.delayed(Duration.zero);
    client.manualRefreshCalls.clear();

    await cubit.refreshModels();

    expect(client.manualRefreshCalls, isNotEmpty);
    expect(client.manualRefreshCalls, everyElement(isTrue));
  });

  test('the chat picker skips a chat-off instance but keeps the connection', () async {
    final client = _FakeProviderRuntimeClient()
      ..snapshotInstances = const [
        ModelCacheInstanceDto(
          id: 'inst-chat-off',
          displayName: 'Go',
          status: 'ready',
          isDefault: false,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'glm-5.1')],
          abilities: [
            ProviderAbilityStateDto(ability: 'chat', enabled: false),
          ],
        ),
        ModelCacheInstanceDto(
          id: 'inst-chat-on',
          displayName: 'OpenAI',
          status: 'ready',
          isDefault: false,
          cacheStatus: 'fetched',
          models: [ModelCacheModelDto(id: 'gpt-4o')],
        ),
      ];
    final cubit = ProviderRuntimeCubit(client: client);
    addTearDown(cubit.close);

    await pumpEventQueue();

    expect(
      cubit.state.groups.map((g) => g.providerId).toList(),
      ['inst-chat-on'],
    );
  });

  test('startup reads one snapshot before the first refresh and one fresh snapshot after', () async {
    final client = _FakeProviderRuntimeClient();
    final cubit = ProviderRuntimeCubit(client: client);
    addTearDown(cubit.close);

    await pumpEventQueue();

    expect(client.modelSnapshotCalls, 2);
    expect(client.callOrder, ['snapshot', 'refresh', 'snapshot']);
  });

  test('a successful snapshot survives a failed recent list and still revalidates providers', () async {
    final client = _FakeProviderRuntimeClient()..failRecentList = true;
    final cubit = ProviderRuntimeCubit(client: client);
    addTearDown(cubit.close);

    await pumpEventQueue();

    expect(cubit.state.groups, isNotEmpty);
    expect(cubit.state.loading, isFalse);
    expect(cubit.state.error, isNull);
    expect(client.manualRefreshCalls, isNotEmpty, reason: 'the snapshot still enters provider revalidation');
    expect(client.modelSnapshotCalls, 2, reason: 'initial snapshot and one post-refresh snapshot');
  });

  test('an initial snapshot failure falls back to refreshAll and recovers', () async {
    final client = _FakeProviderRuntimeClient()..failSnapshotsRemaining = 1;
    final cubit = ProviderRuntimeCubit(client: client);
    addTearDown(cubit.close);

    await pumpEventQueue();

    expect(cubit.state.groups, isNotEmpty);
    expect(cubit.state.error, isNull);
    expect(client.manualRefreshCalls, isNotEmpty, reason: 'the recovered snapshot enters provider revalidation');
    expect(
      client.callOrder,
      ['snapshot', 'snapshot', 'refresh', 'snapshot'],
      reason: 'initial failure falls back to the main refreshAll read and its post-refresh snapshot',
    );
  });

  test('an empty manual refresh applies the empty snapshot and reloads recents without a second snapshot', () async {
    final client = _FakeProviderRuntimeClient();
    final cubit = ProviderRuntimeCubit(client: client);
    addTearDown(cubit.close);

    await pumpEventQueue();
    expect(cubit.state.groups, isNotEmpty);
    client.snapshotInstances = const [];
    final snapshotsBefore = client.modelSnapshotCalls;
    final recentCallsBefore = client.modelRecentListCalls;

    await cubit.refreshModels();

    expect(cubit.state.groups, isEmpty);
    expect(cubit.state.isRefreshing, isFalse);
    expect(client.modelSnapshotCalls, snapshotsBefore + 1, reason: 'manual refresh reuses the fetched empty snapshot');
    expect(client.modelRecentListCalls, recentCallsBefore + 1, reason: 'recents still refresh independently');
  });
}
