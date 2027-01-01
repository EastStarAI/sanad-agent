import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_options_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_model_group_dto.dart';
import 'package:sanad_client/features/provider_setup/data/provider_setup_client.dart';

/// Hierarchical provider→models state for one chat model picker window,
/// bound to the device the window was opened for.
class ProviderRuntimeState extends Equatable {
  final String? activeProviderId;
  final String? activeModel;
  final List<ProviderModelGroupDto> groups;
  final List<RecentModelDto> recent;
  final bool loading;

  /// True once this window has any answered catalog for its device, even an
  /// empty one. A known empty list never turns into the error/retry screen.
  final bool hasAnswer;

  /// True while a background live-fetch is in progress (groups already shown).
  final bool isRefreshing;
  final String? error;

  const ProviderRuntimeState({
    this.activeProviderId,
    this.activeModel,
    this.groups = const [],
    this.recent = const [],
    this.loading = false,
    this.hasAnswer = false,
    this.isRefreshing = false,
    this.error,
  });

  ProviderRuntimeState copyWith({
    String? activeProviderId,
    String? activeModel,
    List<ProviderModelGroupDto>? groups,
    List<RecentModelDto>? recent,
    bool? loading,
    bool? hasAnswer,
    bool? isRefreshing,
    String? error,
  }) {
    return ProviderRuntimeState(
      activeProviderId: activeProviderId ?? this.activeProviderId,
      activeModel: activeModel ?? this.activeModel,
      groups: groups ?? this.groups,
      recent: recent ?? this.recent,
      loading: loading ?? this.loading,
      hasAnswer: hasAnswer ?? this.hasAnswer,
      isRefreshing: isRefreshing ?? this.isRefreshing,
      error: error,
    );
  }

  @override
  List<Object?> get props => [
    activeProviderId,
    activeModel,
    groups,
    recent,
    loading,
    hasAnswer,
    isRefreshing,
    error,
  ];
}

/// Owns the hierarchical provider→models list for one chat model picker
/// window, bound to one device.
///
/// The window shows the last answer read for its device at once (remembered by
/// [ProviderSetupClient] per device, and dropped by `DeviceCubit` when a device
/// leaves or on sign-out) and reads again quietly behind [isRefreshing]. A
/// quiet read joins one already running for the same device, so reopening
/// during a slow refresh starts no second read and no duplicate work. A failed
/// quiet read keeps the remembered answer, including a known empty list.
class ProviderRuntimeCubit extends Cubit<ProviderRuntimeState> {
  final ProviderSetupClient _client;
  final DeviceConfig? _agent;
  final Stream<void>? _capabilitiesChangedTrigger;
  StreamSubscription? _capSub;

  ProviderRuntimeCubit({
    required ProviderSetupClient client,
    DeviceConfig? agent,
    Stream<void>? capabilitiesChangedTrigger,
    bool autoLoad = true,
  }) : _client = client,
       _agent = agent,
       _capabilitiesChangedTrigger = capabilitiesChangedTrigger,
       super(_seedState(client, agent)) {
    if (autoLoad) {
      unawaited(_read(manual: false));
    }
    _capSub = _capabilitiesChangedTrigger?.listen((_) {
      unawaited(_read(manual: false));
    });
  }

  static ProviderRuntimeState _seedState(ProviderSetupClient client, DeviceConfig? agent) {
    final remembered = client.cachedPickerCatalog(agent: agent);
    if (remembered != null) {
      return ProviderRuntimeState(
        groups: _buildGroups(remembered.snapshot),
        recent: remembered.recent,
        hasAnswer: true,
      );
    }
    return const ProviderRuntimeState(loading: true);
  }

  Future<void> _read({required bool manual}) async {
    if (isClosed) return;
    if (!state.hasAnswer) {
      emit(state.copyWith(loading: true, isRefreshing: false, error: null));
    } else {
      emit(state.copyWith(loading: false, isRefreshing: true, error: null));
    }
    try {
      final answer = await _client.readPickerCatalog(
        agent: _agent,
        manual: manual,
        onBaseAnswer: (base) {
          if (isClosed) return;
          _apply(base, isRefreshing: true);
        },
      );
      if (isClosed) return;
      _apply(answer, isRefreshing: false);
    } on ModelPickerCatalogRetired {
      // The device left the inventory or the account signed out; the window
      // closes and a late answer never repopulates the remembered list.
      if (isClosed) return;
      emit(state.copyWith(loading: false, isRefreshing: false));
    } catch (error) {
      if (isClosed) return;
      // Only a device with no answer at all shows the error/retry screen.
      emit(
        state.copyWith(
          loading: false,
          isRefreshing: false,
          error: state.hasAnswer ? null : error.toString(),
        ),
      );
    }
  }

  void _apply(ModelPickerCatalogAnswer answer, {required bool isRefreshing}) {
    emit(
      state.copyWith(
        groups: _buildGroups(answer.snapshot),
        recent: answer.recent,
        loading: false,
        hasAnswer: true,
        isRefreshing: isRefreshing,
        error: null,
      ),
    );
  }

  static List<ProviderModelGroupDto> _buildGroups(ModelCacheSnapshotDto snapshot) {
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
        // Task 1430: carry the Agent's per-model input-kind answers into
        // the picker groups; models with no evidence stay absent.
        modelInputKinds: {
          for (final m in inst.models)
            if (m.inputKinds.isNotEmpty) m.id: m.inputKinds,
        },
      );
    }).toList();
  }

  /// Explicit user-triggered refresh: re-fetches the live model list without
  /// hiding the existing list. Joins a read already running for this device;
  /// otherwise uses `manual: true` to bypass cooldown.
  Future<void> refreshModels() => _read(manual: true);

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
