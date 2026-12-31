import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/deferred_tool_result.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/engine/runtime/tool_start_freeze.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';

import 'session_queue_coordinator.dart';
import 'session_turn_executor.dart';

class ControlledRestartBlocker {
  const ControlledRestartBlocker({
    required this.sessionId,
    required this.toolCallIds,
    required this.checkpointRecognized,
    this.providerRequestInFlight = false,
    this.workItemId,
    this.runId,
    this.generation,
  });

  final String sessionId;
  final List<String> toolCallIds;
  final bool checkpointRecognized;
  final bool providerRequestInFlight;
  final String? workItemId;
  final String? runId;
  final int? generation;

  Map<String, dynamic> toJson() => {
    'session_id': sessionId,
    'tool_call_ids': toolCallIds,
    'reason': providerRequestInFlight
        ? 'active_provider_request'
        : checkpointRecognized
        ? 'active_tool_execution'
        : 'unrecognized_checkpoint',
  };
}

class ControlledRestartCheckpointResult {
  const ControlledRestartCheckpointResult({
    required this.isSafe,
    this.blockers = const [],
  });

  final bool isSafe;
  final List<ControlledRestartBlocker> blockers;

  static const safe = ControlledRestartCheckpointResult(isSafe: true);
}

/// Manages controlled daemon restart draining, safe checkpoint polling,
/// and interrupted provider request cancellation across sessions.
class SessionRestartCheckpointManager {
  static const controlledRestartCheckpointTimeout = Duration(minutes: 2);
  static const restartToolSettlementTimeout = Duration(seconds: 10);
  static const providerRestartCancellationTimeout = Duration(seconds: 5);
  static const controlledRestartCheckpointPollInterval = Duration(
    milliseconds: 25,
  );

  final Logger _logger;

  final PersistedRuntimeStateRepository? Function() getPersistedState;
  final SessionTurnExecutor turnExecutor;
  final SessionQueueCoordinator queueCoordinator;
  final Future<List<SuspendedCheckpoint>> Function() listAwaitingSuspensions;
  final bool Function(String sessionId) isSessionBusy;
  final void Function(String sessionId) drainNextQueuedEvent;

  bool _controlledRestartDraining = false;
  bool get controlledRestartDraining => _controlledRestartDraining;

  SessionRestartCheckpointManager({
    Logger? logger,
    required this.getPersistedState,
    required this.turnExecutor,
    required this.queueCoordinator,
    required this.listAwaitingSuspensions,
    required this.isSessionBusy,
    required this.drainNextQueuedEvent,
  }) : _logger = logger ?? Logger('SessionRestartCheckpointManager');

  void beginControlledRestartDrain() {
    _controlledRestartDraining = true;
    for (final activeRun in turnExecutor.activeRuns.values) {
      activeRun.agentRunner.beginControlledRestartDrain();
    }
  }

  void cancelControlledRestartDrain() {
    if (!_controlledRestartDraining) return;
    _controlledRestartDraining = false;
    for (final activeRun in turnExecutor.activeRuns.values) {
      activeRun.agentRunner.cancelControlledRestartDrain();
    }
    for (final sessionId in queueCoordinator.sessionIds.toList()) {
      if (!isSessionBusy(sessionId)) {
        drainNextQueuedEvent(sessionId);
      }
    }
  }

  Future<ControlledRestartCheckpointResult> waitForControlledRestartCheckpoint({
    Duration timeout = controlledRestartCheckpointTimeout,
    Duration pollInterval = controlledRestartCheckpointPollInterval,
    String? requesterSessionId,
    String? requesterToolCallId,
    bool requireRequesterCompletion = false,
  }) async {
    final store = getPersistedState();
    if (store == null) return ControlledRestartCheckpointResult.safe;
    final elapsed = Stopwatch()..start();
    while (true) {
      final awaitingInteractiveTools = <String, Set<String>>{};
      for (final checkpoint in await listAwaitingSuspensions()) {
        awaitingInteractiveTools
            .putIfAbsent(checkpoint.sessionId, () => <String>{})
            .add(checkpoint.toolCallId);
      }
      final blockers = <ControlledRestartBlocker>[];
      for (final sessionId in store.findAllSessionIdsWithWorkItems()) {
        final item = store.findActiveWorkItem(sessionId);
        if (item == null ||
            (item.state != SessionWorkState.running &&
                item.state != SessionWorkState.resuming)) {
          continue;
        }
        final metadata = item.continuationMetadata;
        final activeRun = turnExecutor.getActiveRun(sessionId);
        final providerRequestInFlight =
            activeRun != null &&
            turnExecutor.ownsRun(activeRun) &&
            activeRun.agentRunner.providerRequestInFlight;
        final checkpointKind = metadata['checkpoint_kind']?.toString();
        final recognizedCheckpoint =
            checkpointKind == AgentRunner.checkpointKindInitialModelRequest ||
            checkpointKind ==
                ContinuationCheckpointCoordinator
                    .checkpointKindModelRequestInFlight ||
            checkpointKind == AgentRunner.checkpointKindAfterToolResult;
        final completedResults = Map<String, dynamic>.from(
          metadata['completed_tool_results'] as Map? ?? const {},
        );
        final deferredResults = Map<String, dynamic>.from(
          metadata['deferred_tool_results'] as Map? ?? const {},
        );
        bool hasValidDeferredResult(String toolCallId) {
          final descriptor = DeferredToolResultDescriptor.tryParseMetadata(
            deferredResults[toolCallId],
          );
          return descriptor != null &&
              descriptor.requesterSessionId == sessionId &&
              descriptor.requesterToolCallId == toolCallId;
        }

        final executingTools =
            List<String>.from(
                  metadata['currently_executing_tools'] as List? ?? const [],
                )
                .where((toolCallId) {
                  if (completedResults.containsKey(toolCallId)) return false;
                  if (hasValidDeferredResult(toolCallId)) return false;
                  return !(!requireRequesterCompletion &&
                      sessionId == requesterSessionId &&
                      toolCallId == requesterToolCallId);
                })
                .toList(growable: false);
        final awaitingForSession =
            awaitingInteractiveTools[sessionId] ?? const <String>{};
        // A durable answer or approval wait is left out per call: it neither
        // blocks the restart nor joins a running sibling's cancellation.
        final awaitingCalls = executingTools
            .where(awaitingForSession.contains)
            .toList(growable: false);
        final runningTools = executingTools
            .where((toolCallId) => !awaitingForSession.contains(toolCallId))
            .toList(growable: false);
        final isDurableInteractiveWait =
            (item.state == SessionWorkState.running ||
                item.state == SessionWorkState.waiting) &&
            !providerRequestInFlight &&
            awaitingCalls.isNotEmpty &&
            runningTools.isEmpty;
        if (isDurableInteractiveWait) {
          continue;
        }
        final requesterCompletionSafe =
            !requireRequesterCompletion ||
            sessionId != requesterSessionId ||
            (checkpointKind == AgentRunner.checkpointKindAfterToolResult &&
                requesterToolCallId != null &&
                completedResults.containsKey(requesterToolCallId)) ||
            (requesterToolCallId != null &&
                hasValidDeferredResult(requesterToolCallId));
        if (!recognizedCheckpoint ||
            providerRequestInFlight ||
            runningTools.isNotEmpty ||
            !requesterCompletionSafe) {
          blockers.add(
            ControlledRestartBlocker(
              sessionId: sessionId,
              toolCallIds: runningTools,
              checkpointRecognized: recognizedCheckpoint,
              providerRequestInFlight: providerRequestInFlight,
              workItemId: item.workItemId,
              runId: activeRun?.runId,
              generation: activeRun?.generation,
            ),
          );
        }
      }
      if (blockers.isEmpty) return ControlledRestartCheckpointResult.safe;
      if (elapsed.elapsed >= timeout) {
        return ControlledRestartCheckpointResult(
          isSafe: false,
          blockers: blockers,
        );
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  /// Stops the tools a restart freeze deadline found running and releases every
  /// held tool start as a durable "did not run" result.
  ///
  /// A stopped command reports an interrupted unknown outcome, so the model
  /// checks whether it took effect before running it again; it is never re-run.
  /// Completes once the affected tool batches committed their results and
  /// checkpoint, bounded by [timeout]. The requester's own session is skipped:
  /// its batch settles only after its restart tool result returns.
  Future<void> quiesceToolsForRestart({
    Iterable<ControlledRestartBlocker> stopBlockers = const [],
    String? requesterSessionId,
    Duration timeout = restartToolSettlementTimeout,
  }) async {
    final stoppedBySession = <String, Set<String>>{};
    for (final blocker in stopBlockers) {
      for (final toolCallId in blocker.toolCallIds) {
        await _interruptRunningToolForRestart(blocker.sessionId, toolCallId);
        (stoppedBySession[blocker.sessionId] ??= <String>{}).add(toolCallId);
      }
    }
    final durableWaitSessions = await _sessionsWithDurableWait();
    final waits = <Future<void>>[];
    for (final activeRun in turnExecutor.activeRuns.values.toList()) {
      if (!turnExecutor.ownsRun(activeRun)) continue;
      final freeze = activeRun.agentRunner.admissionGate.toolStartFreeze;
      freeze.release(ToolStartAdmission.notRun);
      if (activeRun.sessionId == requesterSessionId) continue;
      if (durableWaitSessions.contains(activeRun.sessionId)) {
        // Never wait for the parked wait itself: only the commands this
        // restart stopped must reach their durable result before it exits.
        final stopped = stoppedBySession[activeRun.sessionId];
        if (stopped != null && stopped.isNotEmpty) {
          waits.add(_waitForToolResults(activeRun.sessionId, stopped, timeout));
        }
        continue;
      }
      waits.add(freeze.waitForBatchesSettled());
    }
    if (waits.isEmpty || timeout <= Duration.zero) return;
    try {
      await Future.wait(waits).timeout(timeout);
    } on TimeoutException {
      _logger.warning(
        'Restart tool settlement exceeded the deadline for ${waits.length} '
        'session(s); continuing with the restart.',
      );
    }
  }

  /// Sessions whose in-flight tool batch holds a call waiting durably for an
  /// answer or approval, so a restart leaves that wait out per call.
  Future<Set<String>> _sessionsWithDurableWait() async {
    final awaiting = <String, Set<String>>{};
    for (final checkpoint in await listAwaitingSuspensions()) {
      awaiting
          .putIfAbsent(checkpoint.sessionId, () => <String>{})
          .add(checkpoint.toolCallId);
    }
    final parked = <String>{};
    final store = getPersistedState();
    if (awaiting.isEmpty || store == null) return parked;
    for (final entry in awaiting.entries) {
      final item = store.findActiveWorkItem(entry.key);
      if (item == null) continue;
      final metadata = item.continuationMetadata;
      final completed = metadata['completed_tool_results'] as Map? ?? const {};
      final deferred = metadata['deferred_tool_results'] as Map? ?? const {};
      final executing = List<String>.from(
        metadata['currently_executing_tools'] as List? ?? const [],
      );
      if (executing.any(
        (toolCallId) =>
            !completed.containsKey(toolCallId) &&
            !deferred.containsKey(toolCallId) &&
            entry.value.contains(toolCallId),
      )) {
        parked.add(entry.key);
      }
    }
    return parked;
  }

  /// Waits, bounded by [timeout], for [toolCallIds] to reach the durable
  /// tool-result checkpoint of the session's active work item.
  Future<void> _waitForToolResults(
    String sessionId,
    Set<String> toolCallIds,
    Duration timeout,
  ) async {
    final elapsed = Stopwatch()..start();
    while (elapsed.elapsed < timeout) {
      final metadata =
          getPersistedState()?.findActiveWorkItem(sessionId)
              ?.continuationMetadata ??
          const <String, dynamic>{};
      final completed = metadata['completed_tool_results'] as Map? ?? const {};
      final deferred = metadata['deferred_tool_results'] as Map? ?? const {};
      if (toolCallIds.every(
        (toolCallId) =>
            completed.containsKey(toolCallId) ||
            deferred.containsKey(toolCallId),
      )) {
        return;
      }
      await Future<void>.delayed(controlledRestartCheckpointPollInterval);
    }
  }

  /// Cancels one running tool through the background registry, so its result
  /// states that the command was interrupted with an unknown outcome.
  Future<void> _interruptRunningToolForRestart(
    String sessionId,
    String toolCallId,
  ) async {
    final registry = getIt.isRegistered<ToolBackgroundRegistry>()
        ? getIt<ToolBackgroundRegistry>()
        : null;
    final task = registry?.taskForToolCall(sessionId, toolCallId);
    if (registry == null || task == null) return;
    await registry.cancel(task.taskId, reason: RunCancellationReason.restart);
  }

  Future<void> interruptProviderRequestsForRestart(
    Iterable<ControlledRestartBlocker> blockers,
  ) async {
    final providerBlockers = blockers.where(
      (blocker) => blocker.providerRequestInFlight,
    );
    await Future.wait(
      providerBlockers.map((blocker) async {
        final activeRun = turnExecutor.getActiveRun(blocker.sessionId);
        if (activeRun == null ||
            !turnExecutor.ownsRun(activeRun) ||
            activeRun.workItemId != blocker.workItemId ||
            activeRun.runId != blocker.runId ||
            activeRun.generation != blocker.generation ||
            !activeRun.agentRunner.providerRequestInFlight) {
          return;
        }

        final store = getPersistedState();
        final item = blocker.workItemId == null
            ? null
            : store?.findWorkItem(blocker.workItemId!);
        if (item == null ||
            (item.state != SessionWorkState.running &&
                item.state != SessionWorkState.resuming) ||
            item.continuationMetadata['owner_run_id'] != blocker.runId ||
            item.continuationMetadata['owner_generation'] !=
                blocker.generation ||
            item.continuationMetadata['checkpoint_kind'] !=
                ContinuationCheckpointCoordinator
                    .checkpointKindModelRequestInFlight) {
          return;
        }

        final metadata = Map<String, dynamic>.from(item.continuationMetadata)
          ..['restart_interrupted_provider_request'] = true;
        store?.transitionWorkItemState(
          workItemId: item.workItemId,
          fromState: item.state,
          toState: SessionWorkState.blocked,
          continuationMetadata: metadata,
        );

        if (getIt.isRegistered<RuntimeRecoveryService>()) {
          getIt<RuntimeRecoveryService>().reportFailure(
            sessionId: blocker.sessionId,
            reason: RuntimeFailureReason.unknown,
            requestId: item.requestId,
            providerInstanceId: item.providerInstanceId,
            title: 'Provider request interrupted for restart',
            message:
                'The provider did not finish before the restart timeout. The request was cancelled and will not be sent again automatically. Retry, change provider, or stop the session.',
            forceBlocked: true,
            runId: activeRun.runId,
          );
        }

        try {
          await activeRun.requestStop().timeout(
            providerRestartCancellationTimeout,
          );
        } on TimeoutException {
          _logger.warning(
            'Provider stream cancellation exceeded the restart cleanup timeout '
            'for session ${blocker.sessionId}; publication remains invalidated.',
          );
        }
      }),
    );
  }
}
