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

/// Owns the hierarchical provider→models list for the model picker.
///
/// Uses a **stale-while-revalidate** strategy via the new Plan 29 model cache:
/// 1. Immediately fetches [modelSnapshot] → instant render from cache, no spinner.
/// 2. Silently refreshes each instance group in the background → pushes updates
///    via [isRefreshing].
/// 3. Loads [modelRecentList] for the "Recently Selected" section.
///
/// Listens to `capabilities_changed` / `provider_instances_changed` events
/// and re-fetches.
class ProviderRuntimeCubit extends Cubit<ProviderRuntimeState> {
  final ProviderSetupClient _client;
  final DeviceConfig? _agent;
  final Stream<void>? _capabilitiesChangedTrigger;
  StreamSubscription? _capSub;

  ProviderRuntimeCubit({
    required ProviderSetupClient client,
    DeviceConfig? agent,
    Stream<void>? capabilitiesChangedTrigger,
  }) : _client = client,
       _agent = agent,
       _capabilitiesChangedTrigger = capabilitiesChangedTrigger,
       super(const ProviderRuntimeState(loading: true)) {
    unawaited(_loadStaleWhileRevalidate());
    _capSub = _capabilitiesChangedTrigger?.listen((_) => unawaited(_loadStaleWhileRevalidate()));
  }

  /// Stale-while-revalidate: loads cached snapshot instantly, then refreshes
  /// each instance group in the background.
  Future<void> _loadStaleWhileRevalidate() async {
    // Step 1 — instant: load cached snapshot and recent list with no spinner.
    final snapshot = await _loadSnapshot();

    // Step 2 — background: silently refresh all instances and update UI.
    // A successful initial snapshot is reused for the refresh loop; an initial
    // failure keeps main's refresh path so the picker can recover when the
    // transport becomes usable again.
    if (!isClosed) {
      await _refreshAll(initialSnapshot: snapshot);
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

  Future<ModelCacheSnapshotDto?> _loadSnapshot() async {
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
    if (isClosed) return snapshot;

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
    emit(
      state.copyWith(
        groups: _buildGroups(snapshot),
        recent: recent ?? state.recent,
        loading: false,
        error: null,
      ),
    );
    return snapshot;
  }

  Future<void> _refreshAll({bool manual = false, ModelCacheSnapshotDto? initialSnapshot}) async {
    if (isClosed) return;
    emit(state.copyWith(isRefreshing: true, error: null));

    ModelCacheSnapshotDto snapshot;
    if (initialSnapshot != null) {
      snapshot = initialSnapshot;
    } else {
      try {
        snapshot = await _client.modelSnapshot(agent: _agent);
      } catch (e) {
        if (!isClosed) {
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
    if (isClosed) return;

    // Refresh all instances that have cached models.
    for (final inst in snapshot.instances) {
      if (!isClosed) {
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
    if (isClosed) return;

    if (snapshot.instances.isEmpty) {
      final recent = await _fetchRecent();
      if (isClosed) return;
      emit(
        state.copyWith(
          groups: _buildGroups(snapshot),
          recent: recent ?? state.recent,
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
    if (isClosed) return;

    if (freshSnapshot == null) {
      emit(
        state.copyWith(
          isRefreshing: false,
          error: state.groups.isEmpty ? snapshotError.toString() : null,
        ),
      );
      return;
    }
    emit(
      state.copyWith(
        groups: _buildGroups(freshSnapshot),
        recent: recent ?? state.recent,
        isRefreshing: false,
        error: null,
      ),
    );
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
  Future<void> refreshModels() => _refreshAll(manual: true);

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
