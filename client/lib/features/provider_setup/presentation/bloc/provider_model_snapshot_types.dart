import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/provider_setup/data/models/model_cache_snapshot_dto.dart';
import 'package:sanad_client/features/provider_setup/presentation/bloc/provider_usage_state.dart';

/// Monotonic generation token for authority accepted into one device slot.
///
/// The cache advances [authorityVersion] on every newly accepted authority and
/// on invalidation/capability retirement, while binding resolution alone does
/// not advance it. Callers holding an old token must discard their work once
/// [ProviderModelSnapshotCache.isTokenCurrent] returns false.
class ModelSnapshotAcceptanceToken {
  const ModelSnapshotAcceptanceToken({
    required this.logicalKey,
    required this.slotId,
    required this.authorityVersion,
  });

  final String logicalKey;
  final int slotId;
  final int authorityVersion;
}

/// Transport provenance shared by a `model.snapshot` future result and its
/// stream publication.
class SnapshotTransportProvenance {
  const SnapshotTransportProvenance({
    this.transportKey,
    this.startSequence,
  });

  final String? transportKey;
  final int? startSequence;
}

enum SnapshotAcceptanceStatus { accepted, rejected, stalePreCutoff }

class SnapshotAcceptanceDecision {
  const SnapshotAcceptanceDecision._(
    this.status, {
    this.token,
    this.snapshot,
  });

  const SnapshotAcceptanceDecision.accepted(
    ModelSnapshotAcceptanceToken token,
    ModelCacheSnapshotDto snapshot,
  ) : this._(SnapshotAcceptanceStatus.accepted, token: token, snapshot: snapshot);

  const SnapshotAcceptanceDecision.rejected() : this._(SnapshotAcceptanceStatus.rejected);

  const SnapshotAcceptanceDecision.stalePreCutoff() : this._(SnapshotAcceptanceStatus.stalePreCutoff);

  final SnapshotAcceptanceStatus status;
  final ModelSnapshotAcceptanceToken? token;
  final ModelCacheSnapshotDto? snapshot;

  bool get accepted => status == SnapshotAcceptanceStatus.accepted;
  bool get shouldRetryAfterCutoff => status == SnapshotAcceptanceStatus.stalePreCutoff;
}

/// Persistent per-logical-device provenance kept outside the bounded slot
/// cache. Eviction removes cached state and LRU participation, never these
/// rejection generations.
class ProviderModelSnapshotProvenance {
  int invalidationEpoch = 0;
  int? invalidationCutoff;
  int capabilityEpoch = 0;
  int? capabilityCutoff;
  int authorityVersion = 0;
  DeviceConfig? knownAgent;
}

/// One binding-epoch recovery intent created by an Offline->Online edge.
class ModelSnapshotRecoveryIntent {
  const ModelSnapshotRecoveryIntent({
    required this.id,
    required this.targetKey,
    required this.invalidationEpoch,
    required this.bindingEpoch,
    required this.capabilityEpoch,
  });

  final int id;
  final String targetKey;
  final int invalidationEpoch;
  final int bindingEpoch;
  final int capabilityEpoch;

  bool matchesEpochs(ProviderModelSnapshotSlot slot) {
    return slot.targetKey == targetKey &&
        slot.invalidationEpoch == invalidationEpoch &&
        slot.bindingEpoch == bindingEpoch &&
        slot.capabilityEpoch == capabilityEpoch;
  }

  ModelSnapshotRecoveryIntent forSlot(ProviderModelSnapshotSlot slot) {
    return ModelSnapshotRecoveryIntent(
      id: id,
      targetKey: targetKey,
      invalidationEpoch: slot.invalidationEpoch,
      bindingEpoch: slot.bindingEpoch,
      capabilityEpoch: slot.capabilityEpoch,
    );
  }
}

/// Retained per-logical-device cache entry. Binding and active-work generations
/// are slot-local; invalidation/capability authority lives in [provenance] and
/// survives eviction/recreation.
class ProviderModelSnapshotSlot {
  ProviderModelSnapshotSlot({
    required this.slotId,
    required this.logicalKey,
    required this.provenance,
  });

  final int slotId;
  final String logicalKey;
  final ProviderModelSnapshotProvenance provenance;

  DeviceConfig? agent;
  String? providerId;
  String? modelId;
  String? targetKey;
  String? bindingKey;

  /// Transport binding key carried by the actual response or stream
  /// publication that produced the currently accepted authority. `null` while
  /// authority came from a legacy wrapper without wire provenance.
  String? acceptedTransportKey;
  int bindingOrdinal = 0;
  int bindingEpoch = 0;
  int pendingLookups = 0;
  bool needsCapabilityRefresh = false;
  int acceptanceOrder = 0;
  int? acceptedStartSequence;

  /// Conversation route that last received the accepted catalog contents for
  /// display. Binding retirement retains those contents only for this owner.
  String? displayedOwnerKey;
  ProviderModelSnapshotState snapshotState = const ProviderModelSnapshotState();
  final Set<Object> activeRaw = <Object>{};
  ModelSnapshotRecoveryIntent? recoveryIntent;

  int get invalidationEpoch => provenance.invalidationEpoch;
  int get capabilityEpoch => provenance.capabilityEpoch;
  int? get invalidationCutoff => provenance.invalidationCutoff;
  int? get capabilityCutoff => provenance.capabilityCutoff;

  bool get hasActiveWork => pendingLookups > 0 || activeRaw.isNotEmpty;

  void updateTarget({
    required String targetKey,
    required String? providerId,
    required String? modelId,
    required DeviceConfig? agent,
  }) {
    this.targetKey = targetKey;
    this.providerId = providerId;
    this.modelId = modelId;
    if (agent != null) this.agent = agent;
  }
}
