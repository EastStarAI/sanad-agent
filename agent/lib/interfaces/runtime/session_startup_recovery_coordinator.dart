import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_request_answer.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/background_task_restart_reconciler.dart';

import 'platform_runtime_bridge.dart';
import 'session_queue_coordinator.dart';
import 'session_recovery_restorer.dart';
import 'session_run_orchestrator.dart' show SuspendedRun;
import 'suspended_checkpoint_store.dart';

typedef PersistedSuspendedDecisionResumer =
    Future<bool> Function({
      required SuspendedCheckpoint checkpoint,
      required Future<void> Function(GatewayResponse response) emitResponse,
    });

/// Owns the startup orchestration around persisted-state restoration: pending
/// stop-draft reconciliation, restorer construction, decision reclaim
/// scheduling, and the restore-failure fallback.
class SessionStartupRecoveryCoordinator {
  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final SessionQueueCoordinator _queueCoordinator;
  final Map<String, SuspendedRun> _suspendedEvents;
  final Set<String> _busySessions;
  final PersistedSuspendedDecisionResumer? _resumePersistedSuspendedDecision;
  final PersistedSuspendedDecisionResumer? _resumePersistedBackgroundDecision;
  final void Function(GatewayResponse response) _emitResponse;
  final bool Function(String sessionId) _canDrainQueue;
  final Logger _logger;
  final Future<void> Function({
    required GatewayEvent event,
    required AgentTurnRequest turnRequest,
    required AgentRunner agentRunner,
    required bool isResume,
  })
  _runRestoredTurnCallback;
  final Future<void> Function(String sessionId) _resumeRestoredSuspendedCallback;

  SessionStartupRecoveryCoordinator({
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required SessionQueueCoordinator queueCoordinator,
    required Map<String, SuspendedRun> suspendedEvents,
    required Set<String> busySessions,
    required PersistedSuspendedDecisionResumer? resumePersistedSuspendedDecision,
    PersistedSuspendedDecisionResumer? resumePersistedBackgroundDecision,
    required void Function(GatewayResponse response) emitResponse,
    required bool Function(String sessionId) canDrainQueue,
    required Logger logger,
    required Future<void> Function({
      required GatewayEvent event,
      required AgentTurnRequest turnRequest,
      required AgentRunner agentRunner,
      required bool isResume,
    })
    runRestoredTurnCallback,
    required Future<void> Function(String sessionId)
    resumeRestoredSuspendedCallback,
  }) : _getPersistedState = getPersistedState,
       _queueCoordinator = queueCoordinator,
       _suspendedEvents = suspendedEvents,
       _busySessions = busySessions,
       _resumePersistedSuspendedDecision = resumePersistedSuspendedDecision,
       _resumePersistedBackgroundDecision = resumePersistedBackgroundDecision,
       _emitResponse = emitResponse,
       _canDrainQueue = canDrainQueue,
       _logger = logger,
       _runRestoredTurnCallback = runRestoredTurnCallback,
       _resumeRestoredSuspendedCallback = resumeRestoredSuspendedCallback;

  Future<void> restorePersistedState() async {
    // Older builds wrote post-answer `approved`/`denied` checkpoint rows and
    // could leave a checkpoint whose result already committed. Retire both
    // before reconciliation or recovery reads any status.
    _getPersistedState()?.retireLegacySuspendedCheckpointStatuses();
    _getPersistedState()?.deleteSuspendedCheckpointsWithResultInHistory();
    final restartRecoveries =
        _getPersistedState()?.pendingInputs.reconcileAfterRestart() ??
        const <Never>[];
    for (final outcome in restartRecoveries) {
      _emitResponse(
        GatewayResponse(
          sessionId: outcome.sessionId,
          message: Message(
            role: MessageRole.system,
            metadata: {
              'canonical_event_type': 'session.stop_draft_recovery',
              'canonical_payload': outcome.toPayload(),
            },
          ),
          isComplete: true,
        ),
      );
    }
    // The durable background records are settled before recovery inspects the
    // work items, so a record and a restored turn can never both produce the
    // same call's outcome. Delivery waits until recovery has classified every
    // session, so an entry never races the turn it belongs to.
    final backgroundReconciler =
        getIt.isRegistered<BackgroundTaskRestartReconciler>()
        ? getIt<BackgroundTaskRestartReconciler>()
        : null;
    await backgroundReconciler?.settleAfterRestart();
    final restorer = _createRecoveryRestorer();
    await restorer.restorePersistedState();
    await _settleExpiredWaits();
    final decisionResumer = _resumePersistedSuspendedDecision;
    final backgroundDecisionResumer = _resumePersistedBackgroundDecision;
    if (decisionResumer != null || backgroundDecisionResumer != null) {
      final checkpoints = await listRecoverableSuspensions();
      for (final checkpoint in checkpoints.where(
        (candidate) =>
            candidate.status == 'decision_ready' &&
            candidate.resolvedDecision != null,
      )) {
        final active = _getPersistedState()?.findActiveWorkItem(
          checkpoint.sessionId,
        );
        final executingTools = List<String>.from(
          active?.continuationMetadata['currently_executing_tools'] as List? ??
              const [],
        );
        if (active?.state == SessionWorkState.waiting &&
            executingTools.contains(checkpoint.toolCallId)) {
          if (decisionResumer != null) {
            _scheduleReclaim(decisionResumer, checkpoint, 'suspended decision');
          }
          continue;
        }
        if (backgroundDecisionResumer == null) continue;
        final hasUnfinishedBackgroundTask =
            _getPersistedState()?.backgroundTasks
                .findTasksForSession(checkpoint.sessionId)
                .any(
                  (task) =>
                      task.toolCallId == checkpoint.toolCallId &&
                      !task.status.isTerminal,
                ) ??
            false;
        if (!hasUnfinishedBackgroundTask) continue;
        _scheduleReclaim(
          backgroundDecisionResumer,
          checkpoint,
          'background suspended decision',
        );
      }
    }
  }

  /// Settles question/secret waits whose durable task deadline passed while
  /// the Agent was off, with the same status-checked write the live timeout
  /// uses. The reclaim loop below then delivers the timed-out outcome once;
  /// a wait whose deadline has not passed is untouched and stays open.
  Future<void> _settleExpiredWaits() async {
    final persisted = _getPersistedState();
    if (persisted == null) return;
    final now = DateTime.now();
    for (final checkpoint in await listRecoverableSuspensions()) {
      if (checkpoint.status != 'awaiting_permission' ||
          checkpoint.resolvedDecision != null) {
        continue;
      }
      if (checkpoint.toolName != InteractiveRequestAnswer.askUserToolName &&
          checkpoint.toolName != SecretToolNames.request) {
        continue;
      }
      DateTime? deadline;
      for (final task in persisted.backgroundTasks.findTasksForSession(
        checkpoint.sessionId,
      )) {
        if (task.toolCallId == checkpoint.toolCallId && !task.status.isTerminal) {
          deadline = task.deadlineAt;
          break;
        }
      }
      if (deadline == null || deadline.isAfter(now)) continue;
      persisted.claimSuspendedCheckpointDecision(
        requestId: checkpoint.requestId,
        status: 'decision_ready',
        resolvedDecision: InteractiveRequestAnswer.timedOutDecision(
          checkpoint.toolName,
        ),
      );
    }
  }

  /// Per-conversation reclaim chains: one conversation's persisted decisions
  /// resume one after the other (the next starts when the last ended, in
  /// success or failure), while different conversations stay parallel. Two
  /// concurrent resumes of one conversation would rewrite the same history.
  final Map<String, Future<void>> _reclaimChains = {};

  void _scheduleReclaim(
    PersistedSuspendedDecisionResumer resumer,
    SuspendedCheckpoint checkpoint,
    String label,
  ) {
    final previous =
        _reclaimChains[checkpoint.sessionId] ?? Future<void>.value();
    late final Future<void> chained;
    chained = previous.then((_) async {
      try {
        final decision = checkpoint.resolvedDecision;
        if (decision != null &&
            InteractiveRequestAnswer.kindOf(checkpoint.toolName) !=
                InteractiveRequestKind.permission &&
            InteractiveRequestAnswer.decisionTimedOut(decision) &&
            getIt.isRegistered<PlatformRuntimeBridge>()) {
          await getIt<PlatformRuntimeBridge>().publishRestoredTimeout(
            requestId: checkpoint.requestId,
            sessionId: checkpoint.sessionId,
            toolName: checkpoint.toolName,
            decision: decision,
          );
        }
        await resumer(
          checkpoint: checkpoint,
          emitResponse: (response) async => _emitResponse(response),
        );
      } catch (error, stackTrace) {
        _logger.severe(
          'Failed to reclaim a persisted $label.',
          error,
          stackTrace,
        );
      }
    }).whenComplete(() {
      if (identical(_reclaimChains[checkpoint.sessionId], chained)) {
        _reclaimChains.remove(checkpoint.sessionId);
      }
    });
    _reclaimChains[checkpoint.sessionId] = chained;
  }

  /// Gate F.1 fallback: when startup restore fails partway, do not leave
  /// persisted work in an unknown silent state. Instead, convert each
  /// affected session into a controllable blocked notice so the client can
  /// retry, change provider, or stop explicitly.
  SessionRecoveryRestorer _createRecoveryRestorer() => SessionRecoveryRestorer(
    getPersistedState: _getPersistedState,
    queueCoordinator: _queueCoordinator,
    canDrainQueue: _canDrainQueue,
    suspendedEvents: _suspendedEvents,
    busySessions: _busySessions,
    listAwaitingSuspensions:
        _resumePersistedSuspendedDecision == null &&
            _resumePersistedBackgroundDecision == null
        ? listAwaitingSuspensions
        : listRecoverableSuspensions,
    runTurnCallback:
        ({
          required GatewayEvent event,
          required AgentTurnRequest turnRequest,
          required AgentRunner agentRunner,
          required bool isResume,
        }) => _runRestoredTurnCallback(
          event: event,
          turnRequest: turnRequest,
          agentRunner: agentRunner,
          isResume: isResume,
        ),
    resumeSuspendedCallback: _resumeRestoredSuspendedCallback,
  );

  void markRestoreFailureAsBlocked({Object? error}) {
    _createRecoveryRestorer().markRestoreFailureAsBlocked(error: error);
  }

  Future<List<SuspendedCheckpoint>> listAwaitingSuspensions() {
    if (!getIt.isRegistered<SuspendedCheckpointStore>()) {
      return Future.value(const <SuspendedCheckpoint>[]);
    }
    return getIt<SuspendedCheckpointStore>().listAwaitingPermission();
  }

  Future<List<SuspendedCheckpoint>> listRecoverableSuspensions() {
    if (!getIt.isRegistered<SuspendedCheckpointStore>()) {
      return Future.value(const <SuspendedCheckpoint>[]);
    }
    return getIt<SuspendedCheckpointStore>().listRecoverable();
  }
}
