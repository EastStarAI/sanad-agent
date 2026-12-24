import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_exception.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/engine/runtime/tool_terminalization_service.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';

import 'manual_compaction_reservation.dart';
import 'background_result_delivery.dart';
import 'session_command_outcome_publisher.dart';
import 'session_queue_coordinator.dart';
import 'session_turn_executor.dart';

/// The Stop entry point a Stop-all dispatches through.
typedef SessionStopDispatch = Future<void> Function(
  String sessionId, {
  bool forceEmitStopped,
  bool preserveInteractiveWait,
});

/// Coordinates graceful and authoritative session stopping, active run
/// cancellation, tool terminalization, stop draft recovery, and queue draining.
class SessionStopCoordinator {
  /// Bound on waiting for an active run to unwind after a stop request.
  static const defaultRunStopCleanupTimeout = Duration(seconds: 5);

  SessionStopCoordinator({
    required SessionTurnExecutor turnExecutor,
    required SessionQueueCoordinator queueCoordinator,
    required Set<String> busySessions,
    required Map<String, Object?> suspendedEvents,
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required Future<List<SuspendedCheckpoint>> Function()
    listRecoverableSuspensions,
    required void Function(GatewayResponse) emitResponse,
    required void Function(String sessionId) drainNextQueuedEvent,
    required Map<String, ManualCompactionReservation> manualOwners,
    required this.settleManualOwner,
    this.runStopCleanupTimeout = defaultRunStopCleanupTimeout,
    Logger? logger,
  }) : _manualOwners = manualOwners,
       _turnExecutor = turnExecutor,
       _queueCoordinator = queueCoordinator,
       _busySessions = busySessions,
       _suspendedEvents = suspendedEvents,
       _getPersistedState = getPersistedState,
       _listRecoverableSuspensions = listRecoverableSuspensions,
       _emitResponse = emitResponse,
       _drainNextQueuedEvent = drainNextQueuedEvent,
       _logger = logger ?? Logger('SessionStopCoordinator');

  final SessionTurnExecutor _turnExecutor;
  final SessionQueueCoordinator _queueCoordinator;
  final Set<String> _busySessions;
  final Map<String, Object?> _suspendedEvents;
  final PersistedRuntimeStateRepository? Function() _getPersistedState;

  /// Read on every use, as the orchestrator getter was before extraction, so
  /// a stop never keeps a repository captured before its awaits.
  PersistedRuntimeStateRepository? get persistedState => _getPersistedState();
  final Future<List<SuspendedCheckpoint>> Function()
  _listRecoverableSuspensions;
  final void Function(GatewayResponse) _emitResponse;
  final void Function(String sessionId) _drainNextQueuedEvent;

  /// The orchestrator's one manual compaction owner map: the Stop decision
  /// invalidates and releases the matching owner instead of a second path.
  final Map<String, ManualCompactionReservation> _manualOwners;

  /// Settles one exact owner through the admission's single settlement point.
  final void Function(ManualCompactionReservation owner) settleManualOwner;
  final Duration runStopCleanupTimeout;
  final Logger _logger;

  final Map<String, Future<void>> _stopRequests = {};

  /// Per-session serial chain shared by full stops, active-turn interruptions,
  /// send-now promotion/finalization, and pending-steer cancellation. Two
  /// concurrent intents never coalesce: each waits its turn and evaluates
  /// independently, while ordinary stops keep their existing single-flight
  /// dedupe through `_stopRequests`.
  final Map<String, Future<void>> _interruptionTails = {};

  late final SessionCommandOutcomePublisher _outcomePublisher =
      SessionCommandOutcomePublisher(emit: _emitResponse);

  /// Runs one session-scoped mutation inside the shared serialization chain.
  Future<T> serializeSessionOperation<T>(
    String sessionId,
    Future<T> Function() action,
  ) => _serializeInterruption(sessionId, action);

  Future<T> _serializeInterruption<T>(
    String sessionId,
    Future<T> Function() action,
  ) {
    final previous = _interruptionTails[sessionId];
    final completer = Completer<void>();
    final tail = completer.future;
    _interruptionTails[sessionId] = tail;
    return () async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {
          // A failed earlier interruption never blocks the next one.
        }
      }
      try {
        return await action();
      } finally {
        if (identical(_interruptionTails[sessionId], tail)) {
          _interruptionTails.remove(sessionId);
        }
        completer.complete();
      }
    }();
  }

  /// Requests a stop for [sessionId] from outside the normal gateway event flow.
  ///
  /// Works in `waiting`, `blocked`, and `fatal` states independently of any
  /// client-side `processing` flag. It is idempotent: calling it from multiple
  /// clients or when the session is already idle is a safe no-op.
  Future<void> requestStop(
    String sessionId, {
    bool forceEmitStopped = false,
    String? stopRequestId,
    String? recoveryOwnerToken,
    String? stopRunId,
    bool preserveInteractiveWait = false,
    bool? preserveWaitingMessages,
  }) {
    final existing = _stopRequests[sessionId];
    if (existing != null) {
      return existing;
    }
    // Only the app's Stop button carries a recovery owner token and captures
    // drafts; an outside Stop (CLI, Retry, Edit, runtime stop) keeps the
    // waiting messages where they are. Shutdown forces the stopped event and
    // keeps clearing the queue.
    final preserve =
        preserveWaitingMessages ??
        (!forceEmitStopped &&
            (recoveryOwnerToken == null || recoveryOwnerToken.isEmpty));
    final future = _serializeInterruption(
      sessionId,
      () => _executeStop(
        sessionId,
        forceEmitStopped: forceEmitStopped,
        stopRequestId: stopRequestId,
        recoveryOwnerToken: recoveryOwnerToken,
        stopRunId: stopRunId,
        preserveInteractiveWait: preserveInteractiveWait,
        preserveWaitingMessages: preserve,
      ),
    );
    _stopRequests[sessionId] = future;
    void clearCompletedStop() {
      if (identical(_stopRequests[sessionId], future)) {
        _stopRequests.remove(sessionId);
      }
    }

    unawaited(
      future.then<void>(
        (_) => clearCompletedStop(),
        onError: (Object _, StackTrace _) => clearCompletedStop(),
      ),
    );
    return future;
  }

  /// Stops every session a daemon shutdown owns, including a session whose
  /// only owner is a manual compaction reservation. The caller supplies its
  /// own [requestStop] so an orchestrator override still applies.
  Future<void> requestStopAll({
    required SessionStopDispatch requestStop,
    bool preserveInteractiveWaits = false,
  }) async {
    final sessionIds = <String>{
      ..._busySessions,
      ..._suspendedEvents.keys,
      ..._queueCoordinator.sessionIds,
      ..._turnExecutor.activeSessionIds,
      ..._manualOwners.keys,
    };
    await Future.wait(
      sessionIds.map(
        (sessionId) => requestStop(
          sessionId,
          forceEmitStopped: true,
          preserveInteractiveWait: preserveInteractiveWaits,
        ),
      ),
    );
  }

  /// Interrupts only the active turn for an atomic pending-steer send-now.
  ///
  /// Unlike a full stop this never marks the session stopping, never captures
  /// stop-draft recovery, never drops queued events, and never terminalizes or
  /// cancels queued durable work. It cancels the live active run (or breaks a
  /// restored suspended/blocked/waiting recovery with no live run), clears the
  /// recovery notice/checkpoints so a suspended session can drain, prepares
  /// (but does not commit) the cancelled tool terminals, and returns the
  /// prepared durable interruption for the promotion transaction to commit and
  /// publish.
  Future<ActiveTurnInterruption> interruptActiveTurn({
    required String sessionId,
    Iterable<String> bufferedSteerRequestIds = const [],
  }) => serializeSessionOperation(
    sessionId,
    () => interruptActiveTurnUnserialized(
      sessionId: sessionId,
      bufferedSteerRequestIds: bufferedSteerRequestIds,
    ),
  );

  /// The un-serialized interruption body for callers that already hold the
  /// per-session serialization chain across interruption and promotion.
  Future<ActiveTurnInterruption> interruptActiveTurnUnserialized({
    required String sessionId,
    Iterable<String> bufferedSteerRequestIds = const [],
  }) => _executeInterruptActiveTurn(sessionId, bufferedSteerRequestIds);

  Future<ActiveTurnInterruption> _executeInterruptActiveTurn(
    String sessionId,
    Iterable<String> bufferedSteerRequestIds,
  ) async {
    final activeRun = _turnExecutor.getActiveRun(sessionId);
    // A manual reservation is not a turn: Send now cancels only that exact
    // owner, synchronously, and leaves every other notice untouched.
    final manualOwner = activeRun == null ? _manualOwners[sessionId] : null;
    final manualStopped = manualOwner?.requestStop() ?? false;
    final stoppedRunId = activeRun?.runId;
    final stoppedTurnId = activeRun?.turnId;
    final stoppedModelStepId = activeRun?.agentRunner.currentModelStepId;
    final store = persistedState;
    final activeWorkItems =
        store
            ?.findAllWorkItems(sessionId)
            .where(
              (item) =>
                  item.state == SessionWorkState.running ||
                  item.state == SessionWorkState.resuming ||
                  item.state == SessionWorkState.waiting ||
                  item.state == SessionWorkState.blocked,
            )
            .toList(growable: false) ??
        const [];
    final activeWorkItemIds = activeWorkItems
        .map((item) => item.workItemId)
        .toList(growable: false);
    final hadSuspendedRecovery =
        activeRun == null &&
        (_suspendedEvents.containsKey(sessionId) ||
            store?.findNotice(sessionId) != null);
    final hadWork =
        activeRun != null || activeWorkItems.isNotEmpty || hadSuspendedRecovery;

    Future<void>? stopFuture;
    var keptRequestIds = const <String>{};
    if (activeRun != null) {
      _logger.info('Send now: interrupting active run for session $sessionId');
      activeRun.agentRunner.removeBufferedPendingSteers(
        bufferedSteerRequestIds,
      );
      stopFuture = activeRun.requestStop();
      _releaseInFlightProjection(sessionId, activeRun: activeRun);
      if (getIt.isRegistered<RuntimeRecoveryService>()) {
        final recovery = getIt<RuntimeRecoveryService>();
        recovery.abort(sessionId, runId: activeRun.runId);
        recovery.clear(
          sessionId,
          reasonOverride: 'stopped',
          runId: activeRun.runId,
        );
      }
      persistedState?.deleteNotice(sessionId);
      await _awaitRunStop(sessionId, stopFuture);
    } else if (activeRun == null &&
        (activeWorkItems.isNotEmpty || hadSuspendedRecovery)) {
      _logger.info(
        'Send now: clearing suspended recovery without a live run for session '
        '$sessionId',
      );
      _releaseInFlightProjection(sessionId, activeRun: null);
      _suspendedEvents.remove(sessionId);
      if (getIt.isRegistered<RuntimeRecoveryService>()) {
        final recovery = getIt<RuntimeRecoveryService>();
        recovery.abort(sessionId);
        recovery.clear(sessionId, reasonOverride: 'stopped');
      }
      store?.deleteNotice(sessionId);
      keptRequestIds =
          store?.deleteSuspendedCheckpointsForSession(sessionId) ?? const {};
    }

    if (manualStopped) {
      _logger.info(
        'Send now: cancelling manual compaction for session $sessionId',
      );
      // requestStop() invalidated the scope (aborting its provider wait);
      // cancelling the claimed row and settling releases the owner so a slow
      // stop never holds the queue and a late commit cannot win the fence.
      if (getIt.isRegistered<CompactionCoordinator>()) {
        getIt<CompactionCoordinator>().cancelClaimed(manualOwner!.compactionId);
      }
      settleManualOwner(manualOwner!);
    }

    String? toolWorkItemId;
    String? toolRunId;
    int? toolGeneration;
    String? toolModelStepId;
    String? cleanupOutcome;
    if (activeRun != null && activeRun.workItemId != null) {
      toolWorkItemId = activeRun.workItemId;
      toolRunId = activeRun.runId;
      toolGeneration = activeRun.generation;
      toolModelStepId = stoppedModelStepId;
      final cleanupReport = activeRun.cancellationScope.report;
      cleanupOutcome =
          cleanupReport?.finalState.name ??
          activeRun.cancellationScope.state.name;
    } else if (activeRun == null && activeWorkItems.isNotEmpty) {
      final candidate = activeWorkItems.firstWhere(
        (item) =>
            item.state == SessionWorkState.running ||
            item.state == SessionWorkState.resuming,
        orElse: () => activeWorkItems.first,
      );
      final metadata = candidate.continuationMetadata;
      final ownerRunId = metadata['owner_run_id']?.toString();
      final ownerGeneration = switch (metadata['owner_generation']) {
        int() => metadata['owner_generation'] as int,
        _ => int.tryParse('${metadata['owner_generation'] ?? ''}'),
      };
      if (ownerRunId != null &&
          ownerRunId.isNotEmpty &&
          ownerGeneration != null) {
        toolWorkItemId = candidate.workItemId;
        toolRunId = ownerRunId;
        toolGeneration = ownerGeneration;
      }
    }

    final prepared =
        toolWorkItemId != null && toolRunId != null && toolGeneration != null
        ? ToolTerminalizationService(repository: store).prepareExecutingTools(
            sessionId: sessionId,
            history: activeRun?.agentRunner.history ?? const [],
            durableHistory: _durableHistory(sessionId),
            workItemId: toolWorkItemId,
            runId: toolRunId,
            generation: toolGeneration,
            modelStepId: toolModelStepId,
            cleanupOutcome: cleanupOutcome,
          )
        : const PreparedToolTerminals();

    return ActiveTurnInterruption(
      hadActiveTurn: activeRun != null,
      hadWork: hadWork,
      runId: stoppedRunId,
      turnId: stoppedTurnId,
      modelStepId: stoppedModelStepId,
      activeWorkItemIds: activeWorkItemIds,
      toolWorkItemId: toolWorkItemId,
      toolRunId: toolRunId,
      toolGeneration: toolGeneration,
      preparedToolTerminals: prepared,
      keptRequestIds: keptRequestIds,
    );
  }

  List<Message> _durableHistory(String sessionId) {
    if (!getIt.isRegistered<SessionManager>()) return const [];
    return getIt<SessionManager>().getMessages(sessionId);
  }

  /// Prepares (does not commit) the cancelled tool terminals of one durable
  /// owner. Pure: no memory or durable write.
  ///
  /// Shared by the interruption above and the parked-owner settlement so both
  /// commit the same paired call/result rows.
  PreparedToolTerminals prepareOwnerToolTerminals(
    String sessionId,
    SessionWorkItem owner, {
    List<Message> history = const [],
    String? modelStepId,
    String? cleanupOutcome,
  }) {
    final metadata = owner.continuationMetadata;
    final runId = metadata['owner_run_id']?.toString();
    final generation = switch (metadata['owner_generation']) {
      int() => metadata['owner_generation'] as int,
      _ => int.tryParse('${metadata['owner_generation'] ?? ''}'),
    };
    if (runId == null || runId.isEmpty || generation == null) {
      return const PreparedToolTerminals();
    }
    return ToolTerminalizationService(
      repository: persistedState,
    ).prepareExecutingTools(
      sessionId: sessionId,
      history: history,
      durableHistory: _durableHistory(sessionId),
      workItemId: owner.workItemId,
      runId: runId,
      generation: generation,
      modelStepId: modelStepId,
      cleanupOutcome: cleanupOutcome,
    );
  }

  Future<void> _awaitRunStop(String sessionId, Future<void> stopFuture) async {
    try {
      await stopFuture.timeout(runStopCleanupTimeout);
    } on TimeoutException {
      _logger.warning(
        'Run stop cleanup exceeded the bounded deadline for session '
        '$sessionId; publication remains invalidated.',
      );
    } on RuntimeRecoveryCancelled catch (error) {
      // Stop intentionally aborts an active recovery wait. The stream
      // cancellation can surface that expected lifecycle transition through
      // the subscription cancellation Future; durable cleanup must continue.
      _logger.info(
        'Runtime recovery cancelled while stopping session $sessionId: '
        '$error',
      );
    } on RuntimeRecoveryRequired catch (error) {
      // Recovery can race with Stop before stream cancellation completes.
      // Stop is authoritative and must still transition durable state to idle.
      _logger.info(
        'Runtime recovery transition superseded by stop for session '
        '$sessionId: $error',
      );
    }
  }

  Future<void> _executeStop(
    String sessionId, {
    required bool forceEmitStopped,
    required String? stopRequestId,
    required String? recoveryOwnerToken,
    required String? stopRunId,
    required bool preserveInteractiveWait,
    bool preserveWaitingMessages = false,
  }) async {
    if (preserveInteractiveWait &&
        await _tryPreserveInteractiveWait(sessionId)) {
      return;
    }
    final activeRun = _turnExecutor.getActiveRun(sessionId);
    // A stop that names a run (a blocked owner has no live `ActiveRun`) must
    // still report the identity it addressed, so clients can correlate the
    // acknowledgement with the in-flight execution they observed.
    final stoppedRunId = activeRun?.runId ?? stopRunId;
    final stoppedTurnId = activeRun?.turnId;
    final stoppedModelStepId = activeRun?.agentRunner.currentModelStepId;
    final manualOwner = _manualOwners[sessionId];
    final hadWork =
        forceEmitStopped ||
        activeRun != null ||
        manualOwner != null ||
        _busySessions.contains(sessionId) ||
        _suspendedEvents.containsKey(sessionId) ||
        _queueCoordinator.hasQueuedEvents(sessionId);
    final capturedWorkItemIds =
        persistedState
            ?.findAllWorkItems(sessionId)
            .where(
              (item) =>
                  item.state != SessionWorkState.completed &&
                  item.state != SessionWorkState.cancelled,
            )
            .map((item) => item.workItemId)
            .toSet() ??
        <String>{};
    if (hadWork) {
      persistedState?.markSessionStopping(
        sessionId,
        expectedWorkItemId: activeRun?.workItemId,
      );
    }
    final recoveryOutcome =
        stopRequestId == null ||
            recoveryOwnerToken == null ||
            recoveryOwnerToken.isEmpty
        ? null
        : persistedState?.executionState.captureStopRecovery(
            sessionId: sessionId,
            stopRequestId: stopRequestId,
            recoveryOwnerToken: recoveryOwnerToken,
          );
    if (activeRun != null && recoveryOutcome != null) {
      activeRun.agentRunner.removeBufferedPendingSteers(
        recoveryOutcome.items
            .where((item) => item.source == 'pending_steer')
            .map((item) => item.requestId),
      );
    }
    Future<void>? stopFuture;
    if (activeRun != null) {
      _logger.info(
        'Runtime stop: cancelling active run for session $sessionId',
      );
      // Invalidate synchronously before any await. Messages received while the
      // subscription cancellation is pending belong to the next generation and
      // must remain queued.
      stopFuture = activeRun.requestStop();
    }
    // The manual owner is invalidated synchronously with the run, so a summary
    // that has not committed cannot activate after this decision.
    manualOwner?.requestStop();
    if (getIt.isRegistered<PlatformRuntimeBridge>()) {
      await getIt<PlatformRuntimeBridge>().cancelPendingPermissionRequests(
        sessionId: sessionId,
      );
    }
    // The partial-stream projection belongs to the stopped owner. Releasing it
    // here (synchronously with the invalidation) keeps `get_session_history` /
    // `session show` from reporting a stopped session as `running` forever
    // (Task 134).
    _releaseInFlightProjection(sessionId, activeRun: activeRun);
    if (getIt.isRegistered<RuntimeRecoveryService>()) {
      getIt<RuntimeRecoveryService>().abort(sessionId, runId: activeRun?.runId);
    }
    // Clear only work that existed before the cancellation await. A new message
    // arriving after this point is intentionally preserved. An outside Stop
    // keeps the waiting messages and parks the queue instead: they stay visible
    // and actionable, and nothing starts until the user's next input.
    if (preserveWaitingMessages) {
      _queueCoordinator.park(sessionId);
    } else {
      _queueCoordinator.removePendingEvents(sessionId);
    }
    _suspendedEvents.remove(sessionId);
    // An explicit stop terminalizes the session's interactive waits, so the
    // durable checkpoints must not outlive the in-memory ones; otherwise the
    // history projection keeps reporting `pending_permission_request` (and
    // `session show` keeps reporting `needs_permission`) for a stopped session
    // (Task 134). A card whose call moved to the background is not one of those
    // waits: its record still owns it, so it keeps its checkpoint and card.
    final keptRequestIds =
        persistedState?.deleteSuspendedCheckpointsForSession(sessionId) ??
        const {};
    // Gate E.1: clear/stop must remove memory and durable state atomically.
    // The recovery service's in-memory notice and cancel token are cleared
    // here so requestStop (whether called from the event path or directly)
    // always leaves the session fully idle.
    if (getIt.isRegistered<RuntimeRecoveryService>()) {
      final recovery = getIt<RuntimeRecoveryService>();
      recovery.abort(sessionId, runId: activeRun?.runId);
      recovery.clear(
        sessionId,
        reasonOverride: 'stopped',
        runId: activeRun?.runId,
      );
    }
    // Stop is authoritative: a durable notice that outlived the in-memory
    // clear would resurrect a blocked/error state on the next history read
    // (`session show` falls back to the persisted notice). The session state
    // query must agree with the stop acknowledgement (Task 134).
    persistedState?.deleteNotice(sessionId);
    if (stopFuture != null) {
      await _awaitRunStop(sessionId, stopFuture);
    }
    if (activeRun != null && activeRun.workItemId != null) {
      final cleanupReport = activeRun.cancellationScope.report;
      final terminalRecords =
          ToolTerminalizationService(
            repository: persistedState,
          ).terminalizeExecutingTools(
            sessionId: sessionId,
            agentRunner: activeRun.agentRunner,
            workItemId: activeRun.workItemId!,
            runId: activeRun.runId,
            generation: activeRun.generation,
            modelStepId: stoppedModelStepId,
            cleanupOutcome:
                cleanupReport?.finalState.name ??
                activeRun.cancellationScope.state.name,
          );
      for (final record in terminalRecords) {
        _outcomePublisher.toolTerminalCancelled(
          sessionId: sessionId,
          record: record,
          turnId: stoppedTurnId,
          modelStepId: stoppedModelStepId,
        );
      }
    }
    // The exact owner stays mapped until its row is terminal: commit the
    // cancellation of the claimed summary before the acknowledgement and the
    // drain. A terminal another writer committed first is kept and is never
    // emitted again.
    if (manualOwner != null) {
      if (getIt.isRegistered<CompactionCoordinator>()) {
        getIt<CompactionCoordinator>().cancelClaimed(manualOwner.compactionId);
      }
      settleManualOwner(manualOwner);
    }
    final hasNewerDurableWork =
        persistedState
            ?.findAllWorkItems(sessionId)
            .any(
              (item) =>
                  item.state != SessionWorkState.completed &&
                  item.state != SessionWorkState.cancelled &&
                  !capturedWorkItemIds.contains(item.workItemId),
            ) ??
        false;
    // An outside Stop cancels only the work it ended; queued messages stay
    // durable and parked so they are neither lost nor sent by themselves.
    final keptQueuedWorkItemIds = preserveWaitingMessages
        ? (persistedState
                  ?.findQueuedWorkItems(sessionId)
                  .map((item) => item.workItemId)
                  .toSet() ??
              const <String>{})
        : const <String>{};
    final deferredExecutionChange = keptQueuedWorkItemIds.isNotEmpty
        ? persistedState?.cancelWorkItems(
            sessionId,
            capturedWorkItemIds.difference(keptQueuedWorkItemIds),
            publishExecutionChange: false,
          )
        : hasNewerDurableWork
        ? persistedState?.cancelWorkItems(
            sessionId,
            capturedWorkItemIds,
            publishExecutionChange: false,
          )
        : persistedState?.clearAllForSession(
            sessionId,
            publishExecutionChange: false,
          );
    if (hadWork) {
      _outcomePublisher.stopped(
        sessionId: sessionId,
        runId: stoppedRunId,
        turnId: stoppedTurnId,
        modelStepId: stoppedModelStepId,
        keptRequestIds: keptRequestIds,
      );
      // Durable cleanup is already committed, but response delivery is
      // asynchronous while execution-snapshot publication is synchronous.
      // Let the cancelled tool terminal and stopped acknowledgement reach
      // clients before publishing the final idle/queued snapshot.
      await Future<void>.delayed(Duration.zero);
    }
    if (deferredExecutionChange != null) {
      persistedState?.executionState.publishCommittedChange(
        deferredExecutionChange,
      );
    }
    if (recoveryOutcome != null) {
      _emitResponse(
        GatewayResponse(
          sessionId: sessionId,
          message: Message(
            role: MessageRole.system,
            metadata: {
              'canonical_event_type': 'session.stop_draft_recovery',
              'canonical_payload': recoveryOutcome.toPayload(),
            },
          ),
          isComplete: true,
        ),
      );
    }
    if (activeRun == null ||
        identical(_turnExecutor.getActiveRun(sessionId), activeRun) ||
        _turnExecutor.getActiveRun(sessionId) == null) {
      _turnExecutor.removeActiveRun(sessionId);
      _busySessions.remove(sessionId);
      if (!preserveWaitingMessages) {
        _drainNextQueuedEvent(sessionId);
      }
      BackgroundResultDeliveryService.scheduleKeptDeliveryRetry(sessionId);
    }
  }

  /// Drops the in-memory partial-stream snapshot owned by the run being
  /// stopped.
  ///
  /// `SessionManager.saveInFlightSnapshot` is an in-memory projection used by
  /// the history query to report `in_flight` (and by `session show` to derive
  /// `running`). Terminal commits and error paths clear it, but a stop (and a
  /// blocked recovery) previously left it behind, so an external `session stop`
  /// that had fully released durable work still observed `running` forever. A
  /// newer generation that already owns the session keeps its own projection.
  void _releaseInFlightProjection(
    String sessionId, {
    required ActiveRun? activeRun,
  }) {
    if (!getIt.isRegistered<SessionManager>()) return;
    final sessionManager = getIt<SessionManager>();
    if (!sessionManager.hasInFlightSnapshot(sessionId)) return;
    final currentRun = _turnExecutor.getActiveRun(sessionId);
    if (currentRun != null && !identical(currentRun, activeRun)) {
      return;
    }
    sessionManager.clearInFlightSnapshot(sessionId);
  }

  /// Preserves a session whose only unfinished work is awaiting user input
  /// (`system_ask_user` or a tool-permission decision) across a managed
  /// daemon shutdown. Startup recovery restores this exact wait instead of
  /// recording an unknown tool outcome, matching power-cut recovery.
  ///
  /// The condition mirrors [SessionRecoveryRestorer]'s interactive-wait
  /// detection: the active work item is `running`/`waiting`,
  /// `currently_executing_tools` is non-empty, and every id is owned by a
  /// suspended checkpoint for this session whose status is not
  /// `executing_tool` (an approved decision may already have started its
  /// side effect and keeps the existing interrupted-tool recovery).
  ///
  /// The live run is deliberately NOT cancelled: the awaiting tool owns the
  /// durable checkpoint and its cancellation path may delete it (the
  /// `system_ask_user` `finally` block). The exiting process abandons the
  /// in-memory wait while durable state stays truthful.
  Future<bool> _tryPreserveInteractiveWait(String sessionId) async {
    final store = _getPersistedState();
    if (store == null) return false;
    final activeItem = store.findActiveWorkItem(sessionId);
    if (activeItem == null ||
        (activeItem.state != SessionWorkState.running &&
            activeItem.state != SessionWorkState.waiting)) {
      return false;
    }
    final executingTools = List<String>.from(
      activeItem.continuationMetadata['currently_executing_tools'] as List? ??
          const [],
    );
    if (executingTools.isEmpty) return false;
    final unresolvedToolCallIds = <String>{};
    for (final checkpoint in await _listRecoverableSuspensions()) {
      if (checkpoint.sessionId == sessionId &&
          checkpoint.status != 'executing_tool') {
        unresolvedToolCallIds.add(checkpoint.toolCallId);
      }
    }
    if (!executingTools.every(unresolvedToolCallIds.contains)) {
      return false;
    }

    _logger.info(
      'Preserving interactive user-input wait for session $sessionId across '
      'daemon stop; startup recovery will restore the pending decision.',
    );
    if (activeItem.state == SessionWorkState.running) {
      store.transitionWorkItemState(
        workItemId: activeItem.workItemId,
        fromState: SessionWorkState.running,
        toState: SessionWorkState.waiting,
      );
    }
    _turnExecutor.removeActiveRun(sessionId);
    _busySessions.remove(sessionId);
    _suspendedEvents.remove(sessionId);
    return true;
  }
}

/// Result of the `interruptActiveTurn` interruption mode.
///
/// Carries the active-turn identities, the active (non-queued) durable work
/// item ids to cancel inside the promotion transaction, and the prepared but
/// uncommitted cancelled tool terminals.
class ActiveTurnInterruption {
  final bool hadActiveTurn;

  /// Whether any active turn or durable suspended/blocked recovery work was
  /// interrupted, so callers publish `stopped` even without a live `ActiveRun`.
  final bool hadWork;
  final String? runId;
  final String? turnId;
  final String? modelStepId;
  final List<String> activeWorkItemIds;
  final String? toolWorkItemId;
  final String? toolRunId;
  final int? toolGeneration;
  final PreparedToolTerminals preparedToolTerminals;

  /// Cards the interruption kept because their call moved to the background.
  final Set<String> keptRequestIds;

  const ActiveTurnInterruption({
    required this.hadActiveTurn,
    bool? hadWork,
    this.runId,
    this.turnId,
    this.modelStepId,
    this.activeWorkItemIds = const [],
    this.toolWorkItemId,
    this.toolRunId,
    this.toolGeneration,
    this.preparedToolTerminals = const PreparedToolTerminals(),
    this.keptRequestIds = const {},
  }) : hadWork = hadWork ?? hadActiveTurn;
}
