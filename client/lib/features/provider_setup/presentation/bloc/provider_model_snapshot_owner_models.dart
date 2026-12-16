part of 'provider_model_snapshot_owner.dart';

class _SnapshotSlot {
  _SnapshotSlot(this.logicalKey);

  final String logicalKey;
  DeviceConfig? agent;
  String? providerId;
  String? modelId;
  String? targetKey;
  String? bindingKey;
  int invalidationEpoch = 0;
  int bindingEpoch = 0;
  int capabilityEpoch = 0;
  int bindingOrdinal = 0;
  int pendingLookups = 0;
  int? invalidationCutoff;
  int? capabilityCutoff;
  bool needsCapabilityRefresh = false;
  int acceptanceOrder = 0;
  int? acceptedStartSequence;
  int version = 0;
  ProviderModelSnapshotState snapshotState = const ProviderModelSnapshotState();
  final List<_RawFlight> activeRaw = [];

  bool get hasActiveWork => pendingLookups > 0 || activeRaw.any((raw) => !raw.completed);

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

class _RawFlight {
  _RawFlight({
    required this.id,
    required this.logicalKey,
    required this.slot,
    required this.rowKey,
    required this.bindingKey,
    required this.dispatchOrder,
    required this.invalidationEpoch,
    required this.bindingEpoch,
    required this.capabilityEpoch,
    required this.startSequence,
  });

  final int id;
  final String logicalKey;
  final _SnapshotSlot slot;
  final String rowKey;
  final String bindingKey;
  final int dispatchOrder;
  final int invalidationEpoch;
  final int bindingEpoch;
  final int capabilityEpoch;
  final int? startSequence;
  final Completer<void> doneCompleter = Completer<void>();
  late Future<_RawOutcome> outcome;
  bool completed = false;

  Future<void> get done => doneCompleter.future;

  bool matchesEpochs(_SnapshotSlot current) {
    return identical(current, slot) &&
        invalidationEpoch == current.invalidationEpoch &&
        bindingEpoch == current.bindingEpoch &&
        capabilityEpoch == current.capabilityEpoch;
  }
}

class _RawOutcome {
  const _RawOutcome.accepted(this.snapshot) : accepted = true, error = null;
  const _RawOutcome.rejected() : snapshot = null, accepted = false, error = null;
  const _RawOutcome.error(this.error) : snapshot = null, accepted = false;

  final ModelCacheSnapshotDto? snapshot;
  final bool accepted;
  final Object? error;
}

class _EnsureFlight {
  _EnsureFlight({
    required this.id,
    required this.logicalKey,
    required this.slot,
    required this.targetKey,
    required this.bindingKey,
    required this.invalidationEpoch,
    required this.bindingEpoch,
    required this.capabilityEpoch,
  });

  final int id;
  final String logicalKey;
  final _SnapshotSlot slot;
  final String targetKey;
  final String bindingKey;
  final int invalidationEpoch;
  final int bindingEpoch;
  final int capabilityEpoch;
  late Future<ModelCacheSnapshotDto?> future;
  bool completed = false;

  bool matchesEpochs(_SnapshotSlot current) {
    return identical(current, slot) &&
        invalidationEpoch == current.invalidationEpoch &&
        bindingEpoch == current.bindingEpoch &&
        capabilityEpoch == current.capabilityEpoch;
  }
}

class _PendingFollowUp {
  _PendingFollowUp({
    required this.agent,
    required this.rowKey,
    required this.providerId,
    required this.modelId,
  });

  final DeviceConfig? agent;
  final String rowKey;
  final String? providerId;
  final String? modelId;
  final Completer<ModelCacheSnapshotDto?> completer = Completer<ModelCacheSnapshotDto?>();
}

class _PendingAdmission {
  _PendingAdmission({
    required this.logicalKey,
    required this.invalidationEpoch,
    required this.ordinal,
    required this.resetAuthoritative,
  });

  final String logicalKey;
  final int invalidationEpoch;
  final int ordinal;
  final bool resetAuthoritative;
  final Completer<ModelCacheSnapshotDto?> completer = Completer<ModelCacheSnapshotDto?>();
  bool cancelled = false;

  Future<ModelCacheSnapshotDto?> get future => completer.future;
}
