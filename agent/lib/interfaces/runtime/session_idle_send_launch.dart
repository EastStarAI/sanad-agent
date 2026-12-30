part of 'session_run_orchestrator.dart';

/// Starts one idle Send: admission stores the root with its running owner,
/// echoes it, and the turn begins from the same committed row.
extension SessionIdleSendLaunch on SessionRunOrchestrator {
  Future<void> _launchIdleSend({
    required GatewayEvent event,
    required AgentTurnRequest turnRequest,
    required DateTime receivedAt,
    required TurnStageTrace? trace,
  }) async {
    final runId = event.runId ?? 'run_${DateTime.now().microsecondsSinceEpoch}';
    final effectiveRequest = turnRequest.requestId == null
        ? turnRequest.copyWith(
            requestId: _queueCoordinator.effectiveRequestId(event, turnRequest),
          )
        : turnRequest;
    await _sendAdmission.admitImmediate(
      event: event,
      request: effectiveRequest,
      receivedAt: receivedAt,
      runId: runId,
      trace: trace,
      startTurn: (workItemId, precommittedRoot) =>
          TurnStageTrace.runIfActive(
            trace,
            () => _runTurn(
              event: event,
              turnRequest: effectiveRequest,
              workItemId: workItemId,
              runId: runId,
              precommittedRoot: precommittedRoot,
            ),
          ),
    );
  }
}
