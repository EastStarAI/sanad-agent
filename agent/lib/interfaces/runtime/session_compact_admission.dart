import 'dart:async';

import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/context/compaction_summarizer.dart';
import 'package:sanad_agent/engine/context/context_compaction_engine.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/engine/runtime/compaction_request_factory.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/manual_owner_projection.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:uuid/uuid.dart';

import 'local_runtime_orchestrator.dart';
import 'manual_compaction_reservation.dart';

/// Runs one session-scoped mutation on the shared Stop chain.
typedef SessionOperationSerializer =
    Future<T> Function<T>(String sessionId, Future<T> Function() action);

/// Admits one manual `/compact`: checks and the reservation under the shared
/// chain, preparation outside it, claim after, one reply before summary I/O.
class SessionCompactAdmission {
  SessionCompactAdmission({
    required Map<String, ManualCompactionReservation> owners,
    required bool Function(String sessionId) isSessionBusy,
    required bool Function() isControlledRestartDraining,
    required SessionOperationSerializer serializeOperation,
    required void Function(String sessionId) drainNextQueuedEvent,
    required SessionExecutionStateCoordinator? Function() executionState,
    void Function(ManualCompactionReservation reservation)? handOffPending,
  }) : _owners = owners,
       _isSessionBusy = isSessionBusy,
       _isControlledRestartDraining = isControlledRestartDraining,
       _serializeOperation = serializeOperation,
       _drainNextQueuedEvent = drainNextQueuedEvent,
       _executionState = executionState,
       _handOffPending = handOffPending;

  final Map<String, ManualCompactionReservation> _owners;

  /// Only a claimed reservation is a running owner; an admitted but unclaimed
  /// one never reaches the snapshot.
  final Set<String> _claimedCompactionIds = <String>{};
  final bool Function(String sessionId) _isSessionBusy;
  final bool Function() _isControlledRestartDraining;
  final SessionOperationSerializer _serializeOperation;
  final void Function(String sessionId) _drainNextQueuedEvent;
  final SessionExecutionStateCoordinator? Function() _executionState;
  final void Function(ManualCompactionReservation reservation)? _handOffPending;

  /// The legacy no-change reply: no boundary moved and no new token is added.
  static Map<String, dynamic> _noOp(String sessionId, String requestId) => {
    'session_id': sessionId,
    'request_id': requestId,
    'outcome': 'no_op',
  };

  static Map<String, dynamic> _busy(String sessionId, String requestId) => {
    'session_id': sessionId,
    'request_id': requestId,
    'outcome': CompactionFailureReason.sessionBusy.wireValue,
    'failure_reason': CompactionFailureReason.sessionBusy.wireValue,
    'failure_stage': CompactionFailureStage.preparation,
    'failure_cause': CompactionFailureCause.sessionBusy,
  };

  static Map<String, dynamic> _inProgress(
    String sessionId,
    String requestId,
  ) => {
    'session_id': sessionId,
    'request_id': requestId,
    'outcome': CompactionFailureReason.compactionInProgress.wireValue,
    'failure_reason': CompactionFailureReason.compactionInProgress.wireValue,
    'failure_stage': CompactionFailureStage.preparation,
    'failure_cause': CompactionFailureCause.compactionInProgress,
  };

  /// One result: a rejection, a no-op when Stop won before the claim, or an
  /// accepted id that is already claimed and guaranteed a terminal.
  Future<Map<String, dynamic>> admit({
    required String sessionId,
    required String requestId,
  }) async {
    // The snapshot projects the manual owner through this lookup: it owns no
    // work item, so there is no row for the execution aggregate to read.
    _executionState()?.manualOwners.findActiveManualOwner = _activeManualOwner;
    // Only checks and the reservation are under the chain.
    final boundaries = getIt.isRegistered<CompactionBoundaryRepository>()
        ? getIt<CompactionBoundaryRepository>()
        : null;
    final coordinator = getIt.isRegistered<CompactionCoordinator>()
        ? getIt<CompactionCoordinator>()
        : null;
    final reserved = await _serializeOperation<Object>(sessionId, () async {
      if (_isControlledRestartDraining()) return _busy(sessionId, requestId);
      if (_isSessionBusy(sessionId)) return _busy(sessionId, requestId);
      if (_owners.containsKey(sessionId)) {
        return _inProgress(sessionId, requestId);
      }
      if (boundaries?.findStartedForSession(sessionId) != null) {
        return _inProgress(sessionId, requestId);
      }
      if (coordinator == null || boundaries == null) {
        return {
          'session_id': sessionId,
          'request_id': requestId,
          'outcome': 'unavailable',
          'failure_reason': 'unavailable',
          'failure_stage': CompactionFailureStage.preparation,
          'failure_cause': CompactionFailureCause.unavailable,
        };
      }
      final reservation = ManualCompactionReservation(
        sessionId: sessionId,
        compactionId: const Uuid().v4(),
        requestId: requestId,
      );
      _owners[sessionId] = reservation;
      return reservation;
    });
    if (reserved is! ManualCompactionReservation) {
      return reserved as Map<String, dynamic>;
    }
    late final AgentRunner compactionRunner;
    final CompactionEngineRequest? engineRequest;
    try {
      compactionRunner = getIt<AgentRunner>(param1: sessionId);
      // Task 118b: the seed carries the next ordinary request's tools and
      // runtime context, so the summary pass keeps the ordinary tool list.
      final runtimeSystemPrompt = getIt.isRegistered<LocalRuntimeOrchestrator>()
          ? await getIt<LocalRuntimeOrchestrator>().prepareIdleRequest(
              agentRunner: compactionRunner,
              sessionId: sessionId,
            )
          : null;
      final providerSeed = await compactionRunner.prepareCompactionProviderSeed(
        runtimeSystemPrompt: runtimeSystemPrompt,
      );
      engineRequest = await CompactionRequestFactory.forSession(
        sessionId: sessionId,
        trigger: CompactionTrigger.manual,
        compactionId: reserved.compactionId,
        providerProjection: providerSeed.projection,
        providerTools: providerSeed.tools,
        providerRequestOptions: providerSeed.options.copyWith(
          cancellationScope: reserved.cancellationScope,
        ),
        normalizeProjection:
            compactionRunner.contextAssembler.withoutVolatileTail,
      );
    } on CompactionCancelled {
      // The terminal travels on the lifecycle event only; the correlated reply
      // keeps its legacy shape.
      settleOwner(reserved, drain: true);
      return _noOp(sessionId, requestId);
    } catch (error) {
      final diagnostics = CompactionDiagnostics.classify(
        error,
        stageHint: CompactionFailureStage.preparation,
      );
      settleOwner(reserved, drain: true);
      return {
        'session_id': sessionId,
        'request_id': requestId,
        'outcome': 'failed',
        'failure_reason': diagnostics.failureReason.wireValue,
        'failure_stage': diagnostics.stage,
        'failure_cause': diagnostics.cause,
      };
    }
    if (engineRequest == null) {
      settleOwner(reserved, drain: true);
      return {
        'session_id': sessionId,
        'request_id': requestId,
        'outcome': 'invalid_request',
        'failure_reason': 'invalid_request',
        'failure_stage': CompactionFailureStage.preparation,
        'failure_cause': CompactionFailureCause.invalidRequest,
      };
    }

    // Claim under the chain: the exact owner, and no other owner meanwhile.
    final refusal = await _serializeOperation<Map<String, dynamic>?>(
      sessionId,
      () async {
        if (!identical(_owners[sessionId], reserved) || !reserved.isClaimable) {
          return _noOp(sessionId, requestId);
        }
        if (_isSessionBusy(sessionId)) return _busy(sessionId, requestId);
        return null;
      },
    );
    if (refusal != null) {
      settleOwner(reserved, drain: true);
      return refusal;
    }

    final claimed = Completer<void>();
    final execution = _execute(reserved, engineRequest, claimed, compactionRunner);
    // The first of claim/terminal decides the reply: a Stop before the durable
    // claim answers no-op, never an accepted id the CLI would wait on.
    await Future.any<Object?>([claimed.future, execution]);
    if (!claimed.isCompleted) {
      final result = await execution;
      final error = result.error;
      if (error == null) {
        return _outcomeReply(sessionId, requestId, result.outcome);
      }
      final diagnostics = CompactionDiagnostics.classify(error);
      // No started row exists before the claim, so no compaction id: a Client
      // stays silent and lets the failed command card explain it (card 221).
      return {
        'session_id': sessionId,
        'request_id': requestId,
        'outcome': 'failed',
        'failure_reason': diagnostics.failureReason.wireValue,
        'failure_stage': diagnostics.stage,
        'failure_cause': diagnostics.cause,
      };
    }
    return {
      'session_id': sessionId,
      'request_id': requestId,
      'outcome': 'accepted',
      'phase': 'admitted',
      'compaction_id': reserved.compactionId,
    };
  }

  /// Runs the summary after the accepted reply and releases at its terminal.
  Future<({CompactionOutcome? outcome, Object? error})> _execute(
    ManualCompactionReservation reservation,
    CompactionEngineRequest request,
    Completer<void> claimed,
    AgentRunner compactionRunner,
  ) async {
    final coordinator = getIt<CompactionCoordinator>();
    try {
      final outcome = await coordinator.runCompaction(
        request: request,
        force: true,
        onClaimed: () {
          reservation.markClaimed();
          _claimedCompactionIds.add(request.compactionId);
          _projectManualOwner(request.sessionId);
          if (!claimed.isCompleted) claimed.complete();
        },
      );
      if (outcome?.status == CompactionStatus.completed) {
        await compactionRunner.runSessionStartCompactionHooks(
          cancellationScope: reservation.cancellationScope,
        );
        compactionRunner.compactionOrchestrator.noteCompactionCompleted();
      }
      return (outcome: outcome, error: null);
    } catch (error) {
      return (outcome: null, error: error);
    } finally {
      await reservation.cancellationScope.cancel();
      settleOwner(reservation, drain: true);
    }
  }

  Map<String, dynamic> _outcomeReply(
    String sessionId,
    String requestId,
    CompactionOutcome? outcome,
  ) {
    if (outcome == null || outcome.status == CompactionStatus.cancelled) {
      return _noOp(sessionId, requestId);
    }
    if (outcome.status == CompactionStatus.completed) {
      return {
        'session_id': sessionId,
        'request_id': requestId,
        'outcome': 'accepted',
        'compaction_id': outcome.compactionId,
      };
    }
    return {
      'session_id': sessionId,
      'request_id': requestId,
      'outcome': 'failed',
      'failure_reason': outcome.failureReason?.wireValue,
      // No started row reaches this branch, so no compaction id (card 221).
      if (outcome.failureStage != null) 'failure_stage': outcome.failureStage,
      if (outcome.failureCause != null) 'failure_cause': outcome.failureCause,
    };
  }

  ActiveManualOwner? _activeManualOwner(String sessionId) {
    final owner = _owners[sessionId];
    return owner == null || !_claimedCompactionIds.contains(owner.compactionId)
        ? null
        : (requestId: owner.requestId, startedAt: owner.startedAt);
  }

  /// Publishes the manual owner projection after the committed claim.
  void _projectManualOwner(String sessionId) =>
      _executionState()?.recompute(sessionId);

  /// Settles the exact owner once: clears the owner map, its claimed id and
  /// its exact wait notice, projects on the admission release path, and drains
  /// only when the settlement won, even if the projection throws. Stop clears
  /// and publishes the state itself, so it calls this without draining or
  /// projecting.
  void settleOwner(ManualCompactionReservation r, {bool drain = false}) {
    if (!identical(_owners[r.sessionId], r)) return;
    final handOff = r.isClaimable;
    _owners.remove(r.sessionId);
    _claimedCompactionIds.remove(r.compactionId);
    final settled = r.settle();
    try {
      if (getIt.isRegistered<RuntimeRecoveryService>()) {
        getIt<RuntimeRecoveryService>().clear(
          r.sessionId,
          runId: r.compactionId,
          persist: false,
          exactOwner: true,
        );
      }
      if (drain) _projectManualOwner(r.sessionId);
    } finally {
      // An untouched terminal hands its reserved rows off once, at the normal
      // FIFO position; a Send now or Stop that cancelled first took them.
      if (handOff) _handOffPending?.call(r);
      if (drain && settled) _drainNextQueuedEvent(r.sessionId);
    }
  }
}
