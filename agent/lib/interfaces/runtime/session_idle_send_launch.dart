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
    // An idle Send stores its root with its admission transaction, so the
    // event that created it carries the idempotent marker a restart recovers
    // without echoing the root a second time.
    final admissionEvent = persistedState == null
        ? event
        : GatewayEvent(
            sessionId: event.sessionId,
            platformId: event.platformId,
            type: event.type,
            message: event.message,
            metadata: {...event.metadata, 'root_precommitted': true},
            runId: event.runId,
            turnRequest: event.turnRequest,
            origin: event.origin,
          );
    final runId = event.runId ?? 'run_${DateTime.now().microsecondsSinceEpoch}';
    await _sendAdmission.admitImmediate(
      event: admissionEvent,
      request: turnRequest,
      receivedAt: receivedAt,
      runId: runId,
      trace: trace,
      startTurn: (workItemId, precommittedRoot) =>
          TurnStageTrace.runIfActive(trace, () async {
            final AgentRunner agentRunner;
            try {
              agentRunner = getIt<AgentRunner>(param1: event.sessionId);
            } catch (e, stack) {
              await _failTurnBeforeRunner(
                event: event,
                turnRequest: turnRequest,
                workItemId: workItemId,
                runId: runId,
                turnId: precommittedRoot == null
                    ? null
                    : MessageHistoryIdentity.read(precommittedRoot).turnId,
                error: e,
                stack: stack,
              );
              return;
            }
            return _runTurn(
              event: admissionEvent,
              turnRequest: turnRequest,
              agentRunner: agentRunner,
              workItemId: workItemId,
              runId: runId,
              precommittedRoot: precommittedRoot,
            );
          }),
    );
  }

  /// Closes an admitted turn whose runner could not be constructed: the
  /// stored root stays visible, the owned work item is cancelled, and the
  /// caller gets the ordinary typed failure so a retry is possible.
  Future<void> _failTurnBeforeRunner({
    required GatewayEvent event,
    required AgentTurnRequest turnRequest,
    required String? workItemId,
    required String runId,
    required String? turnId,
    required Object error,
    required StackTrace stack,
  }) async {
    final redacted = const SecretsRedactor().redact(error.toString());
    _logger.severe(
      'Turn preparation failed for session ${event.sessionId}: $redacted',
      error,
      stack,
    );
    final store = persistedState;
    if (store != null && workItemId != null) {
      store.transitionOwnedWorkItem(
        sessionId: event.sessionId,
        workItemId: workItemId,
        toState: SessionWorkState.cancelled,
      );
    }
    if (getIt.isRegistered<RuntimeRecoveryService>()) {
      final recovery = getIt<RuntimeRecoveryService>();
      if (recovery.activeNotice(event.sessionId)?.runId == runId) {
        recovery.clear(event.sessionId, runId: runId);
      }
    }
    _emitResponse(
      GatewayResponse(
        sessionId: event.sessionId,
        platformId: event.platformId,
        message: Message(
          role: MessageRole.assistant,
          content: 'Error: $redacted',
          metadata: const {
            'error_code': SessionTurnExecutor.turnFailedErrorCode,
          },
        ),
        isComplete: true,
        runId: runId,
        turnId: turnId,
        requestId: turnRequest.requestId,
      ),
    );
    _notifyTurnComplete(event.sessionId);
  }
}
