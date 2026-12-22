import '../../core/di.dart';
import '../../core/models/message.dart';
import '../../core/models/user_attachment.dart';
import '../../evolution/attachments/attachment_store.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/models/pending_steer_record.dart';
import '../agent_runner.dart';
import 'steer_coordinator.dart' as steer_lib;

/// Committed pending-steer delivery: the resulting history and the delivered
/// records, returned by the durable delivery transaction.
class PendingSteerDeliveryCommit {
  final List<Message> history;
  final List<PendingSteerRecord> records;

  const PendingSteerDeliveryCommit({
    required this.history,
    required this.records,
  });
}

/// Bridges pending-steer lifecycle callbacks and attachment admission back to
/// [AgentRunner] while keeping the runner's public surface and size bounded.
class RunnerPendingSteerBridge {
  final AgentRunner _runner;
  void Function(PendingSteerRecord record)? _onPendingSteerChanged;
  PendingSteerDeliveryCommit Function(
    List<Message> history,
    List<steer_lib.PendingSteerPlacement> placements,
  )?
  _onCommitPendingSteerDelivery;

  RunnerPendingSteerBridge(this._runner);

  void configure({
    void Function(PendingSteerRecord record)? onChanged,
    PendingSteerDeliveryCommit Function(
      List<Message> history,
      List<steer_lib.PendingSteerPlacement> placements,
    )?
    onCommitDelivery,
  }) {
    _onPendingSteerChanged = onChanged;
    _onCommitPendingSteerDelivery = onCommitDelivery;
  }

  void clear() {
    _onPendingSteerChanged = null;
    _onCommitPendingSteerDelivery = null;
  }

  bool get supportsAttachmentSteerDelivery =>
      _onCommitPendingSteerDelivery != null && _runner.attachmentStore != null;

  List<UserAttachment> loadPendingSteerAttachments(steer_lib.PendingSteer steer) {
    if (!steer.hasAttachments) return const [];
    final store = _runner.attachmentStore;
    if (store == null) {
      throw const AttachmentStoreException(
        AttachmentStoreErrorCode.unavailable,
      );
    }
    final requestId = steer.requestId;
    if (requestId == null || requestId.isEmpty) {
      throw StateError('Attachment steer requires an admission identity.');
    }
    return store.loadAdmission(
      sessionId: _runner.sessionId,
      admissionId: requestId,
      attachmentIds: steer.attachmentIds,
    );
  }

  bool reserve(steer_lib.PendingSteer steer) {
    final requestId = steer.requestId;
    final runId = _runner.authoritativeRunId;
    final generation = _runner.authoritativeGeneration;
    if (requestId == null ||
        runId == null ||
        generation == null ||
        !getIt.isRegistered<PersistedRuntimeStateRepository>()) {
      return true;
    }
    final mutation = getIt<PersistedRuntimeStateRepository>().pendingInputs
        .reserve(
          sessionId: _runner.sessionId,
          requestId: requestId,
          runId: runId,
          generation: generation,
        );
    final record = mutation.record;
    if (record != null) _onPendingSteerChanged?.call(record);
    return mutation.outcome == PendingSteerReserveOutcome.reserved;
  }

  void commit(List<steer_lib.PendingSteerPlacement> placements) {
    final commit = _onCommitPendingSteerDelivery;
    if (commit == null) {
      _runner.saveHistory();
      for (final placement in placements) {
        _markDeliveredFallback(placement.steer);
      }
      return;
    }
    final result = commit(List<Message>.unmodifiable(_runner.history), placements);
    _runner.history = List<Message>.from(result.history);
    for (final record in result.records) {
      _onPendingSteerChanged?.call(record);
    }
  }

  void releaseAfterDeliveryFailure(steer_lib.PendingSteer steer) {
    final requestId = steer.requestId;
    final runId = _runner.authoritativeRunId;
    final generation = _runner.authoritativeGeneration;
    if (requestId == null ||
        runId == null ||
        generation == null ||
        !getIt.isRegistered<PersistedRuntimeStateRepository>()) {
      return;
    }
    final record = getIt<PersistedRuntimeStateRepository>().pendingInputs
        .releaseDeliveryAfterFailure(
          sessionId: _runner.sessionId,
          requestId: requestId,
          runId: runId,
          generation: generation,
        );
    if (record != null) _onPendingSteerChanged?.call(record);
  }

  void _markDeliveredFallback(steer_lib.PendingSteer steer) {
    final requestId = steer.requestId;
    final runId = _runner.authoritativeRunId;
    final generation = _runner.authoritativeGeneration;
    if (requestId == null ||
        runId == null ||
        generation == null ||
        !getIt.isRegistered<PersistedRuntimeStateRepository>()) {
      return;
    }
    final record = getIt<PersistedRuntimeStateRepository>().pendingInputs
        .markDelivered(
          sessionId: _runner.sessionId,
          requestId: requestId,
          runId: runId,
          generation: generation,
          deliveryMode: 'user_row',
        );
    if (record != null) _onPendingSteerChanged?.call(record);
  }
}
