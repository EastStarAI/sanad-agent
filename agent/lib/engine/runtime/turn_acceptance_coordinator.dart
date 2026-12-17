import 'dart:async';

import '../../core/models/message.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/root_acceptance_evidence.dart';
import '../../evolution/session_manager.dart';
import '../agent_runner.dart';
import 'history_heal_repair_coordinator.dart';
import 'prepared_root_handoff.dart';

enum TurnAcceptanceDisposition {
  accepted,
  resumeProceed,
  precommittedProceed,
  duplicateNoOp,
  conflict,
  expired,
  stopped,
  refused,
}

class TurnAcceptanceOutcome {
  final TurnAcceptanceDisposition disposition;
  final PreparedRootHandoff? handoff;
  final RootAcceptanceClassification? classification;
  final HistoryHealRepairResult? repair;
  final String? errorCode;

  const TurnAcceptanceOutcome({
    required this.disposition,
    this.handoff,
    this.classification,
    this.repair,
    this.errorCode,
  });

  bool get accepted => disposition == TurnAcceptanceDisposition.accepted;
  bool get shouldProceed =>
      disposition == TurnAcceptanceDisposition.accepted ||
      disposition == TurnAcceptanceDisposition.resumeProceed ||
      disposition == TurnAcceptanceDisposition.precommittedProceed;
}

/// Synchronous owner-checked acceptance: classify duplicate/conflict/expired
/// evidence before repair or new work, run guarded repair under the current
/// owner and history revision, then commit the root with immutable evidence
/// and hand it off one-use to the stream before discovery/provider awaits.
class TurnAcceptanceCoordinator {
  const TurnAcceptanceCoordinator();

  TurnAcceptanceOutcome accept({
    required AgentRunner runner,
    required SessionManager sessionManager,
    required PersistedRuntimeStateRepository? persistedState,
    required String sessionId,
    required String runId,
    required int generation,
    required String? workItemId,
    required String? requestId,
    required String content,
    required List<String> attachmentIds,
    required bool isResume,
    required bool rootPrecommitted,
    required bool Function() isOwnerCurrent,
    required FutureOr<void> Function(Message) emitEcho,
    DateTime? receivedAt,
    int? expectedHistoryRevision,
    HistoryHealRepairCoordinator? repairCoordinator,
  }) {
    if (isResume) {
      return const TurnAcceptanceOutcome(
        disposition: TurnAcceptanceDisposition.resumeProceed,
      );
    }
    if (rootPrecommitted) {
      return const TurnAcceptanceOutcome(
        disposition: TurnAcceptanceDisposition.precommittedProceed,
      );
    }
    if (!isOwnerCurrent()) {
      return const TurnAcceptanceOutcome(
        disposition: TurnAcceptanceDisposition.stopped,
      );
    }

    RootAcceptanceClassification? classification;
    if (requestId != null &&
        requestId.isNotEmpty &&
        persistedState != null) {
      final incomingDigest = RootAcceptanceEvidence.digestFor(
        content: content,
        attachmentIds: attachmentIds,
      );
      classification = const RootAcceptanceStore().classify(
        db: persistedState.state.db,
        sessionId: sessionId,
        requestId: requestId,
        incomingDigest: incomingDigest,
      );
      switch (classification.kind) {
        case RootAcceptanceClassificationKind.duplicateNoOp:
          return TurnAcceptanceOutcome(
            disposition: TurnAcceptanceDisposition.duplicateNoOp,
            classification: classification,
            errorCode: classification.code ?? 'duplicate_request',
          );
        case RootAcceptanceClassificationKind.conflict:
          return TurnAcceptanceOutcome(
            disposition: TurnAcceptanceDisposition.conflict,
            classification: classification,
            errorCode: classification.code ?? 'request_id_conflict',
          );
        case RootAcceptanceClassificationKind.expired:
          return TurnAcceptanceOutcome(
            disposition: TurnAcceptanceDisposition.expired,
            classification: classification,
            errorCode:
                classification.code ?? 'acceptance_evidence_expired',
          );
        case RootAcceptanceClassificationKind.acceptedNew:
          break;
      }
    }

    if (!isOwnerCurrent()) {
      return const TurnAcceptanceOutcome(
        disposition: TurnAcceptanceDisposition.stopped,
      );
    }

    HistoryHealRepairResult? repair;
    if (repairCoordinator != null &&
        workItemId != null &&
        expectedHistoryRevision != null) {
      repair = repairCoordinator.repairIfNeeded(
        sessionId: sessionId,
        workItemId: workItemId,
        runId: runId,
        generation: generation,
        expectedHistoryRevision: expectedHistoryRevision,
        isOwnerCurrent: isOwnerCurrent,
      );
      if (repair.conflict && isOwnerCurrent()) {
        // A concurrent history write may have moved the revision between the
        // caller's capture and the guarded transaction. Reload once and retry
        // the same owner/protection CAS before giving up.
        final reloadedRevision = sessionManager
            .getSessionRecord(sessionId)
            ?.historyRevision;
        if (reloadedRevision != null) {
          repair = repairCoordinator.repairIfNeeded(
            sessionId: sessionId,
            workItemId: workItemId,
            runId: runId,
            generation: generation,
            expectedHistoryRevision: reloadedRevision,
            isOwnerCurrent: isOwnerCurrent,
          );
        }
      }
      if (repair.conflict) {
        return TurnAcceptanceOutcome(
          disposition: isOwnerCurrent()
              ? TurnAcceptanceDisposition.refused
              : TurnAcceptanceDisposition.stopped,
          repair: repair,
          errorCode: isOwnerCurrent() ? 'history_repair_conflict' : null,
        );
      }
    }

    if (!isOwnerCurrent()) {
      return const TurnAcceptanceOutcome(
        disposition: TurnAcceptanceDisposition.stopped,
      );
    }

    final root = runner.commitRootForAcceptance(
      userContent: content,
      requestId: requestId,
      receivedAt: receivedAt,
    );
    emitEcho(root);
    final handoff = PreparedRootHandoff(
      sessionId: sessionId,
      requestId: requestId,
      runId: runId,
      generation: generation,
      workItemId: workItemId,
      root: root,
      echoDelivered: true,
    );
    runner.stagePreparedRoot(handoff);
    return TurnAcceptanceOutcome(
      disposition: TurnAcceptanceDisposition.accepted,
      handoff: handoff,
      classification: classification,
      repair: repair,
    );
  }
}
