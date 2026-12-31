import 'package:equatable/equatable.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/data/models/provider_usage_dto.dart';

/// Per-instance usage snapshot entry owned by the [ProviderUsageCubit].
///
/// Identity is keyed by `device id + provider_instance_id` so usage from one
/// device/account never leaks into another (Task 55 §3.5).
class ProviderUsageEntry extends Equatable {
  /// Asynchronous lifecycle phase of the entry.
  final ProviderUsagePhase phase;

  /// The typed `provider.usage.get` result. Present once a fetch completed,
  /// regardless of status (available / unavailable / auth_required / failed).
  /// `null` only before the first fetch resolves.
  final ProviderUsageResultDto? result;

  /// UTC timestamp when [result] was last successfully populated by the
  /// daemon. Used by the freshness policy (Task 55 §3.5).
  final DateTime? fetchedAt;

  /// Typed failure from the latest refresh attempt. When a stale snapshot is
  /// still available, [result] remains the visible authoritative snapshot and
  /// this field supplies the inline Retry/auth message without discarding it.
  final ProviderUsageResultDto? attentionResult;

  /// Whether the displayed data is being refreshed in the background while
  /// the previous snapshot remains visible (stale-while-revalidate).
  final bool backgroundRefreshing;
  final bool resetInProgress;
  final ProviderUsageResetResultDto? resetResult;

  const ProviderUsageEntry({
    this.phase = ProviderUsagePhase.idle,
    this.result,
    this.fetchedAt,
    this.attentionResult,
    this.backgroundRefreshing = false,
    this.resetInProgress = false,
    this.resetResult,
  });

  /// Whether a snapshot is currently visible to the user.
  bool get hasVisibleSnapshot => result != null && result!.isAvailable && result!.snapshot != null;

  /// Whether the visible snapshot is older than the freshness window.
  bool isStale(Duration freshness, {DateTime? now}) {
    final at = fetchedAt;
    return at == null || (now ?? DateTime.now()).difference(at) > freshness;
  }

  ProviderUsageEntry copyWith({
    ProviderUsagePhase? phase,
    Object? result = _unset,
    Object? fetchedAt = _unset,
    Object? attentionResult = _unset,
    bool? backgroundRefreshing,
    bool? resetInProgress,
    Object? resetResult = _unset,
  }) {
    return ProviderUsageEntry(
      phase: phase ?? this.phase,
      result: result == _unset ? this.result : result as ProviderUsageResultDto?,
      fetchedAt: fetchedAt == _unset ? this.fetchedAt : fetchedAt as DateTime?,
      attentionResult: attentionResult == _unset ? this.attentionResult : attentionResult as ProviderUsageResultDto?,
      backgroundRefreshing: backgroundRefreshing ?? this.backgroundRefreshing,
      resetInProgress: resetInProgress ?? this.resetInProgress,
      resetResult: resetResult == _unset ? this.resetResult : resetResult as ProviderUsageResetResultDto?,
    );
  }

  @override
  List<Object?> get props => [
    phase,
    result,
    fetchedAt,
    attentionResult,
    backgroundRefreshing,
    resetInProgress,
    resetResult,
  ];
}

const _unset = Object();

/// Display-only copy of the last accepted catalog state kept in the entry while
/// a same-target binding refresh retired its authority.
///
/// Presentation may render it until the replacement snapshot is accepted;
/// authority, freshness, admission and catalog-ensure reuse never read it, and a
/// device, provider or route change clears it.
class ProviderModelSnapshotDisplay extends Equatable {
  final ModelCacheSnapshotDto? snapshot;
  final Map<String, String> displayNames;

  /// Conversation, device, provider, and model the copy belongs to; a different
  /// on-screen conversation or route never renders it.
  final String ownerKey;

  const ProviderModelSnapshotDisplay({
    required this.snapshot,
    required this.displayNames,
    required this.ownerKey,
  });

  /// Builds the display ownership key for one on-screen conversation route.
  static String ownerKeyFor({
    required String? conversationId,
    required String? logicalDeviceKey,
    required String? providerId,
    required String? modelId,
  }) => [
    conversationId?.trim() ?? '',
    logicalDeviceKey?.trim() ?? '',
    providerId?.trim() ?? '',
    modelId?.trim() ?? '',
  ].join('\u0000');

  @override
  List<Object?> get props => [snapshot, displayNames, ownerKey];
}

/// Owner-cached `model.snapshot` state for one logical device.
///
/// Retains the full daemon snapshot alongside its derived display names so
/// composer controls (the thinking-level control in particular) can project
/// from one app-scoped owner instead of fetching per widget lifetime.
class ProviderModelSnapshotState extends Equatable {
  final ModelCacheSnapshotDto? snapshot;
  final DateTime? fetchedAt;
  final bool isLoading;
  final bool hasError;
  final bool isAuthoritative;

  /// Monotonic per-device revision advanced whenever a new snapshot is
  /// accepted (fetch or publication), so projections can apply selection once.
  final int snapshotRevision;

  /// Provider display names projected from the accepted snapshot (or the
  /// authoritative provider-instance sync / empty-snapshot list fallback).
  /// Lives in the same owner entry as the snapshot so names and thinking
  /// options share one identity and invalidate together.
  final Map<String, String> displayNames;

  /// Whether [displayNames] is a setup-supplied authoritative projection (for
  /// example after a rename or last-instance removal) rather than derived from
  /// an accepted snapshot. Non-forced catalog ensures reuse this projection,
  /// including an authoritative empty map, until invalidation, eviction, or a
  /// separately admitted snapshot replaces the entry.
  final bool hasAuthoritativeDisplayNames;

  /// Last accepted catalog state retained for display only while a binding
  /// refresh runs. Never authority: [snapshot], [displayNames], freshness and
  /// clicks/selection keep reading the accepted fields only.
  final ProviderModelSnapshotDisplay? retainedDisplay;

  const ProviderModelSnapshotState({
    this.snapshot,
    this.fetchedAt,
    this.isLoading = false,
    this.hasError = false,
    this.isAuthoritative = false,
    this.snapshotRevision = 0,
    this.displayNames = const {},
    this.hasAuthoritativeDisplayNames = false,
    this.retainedDisplay,
  });

  /// Snapshot to project for [ownerKey]: the accepted snapshot, or the
  /// display-only retained copy only while a reload for the same conversation
  /// route is running.
  ModelCacheSnapshotDto? displaySnapshotFor(String? ownerKey) {
    if (snapshot != null) return snapshot;
    final retained = retainedDisplay;
    if (retained == null || !isLoading || hasError || ownerKey == null || ownerKey.isEmpty) {
      return null;
    }
    return retained.ownerKey == ownerKey ? retained.snapshot : null;
  }

  /// Provider names to render for [ownerKey]: accepted names, or the retained
  /// names only while a reload for the same conversation route is running.
  Map<String, String> visibleDisplayNamesFor(String? ownerKey) {
    if (displayNames.isNotEmpty) return displayNames;
    final retained = retainedDisplay;
    if (retained == null || !isLoading || hasError || ownerKey == null || ownerKey.isEmpty) {
      return const <String, String>{};
    }
    return retained.ownerKey == ownerKey ? retained.displayNames : const <String, String>{};
  }

  /// True when this entry carries a snapshot, display-name projection
  /// (including an authoritative empty map), or an in-flight/failed read that
  /// a provider capability update must retire.
  bool get hasCatalogState =>
      snapshot != null ||
      displayNames.isNotEmpty ||
      hasAuthoritativeDisplayNames ||
      isLoading ||
      hasError;

  bool isStale(Duration freshness, {DateTime? now}) {
    final at = fetchedAt;
    return at == null || (now ?? DateTime.now()).difference(at) > freshness;
  }

  ProviderModelSnapshotState copyWith({
    Object? snapshot = _unset,
    Object? fetchedAt = _unset,
    bool? isLoading,
    bool? hasError,
    bool? isAuthoritative,
    int? snapshotRevision,
    Map<String, String>? displayNames,
    bool? hasAuthoritativeDisplayNames,
    Object? retainedDisplay = _unset,
  }) {
    return ProviderModelSnapshotState(
      snapshot: snapshot == _unset
          ? this.snapshot
          : snapshot as ModelCacheSnapshotDto?,
      fetchedAt: fetchedAt == _unset
          ? this.fetchedAt
          : fetchedAt as DateTime?,
      isLoading: isLoading ?? this.isLoading,
      hasError: hasError ?? this.hasError,
      isAuthoritative: isAuthoritative ?? this.isAuthoritative,
      snapshotRevision: snapshotRevision ?? this.snapshotRevision,
      displayNames: displayNames ?? this.displayNames,
      hasAuthoritativeDisplayNames:
          hasAuthoritativeDisplayNames ?? this.hasAuthoritativeDisplayNames,
      retainedDisplay: retainedDisplay == _unset
          ? this.retainedDisplay
          : retainedDisplay as ProviderModelSnapshotDisplay?,
    );
  }

  @override
  List<Object?> get props => [
    snapshot,
    fetchedAt,
    isLoading,
    hasError,
    isAuthoritative,
    snapshotRevision,
    displayNames,
    hasAuthoritativeDisplayNames,
    retainedDisplay,
  ];
}

/// Lifecycle phases for a per-instance usage entry.
enum ProviderUsagePhase {
  /// No fetch has been issued yet.
  idle,

  /// First fetch is in progress and no snapshot exists yet.
  loading,

  /// Snapshot is visible and fresh; not currently fetching.
  fresh,

  /// Snapshot is visible but stale; a background refresh is in progress.
  staleRefreshing,

  /// The last fetch completed but produced an actionable guest-facing status
  /// (`available` with a snapshot is never `needsAttention`; only auth / fail /
  /// unavailable go here so the section can show a Retry affordance).
  needsAttention,

  /// The daemon reports `unsupported`; the section must NOT be rendered.
  hidden,
}

/// Lightweight per-device support map returned by `provider.usage.support`.
class ProviderUsageSupportState extends Equatable {
  /// device id → per-instance support map.
  final Map<String, Map<String, bool>> byDevice;

  const ProviderUsageSupportState({this.byDevice = const {}});

  /// Whether [instanceId] has a usage adapter registered on the target daemon.
  bool supports(String deviceId, String instanceId) {
    final map = byDevice[deviceId];
    return map != null && (map[instanceId] ?? false);
  }

  ProviderUsageSupportState copyWith({
    Map<String, Map<String, bool>>? byDevice,
  }) {
    return ProviderUsageSupportState(byDevice: byDevice ?? this.byDevice);
  }

  @override
  List<Object?> get props => [byDevice];
}

/// Immutable state of the [ProviderUsageCubit].
class ProviderUsageState extends Equatable {
  /// Per-device, per-instance usage entries.
  /// Key structure: `{ deviceId: { instanceId: entry } }`.
  final Map<String, Map<String, ProviderUsageEntry>> entries;

  /// Per-device capability support map cached from `provider.usage.support`.
  final ProviderUsageSupportState support;

  /// Per-logical-device retained `model.snapshot` state (full snapshot plus
  /// freshness/loading/failure/admission markers and projected display names),
  /// keyed by canonical logical device identity so aliases of one hardware
  /// device share it while distinct account devices stay isolated.
  final Map<String, ProviderModelSnapshotState> modelSnapshots;

  const ProviderUsageState({
    this.entries = const {},
    this.support = const ProviderUsageSupportState(),
    this.modelSnapshots = const {},
  });

  /// Provider display names for canonical logical device [logicalDeviceKey].
  /// When [ownerKey] identifies the on-screen conversation route, the
  /// display-only retained names are included while its binding refresh runs.
  Map<String, String> displayNamesFor(String logicalDeviceKey, {String? ownerKey}) =>
      modelSnapshots[logicalDeviceKey]?.visibleDisplayNamesFor(ownerKey) ?? const <String, String>{};

  /// Whether [instanceId] has a resolved support answer (either direction) on
  /// [deviceId], i.e. the daemon has answered for it at least once.
  bool hasSupportAnswer(String deviceId, String instanceId) {
    final map = support.byDevice[deviceId];
    return map != null && map.containsKey(instanceId);
  }

  /// The entry for [deviceId] + [instanceId], or `null` when none exists.
  ProviderUsageEntry? entry(String deviceId, String instanceId) {
    return entries[deviceId]?[instanceId];
  }

  /// Retained full model snapshot for logical device [deviceId], if loaded.
  ModelCacheSnapshotDto? modelSnapshotFor(String deviceId) => modelSnapshots[deviceId]?.snapshot;

  /// Retained snapshot metadata for logical device [deviceId].
  ProviderModelSnapshotState? modelSnapshotStateFor(String deviceId) => modelSnapshots[deviceId];

  bool isModelSnapshotLoading(String deviceId) => modelSnapshots[deviceId]?.isLoading ?? false;

  bool hasModelSnapshotError(String deviceId) => modelSnapshots[deviceId]?.hasError ?? false;

  bool isModelSnapshotAuthoritative(String deviceId) =>
      modelSnapshots[deviceId]?.isAuthoritative ?? false;

  ProviderUsageState copyWith({
    Map<String, Map<String, ProviderUsageEntry>>? entries,
    ProviderUsageSupportState? support,
    Map<String, ProviderModelSnapshotState>? modelSnapshots,
  }) {
    return ProviderUsageState(
      entries: entries ?? this.entries,
      support: support ?? this.support,
      modelSnapshots: modelSnapshots ?? this.modelSnapshots,
    );
  }

  /// Returns a new state with [entry] inserted at [deviceId] + [instanceId]
  /// without mutating the surrounding maps.
  ProviderUsageState upsertEntry(
    String deviceId,
    String instanceId,
    ProviderUsageEntry entry,
  ) {
    final deviceMap = Map<String, ProviderUsageEntry>.from(
      entries[deviceId] ?? const {},
    );
    deviceMap[instanceId] = entry;
    final next = Map<String, Map<String, ProviderUsageEntry>>.from(entries);
    next[deviceId] = deviceMap;
    return copyWith(entries: next);
  }

  /// Returns a new state with all entries for [deviceId] removed.
  ProviderUsageState clearDevice(String deviceId) {
    if (!entries.containsKey(deviceId)) return this;
    final next = Map<String, Map<String, ProviderUsageEntry>>.from(entries);
    next.remove(deviceId);
    return copyWith(entries: next);
  }

  /// Returns a new state with the single [instanceId] removed for [deviceId].
  ProviderUsageState removeInstance(String deviceId, String instanceId) {
    final deviceMap = entries[deviceId];
    if (deviceMap == null || !deviceMap.containsKey(instanceId)) return this;
    final nextDevice = Map<String, ProviderUsageEntry>.from(deviceMap);
    nextDevice.remove(instanceId);
    final next = Map<String, Map<String, ProviderUsageEntry>>.from(entries);
    if (nextDevice.isEmpty) {
      next.remove(deviceId);
    } else {
      next[deviceId] = nextDevice;
    }
    return copyWith(entries: next);
  }

  @override
  List<Object?> get props => [entries, support, modelSnapshots];
}
