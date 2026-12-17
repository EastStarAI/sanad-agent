import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/history_heal_repair_coordinator.dart';
import 'package:sanad_agent/engine/runtime/turn_acceptance_coordinator.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_work_item_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';

/// Runs pre-accept validation, synchronous owner-checked root acceptance and
/// the immediate producer echo before discovery and provider work. Returns
/// `false` when the run must stop without entering the stream.
class TurnAcceptanceStage {
  const TurnAcceptanceStage();

  Future<bool> admit({
    required GatewayEvent event,
    required AgentTurnRequest turnRequest,
    required AgentRunner agentRunner,
    required SessionManager sessionManager,
    required LocalRuntimeOrchestrator runtimeOrchestrator,
    required PersistedRuntimeStateRepository? persistedState,
    required String runId,
    required int generation,
    required String? workItemId,
    required bool isResume,
    required bool rootPrecommitted,
    required bool Function() isOwnerCurrent,
    required void Function(GatewayResponse response) emitResponse,
  }) async {
    final requestId = turnRequest.requestId;
    if (!isOwnerCurrent()) return false;
    agentRunner.setTurnRequestId(requestId);
    agentRunner.configureTurnRouteForAcceptance(
      providerId: turnRequest.effectiveProviderInstanceId,
      model: turnRequest.model,
      thinkingMode: turnRequest.thinkingMode,
      requestId: requestId,
    );
    await agentRunner.admitCapabilityBeforeAcceptance();
    agentRunner.applyTurnSwitchBeforeAcceptance();
    if (!isOwnerCurrent()) return false;
    final attachments = runtimeOrchestrator.prepareTurnAttachments(
      agentRunner,
      turnRequest,
    );
    final repairCoordinator = persistedState == null || workItemId == null
        ? null
        : HistoryHealRepairCoordinator(
            state: persistedState.state,
            persistedState: persistedState,
          );
    final outcome = const TurnAcceptanceCoordinator().accept(
      runner: agentRunner,
      sessionManager: sessionManager,
      persistedState: persistedState,
      sessionId: event.sessionId,
      runId: runId,
      generation: generation,
      workItemId: workItemId,
      requestId: requestId,
      content: turnRequest.message,
      attachmentIds: [for (final a in attachments) a.id],
      isResume: isResume,
      rootPrecommitted: rootPrecommitted,
      isOwnerCurrent: isOwnerCurrent,
      emitEcho: (root) {
        final callback = agentRunner.emitRootCommittedForAcceptedRoot(root);
        if (callback is Future) {
          callback.ignore();
        }
      },
      receivedAt: DateTime.now(),
      expectedHistoryRevision:
          sessionManager.getSessionRecord(event.sessionId)?.historyRevision,
      repairCoordinator: repairCoordinator,
    );
    if (!outcome.shouldProceed) {
      final code = outcome.errorCode;
      if (code != null && isOwnerCurrent()) {
        if (persistedState != null && workItemId != null) {
          // A non-proceed acceptance after work-item creation (duplicate,
          // conflict, expired, unresolved heal conflict) must release only the
          // work item this run still owns. Stop/newer owners already own their
          // cancellation, so never touch an item when ownership is stale.
          persistedState.transitionOwnedWorkItem(
            sessionId: event.sessionId,
            workItemId: workItemId,
            toState: SessionWorkState.cancelled,
          );
        }
        emitResponse(
          GatewayResponse(
            sessionId: event.sessionId,
            platformId: event.platformId,
            message: Message(
              role: MessageRole.system,
              content: 'Request rejected: $code',
              metadata: {
                'error_code': code,
                'request_id': ?requestId,
                'origin_message_id': outcome.classification?.existingMessageId,
              },
            ),
            isComplete: true,
            runId: runId,
            requestId: requestId,
            turnId: outcome.classification?.turnId,
          ),
        );
      }
      return false;
    }
    if (!isOwnerCurrent()) return false;
    await agentRunner.notifyAcceptedRootIfNeeded();
    return isOwnerCurrent();
  }
}
