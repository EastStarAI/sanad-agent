import '../../core/di.dart';
import '../../core/models/message.dart';
import '../../core/models/user_attachment.dart';
import '../../evolution/attachments/attachment_store.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/pending_input_repository.dart';
import '../../evolution/models/pending_steer_record.dart';
import 'steer_coordinator.dart';

/// Owns the runner side of steer delivery: the durable commit result, the
/// post-commit resume checkpoint, and the pending-steer state transitions that
/// do not need the runner's history.
///
/// History stays owned by the runner; every access goes through callbacks so
/// this coordinator never holds a snapshot that could drift from the runner.
class SteerDeliveryCoordinator {
  SteerDeliveryCoordinator({
    required this.sessionId,
    required String? Function() runId,
    required int? Function() generation,
    required List<Message> Function() readHistory,
    required void Function(List<Message> history) writeHistory,
    required void Function() saveHistory,
    required PendingSteerDeliveryCommit Function(
      List<Message> history,
      List<PendingSteerPlacement> placements,
    )?
    Function()
    commitDelivery,
    required void Function(PendingSteerRecord record) notifySteerChanged,
    required void Function() saveResumeCheckpoint,
  }) : _runId = runId,
       _generation = generation,
       _readHistory = readHistory,
       _writeHistory = writeHistory,
       _saveHistory = saveHistory,
       _commitDelivery = commitDelivery,
       _notifySteerChanged = notifySteerChanged,
       _saveResumeCheckpoint = saveResumeCheckpoint;

  final String sessionId;
  final String? Function() _runId;
  final int? Function() _generation;
  final List<Message> Function() _readHistory;
  final void Function(List<Message> history) _writeHistory;
  final void Function() _saveHistory;
  final PendingSteerDeliveryCommit Function(
    List<Message> history,
    List<PendingSteerPlacement> placements,
  )?
  Function()
  _commitDelivery;
  final void Function(PendingSteerRecord record) _notifySteerChanged;
  final void Function() _saveResumeCheckpoint;

  void commit(List<PendingSteerPlacement> placements) {
    final commit = _commitDelivery();
    if (commit == null) {
      // An attachment steer may only be written when its admitted rows can be
      // claimed in the same durable transaction. Refuse before any history
      // write so no unclaimed standalone row is ever persisted.
      if (placements.any((placement) => placement.steer.hasAttachments)) {
        throw StateError(
          'Attachment steer delivery requires an atomic durable commit.',
        );
      }
      _saveHistory();
      for (final placement in placements) {
        markDeliveredFallback(placement.steer);
      }
      return;
    }
    final history = _readHistory();
    final result = commit(List<Message>.unmodifiable(history), placements);
    _writeHistory(List<Message>.from(result.history));
    for (final record in result.records) {
      _notifySteerChanged(record);
    }
    // The batch checkpoint was written before this delivery. A process death
    // between the two must not resume at a length that excludes a durable
    // steer row, because the model would then never see a delivered steer.
    final delivered = _readHistory();
    final deliveredSteerRow = placements.any((placement) {
      final anchor = placement.anchorIndex;
      return anchor >= 0 &&
          anchor < delivered.length &&
          delivered[anchor].metadata?['input_kind'] == 'steer';
    });
    if (deliveredSteerRow) {
      _saveResumeCheckpoint();
    }
  }

  void markDeliveredFallback(PendingSteer steer) => _mutatePending(
    steer,
    (pendingInputs, requestId, runId, generation) => pendingInputs.markDelivered(
      sessionId: sessionId,
      requestId: requestId,
      runId: runId,
      generation: generation,
    ),
  );

  void releaseAfterFailure(PendingSteer steer) => _mutatePending(
    steer,
    (pendingInputs, requestId, runId, generation) => pendingInputs
        .releaseDeliveryAfterFailure(
          sessionId: sessionId,
          requestId: requestId,
          runId: runId,
          generation: generation,
        ),
  );

  void _mutatePending(
    PendingSteer steer,
    PendingSteerRecord? Function(
      PendingInputRepository pendingInputs,
      String requestId,
      String runId,
      int generation,
    )
    mutate,
  ) {
    final requestId = steer.requestId;
    final runId = _runId();
    final generation = _generation();
    if (requestId == null ||
        runId == null ||
        generation == null ||
        !getIt.isRegistered<PersistedRuntimeStateRepository>()) {
      return;
    }
    final record = mutate(
      getIt<PersistedRuntimeStateRepository>().pendingInputs,
      requestId,
      runId,
      generation,
    );
    if (record != null) _notifySteerChanged(record);
  }

  /// Loads the admitted attachments referenced by [steer], in admitted order.
  List<UserAttachment> loadAttachments({
    required PendingSteer steer,
    required AttachmentStore? store,
  }) {
    if (!steer.hasAttachments) return const [];
    final requestId = steer.requestId;
    if (requestId == null || requestId.isEmpty) {
      throw StateError('Attachment steer requires an admission identity.');
    }
    if (store == null) {
      throw StateError(
        'Attachment steer delivery requires the attachment store.',
      );
    }
    return store.loadAdmission(
      sessionId: sessionId,
      admissionId: requestId,
      attachmentIds: steer.attachmentIds,
    );
  }
}
