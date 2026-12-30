part of 'session_run_orchestrator.dart';

/// The background second-entry seams of the run orchestrator.
///
/// One owner for what a finished background task needs from a running daemon:
/// the shared decision chain, the live runner, the queue state, the idle wake,
/// and the retry that waits out a compaction. Keeping them here leaves the
/// turn-lifecycle file at its ratcheted size while the behavior stays one
/// implementation.
extension SessionBackgroundWake on SessionRunOrchestrator {
  /// The per-session decision chain the background second-entry delivery
  /// shares with Stop, Send now and pending-steer commands.
  SessionStopCoordinator get stopCoordinator => _stopCoordinator;

  /// The live runner of a running turn, or the runner of a parked run.
  ///
  /// A parked session (blocked or waiting to resume) is not idle: its
  /// suspended runner is reused by the resumed turn, whose history save would
  /// otherwise overwrite a row appended behind it. The entry waits for that
  /// runner's existing safe point instead.
  AgentRunner? activeRunnerFor(String sessionId) =>
      _turnExecutor.getActiveRun(sessionId)?.agentRunner ??
      _suspendedEvents[sessionId]?.agentRunner;

  bool hasQueuedEvents(String sessionId) =>
      _queueCoordinator.hasQueuedEvents(sessionId);

  /// The single end-of-work decision for a finished turn.
  ///
  /// One call per run, after the turn executor has released the session and
  /// drained any queued successor. `WorkNotificationProducer` decides
  /// `completed`/`failed` and all suppressions there; the executor calls this
  /// only for a real completion or a terminal failure, never for Stop.
  void _notifyTurnWorkEnded({
    required GatewayEvent event,
    required AgentTurnRequest turnRequest,
    required WorkNotificationOutcome outcome,
  }) {
    if (!getIt.isRegistered<WorkNotificationProducer>()) return;
    final requestId = turnRequest.requestId?.trim();
    final effectiveRequestId = (requestId == null || requestId.isEmpty)
        ? (event.runId?.trim().isNotEmpty == true
              ? event.runId!.trim()
              : 'turn:${DateTime.now().microsecondsSinceEpoch}')
        : requestId;
    final runCommand =
        turnRequest.metadata[runCommandTurnMetadataKey] == true ||
        runCommandMarkerInEventMetadata(event.metadata) ||
        runCommandMarkerInEventMetadata(turnRequest.metadata);
    final origin =
        event.origin ??
        (getIt.isRegistered<PlatformRuntimeBridge>()
            ? getIt<PlatformRuntimeBridge>().sessionOrigin(event.sessionId)
            : null);
    getIt<WorkNotificationProducer>().onTurnEnded(
      sessionId: event.sessionId,
      requestId: effectiveRequestId,
      outcome: outcome,
      isScheduled: event.platformId == 'cron',
      runCommand: runCommand,
      origin: origin,
    );
  }

  /// Release the session after a turn ended and retry any delivery the
  /// retiring runner left pending.
  void _notifyTurnComplete(String sessionId) {
    if (_sendNowInFlight.contains(sessionId)) return;
    _busySessions.remove(sessionId);
    if (!_suspendedEvents.containsKey(sessionId)) {
      _drainNextQueuedEvent(sessionId);
    }
    BackgroundResultDeliveryService.scheduleKeptDeliveryRetry(sessionId);
  }

  /// Release the session after a committed failed-turn close and retry any
  /// delivery the retiring runner left pending.
  void _notifyTurnClosed(String sessionId) {
    _suspendedEvents.remove(sessionId);
    _busySessions.remove(sessionId);
    _drainNextQueuedEvent(sessionId);
    BackgroundResultDeliveryService.scheduleKeptDeliveryRetry(sessionId);
  }

  void drainNextQueuedEvent(String sessionId) =>
      _drainNextQueuedEvent(sessionId);

  /// Runs [retry] after the session's compaction releases its history, so a
  /// second entry is never written into a history being replaced.
  void retryAfterCompaction(String sessionId, void Function() retry) {
    _postCompactionRetries
        .putIfAbsent(sessionId, () => <void Function()>{})
        .add(retry);
  }

  void _flushPostCompactionRetries(String sessionId) {
    final retries = _postCompactionRetries.remove(sessionId);
    if (retries == null) return;
    for (final retry in retries) {
      retry();
    }
  }

  /// Send now releases a running background task's hold; it never cancels it.
  void releaseBackgroundQueueHold(String sessionId) {
    if (getIt.isRegistered<ToolBackgroundRegistry>()) {
      getIt<ToolBackgroundRegistry>().releaseQueueHoldForSession(sessionId);
    }
  }

  /// Starts the turn that wakes an idle session for a finished background
  /// result with no queued message to fold it into.
  ///
  /// The result is already in history as a machine-origin entry, so the turn
  /// continues the conversation without committing a user root.
  Future<void> startBackgroundWake(String sessionId, String wakeId) async {
    final event = GatewayEvent(
      sessionId: sessionId,
      platformId: 'background',
      message: Message(role: MessageRole.user, content: ''),
    );
    final request = AgentTurnRequest(
      sessionId: sessionId,
      message: '',
      requestId: wakeId,
      metadata: const {'machine_continuation': true},
    );
    await _sendAdmission.admitImmediate(
      event: event,
      request: request,
      receivedAt: DateTime.now(),
      startTurn: (workItemId) => _runTurn(
        event: event,
        turnRequest: request,
        agentRunner: getIt<AgentRunner>(param1: sessionId),
        isResume: true,
        workItemId: workItemId,
      ),
    );
  }
}
