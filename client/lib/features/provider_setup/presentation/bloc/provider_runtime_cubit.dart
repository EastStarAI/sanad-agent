import 'dart:async';
import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_options_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_model_group_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';

/// Hierarchical provider→models state for the model picker dialog.
class ProviderRuntimeState extends Equatable {
  final String? activeProviderId;
  final String? activeModel;
  final List<ProviderModelGroupDto> groups;
  final List<RecentModelDto> recent;
  final bool loading;

  /// True while a background live-fetch is in progress (groups already shown).
  final bool isRefreshing;
  final String? error;

  const ProviderRuntimeState({
    this.activeProviderId,
    this.activeModel,
    this.groups = const [],
    this.recent = const [],
    this.loading = false,
    this.isRefreshing = false,
    this.error,
  });

  ProviderRuntimeState copyWith({
    String? activeProviderId,
    String? activeModel,
    List<ProviderModelGroupDto>? groups,
    List<RecentModelDto>? recent,
    bool? loading,
    bool? isRefreshing,
    String? error,
  }) {
    return ProviderRuntimeState(
      activeProviderId: activeProviderId ?? this.activeProviderId,
      activeModel: activeModel ?? this.activeModel,
      groups: groups ?? this.groups,
      recent: recent ?? this.recent,
      loading: loading ?? this.loading,
      isRefreshing: isRefreshing ?? this.isRefreshing,
      error: error,
    );
  }

  @override
  List<Object?> get props => [activeProviderId, activeModel, groups, recent, loading, isRefreshing, error];
}

/// The last catalog answer read for one device.
class _RuntimeAnswer {
  const _RuntimeAnswer(this.groups, this.recent);

  final List<ProviderModelGroupDto> groups;
  final List<RecentModelDto> recent;
}

/// Owns the hierarchical provider→models list for the model picker.
///
/// Uses a **stale-while-revalidate** strategy via the new Plan 29 model cache:
/// 1. Immediately fetches [modelSnapshot] → instant render from cache, no spinner.
/// 2. Silently refreshes each instance group in the background → pushes updates
///    via [isRefreshing].
/// 3. Loads [modelRecentList] for the "Recently Selected" section.
///
/// The cubit also owns the last answer read for each device this run of the
/// app saw ([open]): a device that already has an answer opens with its rows at
/// once and only a quiet re-read behind them, while a device never read starts
/// from loading. A failed quiet read keeps the remembered rows.
///
/// Listens to `capabilities_changed` / `provider_instances_changed` events
/// and re-fetches.
class ProviderRuntimeCubit extends Cubit<ProviderRuntimeState> {
  final ProviderSetupClient _client;
  final Stream<void>? _capabilitiesChangedTrigger;
  StreamSubscription? _capSub;

  /// Remembered last answer per canonical device key, owned here so a closed
  /// and reopened picker window shows the rows it last knew.
  final Map<String, _RuntimeAnswer> _answers = {};
  DeviceConfig? _agent;
  String _deviceKey = '';
  int _generation = 0;

  ProviderRuntimeCubit({
    required ProviderSetupClient client,
    DeviceConfig? agent,
    Stream<void>? capabilitiesChangedTrigger,
    bool autoLoad = true,
  }) : _client = client,
       _agent = agent,
       _capabilitiesChangedTrigger = capabilitiesChangedTrigger,
       super(ProviderRuntimeState(loading: autoLoad)) {
    _deviceKey = _keyFor(agent);
    if (autoLoad) {
      unawaited(_loadStaleWhileRevalidate(_generation));
    }
    _capSub = _capabilitiesChangedTrigger?.listen((_) {
      _generation++;
      _startRead(quiet: _answers[_deviceKey] != null);
    });
  }

  static String _keyFor(DeviceConfig? agent) => agent?.canonicalDeviceKey ?? 'local';

  /// Targets [agent]'s device and reads its catalog again.
  ///
  /// A device with a remembered answer shows that answer at once with only a
  /// quiet re-read behind it; one never read starts from loading.
  void open(DeviceConfig? agent) {
    _agent = agent;
    _deviceKey = _keyFor(agent);
    _generation++;
    final remembered = _answers[_deviceKey];
    if (remembered != null) {
      emit(
        ProviderRuntimeState(
          groups: remembered.groups,
          recent: remembered.recent,
          isRefreshing: true,
        ),
      );
      unawaited(_refreshAll(generation: _generation, manual: false));
    } else {
      emit(const ProviderRuntimeState(loading: true));
      unawaited(_loadStaleWhileRevalidate(_generation));
    }
  }

  void _startRead({required bool quiet}) {
    if (quiet) {
      emit(
        state.copyWith(
          loading: false,
          isRefreshing: true,
          error: null,
        ),
      );
      unawaited(_refreshAll(generation: _generation, manual: false));
    } else {
      unawaited(_loadStaleWhileRevalidate(_generation));
    }
  }

  /// Stale-while-revalidate: loads cached snapshot instantly, then refreshes
  /// each instance group in the background.
  Future<void> _loadStaleWhileRevalidate(int generation) async {
    // Step 1 — instant: load cached snapshot and recent list with no spinner.
    final snapshot = await _loadSnapshot(generation);

    // Step 2 — background: silently refresh all instances and update UI.
    // A successful initial snapshot is reused for the refresh loop; an initial
    // failure keeps main's refresh path so the picker can recover when the
    // transport becomes usable again.
    if (!isClosed && generation == _generation) {
      await _refreshAll(initialSnapshot: snapshot, generation: generation);
    }
  }

  Future<List<RecentModelDto>?> _fetchRecent() async {
    try {
      return await _client.modelRecentList(agent: _agent);
    } catch (_) {
      // Recents are independent from the model catalog.
      return null;
    }
  }

  Future<ModelCacheSnapshotDto?> _loadSnapshot(int generation) async {
    if (isClosed) return null;
    emit(state.copyWith(loading: true, error: null));

    final snapshotFuture = _client.modelSnapshot(agent: _agent);
    final recentFuture = _fetchRecent();
    ModelCacheSnapshotDto? snapshot;
    Object? snapshotError;
    try {
      snapshot = await snapshotFuture;
    } catch (e) {
      snapshotError = e;
    }
    final recent = await recentFuture;
    if (isClosed || generation != _generation) return snapshot;

    if (snapshot == null) {
      emit(
        state.copyWith(
          loading: false,
          // Only show error if cache is empty (first-ever load).
          error: state.groups.isEmpty ? snapshotError.toString() : null,
        ),
      );
      return null;
    }
    final groups = _buildGroups(snapshot);
    final rememberedRecent = recent ?? state.recent;
    _remember(groups, rememberedRecent);
    emit(
      state.copyWith(
        groups: groups,
        recent: rememberedRecent,
        loading: false,
        error: null,
      ),
    );
    return snapshot;
  }

  Future<void> _refreshAll({
    required int generation,
    bool manual = false,
    ModelCacheSnapshotDto? initialSnapshot,
  }) async {
    if (isClosed || generation != _generation) return;
    emit(state.copyWith(isRefreshing: true, error: null));

    ModelCacheSnapshotDto snapshot;
    if (initialSnapshot != null) {
      snapshot = initialSnapshot;
    } else {
      try {
        snapshot = await _client.modelSnapshot(agent: _agent);
      } catch (e) {
        if (!isClosed && generation == _generation) {
          emit(
            state.copyWith(
              isRefreshing: false,
              error: state.groups.isEmpty ? e.toString() : null,
            ),
          );
        }
        return;
      }
    }
    if (isClosed || generation != _generation) return;

    // Refresh all instances that have cached models.
    for (final inst in snapshot.instances) {
      if (!isClosed && generation == _generation) {
        try {
          await _client.modelRefresh(
            providerInstanceId: inst.id,
            manual: manual,
            agent: _agent,
          );
        } catch (_) {
          // Individual refresh failure is non-fatal; keep cached data.
        }
      }
    }
    if (isClosed || generation != _generation) return;

    if (snapshot.instances.isEmpty) {
      final recent = await _fetchRecent();
      if (isClosed || generation != _generation) return;
      final groups = _buildGroups(snapshot);
      final rememberedRecent = recent ?? state.recent;
      _remember(groups, rememberedRecent);
      emit(
        state.copyWith(
          groups: groups,
          recent: rememberedRecent,
          isRefreshing: false,
          error: null,
        ),
      );
      return;
    }

    final freshSnapshotFuture = _client.modelSnapshot(agent: _agent);
    final recentFuture = _fetchRecent();
    ModelCacheSnapshotDto? freshSnapshot;
    Object? snapshotError;
    try {
      freshSnapshot = await freshSnapshotFuture;
    } catch (e) {
      snapshotError = e;
    }
    final recent = await recentFuture;
    if (isClosed || generation != _generation) return;

    if (freshSnapshot == null) {
      emit(
        state.copyWith(
          isRefreshing: false,
          error: state.groups.isEmpty ? snapshotError.toString() : null,
        ),
      );
      return;
    }
    final groups = _buildGroups(freshSnapshot);
    final rememberedRecent = recent ?? state.recent;
    _remember(groups, rememberedRecent);
    emit(
      state.copyWith(
        groups: groups,
        recent: rememberedRecent,
        isRefreshing: false,
        error: null,
      ),
    );
  }

  void _remember(List<ProviderModelGroupDto> groups, List<RecentModelDto> recent) {
    _answers[_deviceKey] = _RuntimeAnswer(groups, recent);
  }

  List<ProviderModelGroupDto> _buildGroups(ModelCacheSnapshotDto snapshot) {
    // Plan 746a: the chat picker skips a chat-off instance; the connection
    // itself stays in the provider list and usable for its other abilities.
    return snapshot.instances.where((inst) => inst.chatEnabled).map((inst) {
      // runtimeReady reflects whether the instance is actually usable
      // (status == 'ready'), NOT whether it is the default. Using isDefault
      // here wrongly marked ready non-default instances with an error badge
      // (Plan 29 §6.3 / criterion 10).
      return ProviderModelGroupDto(
        providerId: inst.id,
        displayName: inst.displayName,
        runtimeReady: inst.status == 'ready',
        models: ModelOptionsDto(
          providerId: inst.id,
          models: inst.models.map((m) => m.id).toList(),
          selectedModel: inst.defaultModel,
          authenticated: true,
          authType: 'api_key',
          source: inst.cacheStatus == 'fetched' ? 'cache' : 'empty',
          warning: inst.warning,
        ),
      );
    }).toList();
  }

  /// Explicit user-triggered refresh: re-fetches the live model list without
  /// hiding the existing list. Uses `manual: true` to bypass cooldown and
  /// force a fresh provider fetch when the user asks for updated catalogs.
  Future<void> refreshModels() => _refreshAll(generation: _generation, manual: true);

  /// Updates the active provider/model display (from session selection).
  void setActiveSelection({String? providerId, String? model}) {
    emit(state.copyWith(activeProviderId: providerId, activeModel: model));
  }

  @override
  Future<void> close() async {
    await _capSub?.cancel();
    return super.close();
  }
}
