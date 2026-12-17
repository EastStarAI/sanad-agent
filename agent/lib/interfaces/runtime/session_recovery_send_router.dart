import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/evolution/db/runtime/session_route_mutation_coordinator.dart';
import 'package:sanad_agent/evolution/models/session_route_transition.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';

import 'session_queue_coordinator.dart';
import 'session_run_orchestrator.dart' show SuspendedRun;
import 'session_turn_executor.dart';
import 'session_turn_request_helpers.dart' show overrideTurnRoute;

/// Decides and performs what a Send during recovery does.
///
/// Plan 30 Phase H §4: an `auto` message that arrives while a session is in
/// recovery updates the suspended run, the queue, and the session route, then
/// aborts the wait so the retry loop resumes on the new route.
///
/// Issue 442: a closed provider usage window is not a reason to wake the
/// waiting turn. The provider-instance hold makes that wait a provider-level
/// fact, so a Send that **stays on the held provider** queues once behind the
/// wait instead of waking it; an explicit switch to another provider keeps the
/// existing wake-and-resume route.
class SessionRecoverySendRouter {
  const SessionRecoverySendRouter();

  /// Whether an arriving Send wakes the waiting turn.
  bool wakesWaitingTurn({
    required RuntimeRecoveryService recovery,
    required String sessionId,
    required bool automaticDelivery,
    required String? requestedProviderInstanceId,
  }) {
    if (!automaticDelivery) return false;
    if (!recovery.hasActiveNotice(sessionId)) return false;
    final notice = recovery.activeNotice(sessionId);
    final heldProvider = notice?.providerInstanceId;
    // Only a validated usage-window reset suppresses the wake: an ordinary
    // throttle notice keeps its original wake-and-resume semantics.
    final staysOnHeldProvider =
        notice != null &&
        notice.status == RuntimeNoticeStatus.waiting &&
        notice.waitKind == RuntimeNotice.waitKindUsageWindowReset &&
        recovery.isUsageWindowHeld(heldProvider) &&
        (requestedProviderInstanceId == null ||
            requestedProviderInstanceId == heldProvider);
    return !staysOnHeldProvider;
  }

  /// Routes a wake-triggering Send to the new provider/model and aborts the
  /// wait so the existing recovery path resumes on that route.
  Future<void> routeSend({
    required RuntimeRecoveryService recovery,
    required String sessionId,
    required AgentTurnRequest turnRequest,
    required String? requestId,
    required Map<String, SuspendedRun> suspendedEvents,
    required SessionManager sessionManager,
    required SessionQueueCoordinator queueCoordinator,
    required SessionTurnExecutor turnExecutor,
    required String? Function(String providerInstanceId) defaultModelForProvider,
    required Future<void> Function(
      String sessionId, {
      String? providerInstanceId,
      String? modelId,
      String? recoveryReason,
      String? recoveryMessage,
    })
    resumeSuspended,
  }) async {
    final newProvider = turnRequest.effectiveProviderInstanceId;
    final newModel = turnRequest.model;

    // 1. Update suspended run in memory
    final suspended = suspendedEvents[sessionId];
    if (suspended != null) {
      suspendedEvents[sessionId] = SuspendedRun(
        event: suspended.event,
        request: overrideTurnRoute(
          suspended.request,
          providerInstanceId: newProvider,
          modelId: newModel,
          defaultModelForProvider: defaultModelForProvider,
        ),
        agentRunner: suspended.agentRunner,
        workItemId: suspended.workItemId,
      );
    }

    // 2. Update queue
    queueCoordinator.rewriteQueuedRoute(
      sessionId,
      providerInstanceId: newProvider,
      modelId: newModel,
      persist: !getIt.isRegistered<SessionRouteMutationCoordinator>(),
    );

    // 3. Update session preferences
    final currentSession = sessionManager.getSessionRecord(sessionId);
    final resolvedProvider = newProvider ?? currentSession?.providerId;
    final resolvedModel = newModel ?? currentSession?.model;
    if (resolvedProvider != null &&
        resolvedModel != null &&
        getIt.isRegistered<SessionRouteMutationCoordinator>()) {
      getIt<SessionRouteMutationCoordinator>().mutate(
        sessionId: sessionId,
        providerInstanceId: resolvedProvider,
        model: resolvedModel,
        source: SessionRouteSource.recovery,
        reason: 'recovery_message_route',
        requestId: turnRequest.requestId,
        publish: true,
      );
    } else {
      sessionManager.updateSessionModeling(
        sessionId,
        providerId: newProvider,
        model: newModel,
      );
    }

    // 4. Update the active AgentRunner's route so the retry loop uses the new
    // provider/model as soon as the wait is aborted (P1 fix).
    turnExecutor
        .getActiveRun(sessionId)
        ?.agentRunner
        .updateTurnRoute(providerId: newProvider, modelId: newModel);

    // 5. Abort the active wait or block
    recovery.abort(sessionId);

    // 6. If it was suspended/blocked, resume execution. If it was waiting,
    // aborting the wait above resumes the retry loop in the AgentRunner.
    if (suspended != null) {
      Future.microtask(
        () => resumeSuspended(
          sessionId,
          providerInstanceId: newProvider,
          modelId: newModel,
          recoveryReason: 'new_message',
          recoveryMessage: 'Resuming last request with the new route.',
        ),
      );
    } else {
      recovery.emitResuming(
        sessionId: sessionId,
        reason: 'new_message',
        requestId: requestId,
        providerInstanceId: newProvider,
        message: 'Resuming last request with the new route.',
      );
    }
  }
}
