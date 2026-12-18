import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'session_failure_persistence_release.dart';
import 'session_queue_coordinator.dart';

typedef QueuedTurnRunner =
    Future<void> Function({
      required GatewayEvent event,
      required AgentTurnRequest turnRequest,
      required AgentRunner agentRunner,
      bool isResume,
      String? workItemId,
    });

/// Owns queued-turn drain gating, failure-persistence recovery release, FIFO
/// claim and microtask dispatch for one session.
class SessionQueueDrainCoordinator {
  final _logger = Logger('SessionQueueDrainCoordinator');
  final SessionQueueCoordinator _queueCoordinator;
  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final bool Function() _controlledRestartDraining;
  final Set<String> _sendNowInFlight;
  final Set<String> _busySessions;
  final bool Function(String sessionId) _isSessionBusy;
  final bool Function(String sessionId) _isSessionCompacting;
  final AgentRunner Function(String sessionId) _getAgentRunner;
  final QueuedTurnRunner _runTurn;

  SessionQueueDrainCoordinator({
    required SessionQueueCoordinator queueCoordinator,
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required bool Function() controlledRestartDraining,
    required Set<String> sendNowInFlight,
    required Set<String> busySessions,
    required bool Function(String sessionId) isSessionBusy,
    required bool Function(String sessionId) isSessionCompacting,
    required AgentRunner Function(String sessionId) getAgentRunner,
    required QueuedTurnRunner runTurn,
  }) : _queueCoordinator = queueCoordinator,
       _getPersistedState = getPersistedState,
       _controlledRestartDraining = controlledRestartDraining,
       _sendNowInFlight = sendNowInFlight,
       _busySessions = busySessions,
       _isSessionBusy = isSessionBusy,
       _isSessionCompacting = isSessionCompacting,
       _getAgentRunner = getAgentRunner,
       _runTurn = runTurn;

  void drainNextQueuedEvent(String sessionId) {
    if (_controlledRestartDraining()) {
      return;
    }
    if (!_queueCoordinator.hasQueuedEvents(sessionId)) {
      return;
    }
    SessionFailurePersistenceRelease.releaseForDrain(
      persistedState: _getPersistedState(),
      sessionId: sessionId,
    );
    if (_sendNowInFlight.contains(sessionId) ||
        _isSessionBusy(sessionId) ||
        _isSessionCompacting(sessionId)) {
      return;
    }
    final nextRun = _queueCoordinator.claimNext(sessionId);
    if (nextRun == null) {
      return;
    }
    _logger.info('Processing next queued event for session: $sessionId');
    _busySessions.add(sessionId);
    Future.microtask(
      () => TurnStageTrace.runIn(
        nextRun.trace,
        () => _runTurn(
          event: nextRun.event,
          turnRequest: nextRun.request,
          agentRunner: _getAgentRunner(sessionId),
          isResume: nextRun.isResume,
          workItemId: nextRun.workItemId,
        ),
      ),
    );
  }
}
