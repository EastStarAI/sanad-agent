import 'dart:async';
import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_session_sync.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'conversation_hooks_gate.dart';
import 'interrupted_tool_resolver.dart';
import 'promoted_batch_continuation.dart';
import 'session_run_orchestrator.dart';
import 'session_queue_coordinator.dart';

class SessionRecoveryRestorer {
  static final Logger _logger = Logger('SessionRecoveryRestorer');

  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final SessionQueueCoordinator _queueCoordinator;
  final bool Function(String sessionId) _canDrainQueue;
  final Map<String, SuspendedRun> _suspendedEvents;
  final Set<String> _busySessions;
  final Future<List<SuspendedCheckpoint>> Function() _listAwaitingSuspensions;
  final Future<void> Function({
    required GatewayEvent event,
    required AgentTurnRequest turnRequest,
    required AgentRunner agentRunner,
    required bool isResume,
  })
  _runTurnCallback;
  final Future<void> Function(String sessionId) _resumeSuspendedCallback;

  SessionRecoveryRestorer({
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required SessionQueueCoordinator queueCoordinator,
    required bool Function(String sessionId) canDrainQueue,
    required Map<String, SuspendedRun> suspendedEvents,
    required Set<String> busySessions,
    required Future<List<SuspendedCheckpoint>> Function()
    listAwaitingSuspensions,
    required Future<void> Function({
      required GatewayEvent event,
      required AgentTurnRequest turnRequest,
      required AgentRunner agentRunner,
      required bool isResume,
    })
    runTurnCallback,
    required Future<void> Function(String sessionId) resumeSuspendedCallback,
  }) : _getPersistedState = getPersistedState,
       _queueCoordinator = queueCoordinator,
       _canDrainQueue = canDrainQueue,
       _suspendedEvents = suspendedEvents,
       _busySessions = busySessions,
       _listAwaitingSuspensions = listAwaitingSuspensions,
       _runTurnCallback = runTurnCallback,
       _resumeSuspendedCallback = resumeSuspendedCallback;

  Future<void> restorePersistedState() async {
    final store = _getPersistedState();
    if (store == null) return;
    _deleteOrphanedRuntimeNotices(store);

    if (getIt.isRegistered<CompactionBoundaryRepository>()) {
      final recovered = getIt<CompactionBoundaryRepository>()
          .reconcileOrphanedStartedOperations();
      if (recovered > 0) {
        _logger.info(
          'Reconciled $recovered orphaned compaction operation(s) from previous daemon run.',
        );
      }
    }
    _repairSnapshotOnlyCompactions(store);

    final awaitingSuspensions = await _listAwaitingSuspensions();
    final suspendedToolCallIdsBySession = <String, Set<String>>{};
    final decisionReadyToolCallIdsBySession = <String, Set<String>>{};
    for (final checkpoint in awaitingSuspensions) {
      if (checkpoint.status != 'executing_tool') {
        suspendedToolCallIdsBySession
            .putIfAbsent(checkpoint.sessionId, () => <String>{})
            .add(checkpoint.toolCallId);
      }
      if (checkpoint.status == 'decision_ready') {
        decisionReadyToolCallIdsBySession
            .putIfAbsent(checkpoint.sessionId, () => <String>{})
            .add(checkpoint.toolCallId);
      }
    }

    // Restore active notices in recovery service first (E.1)
    if (getIt.isRegistered<RuntimeRecoveryService>()) {
      getIt<RuntimeRecoveryService>().restoreActiveNotices();
    }

    final sessionIds = store.findSessionIdsWithRestorableWorkItems();
    int restoredSuspendedCount = 0;
    int restoredQueuedCount = 0;

    for (final sessionId in sessionIds) {
      if (getIt.isRegistered<ThinkingRouteSessionSync>()) {
        final session = getIt<SessionManager>().getSession(sessionId);
        final providerId = session?.providerId?.trim();
        final modelId = session?.model.trim();
        if (session != null &&
            providerId != null &&
            providerId.isNotEmpty &&
            modelId != null &&
            modelId.isNotEmpty) {
          getIt<ThinkingRouteSessionSync>().revalidateAndApplySession(
            sessionId: sessionId,
            providerInstanceId: providerId,
            modelId: modelId,
          );
        }
      }

      final allItems = store.findRestorableWorkItems(sessionId);
      if (allItems.isEmpty) continue;
      final resumableWorkItemIds = <String>{};
      final autoResumeWorkItemIds = <String>{};

      final hasActiveWaitingNotice =
          getIt.isRegistered<RuntimeRecoveryService>() &&
          getIt<RuntimeRecoveryService>().hasActiveNotice(sessionId);
      final hasActiveBlockedNotice = hasActiveWaitingNotice
          ? getIt<RuntimeRecoveryService>().activeNotice(sessionId)?.status ==
                RuntimeNoticeStatus.blocked
          : false;

      // 1. Check if there was a running (crashed) work item (E.2.3)
      final runningItems = allItems
          .where((item) => item.state == SessionWorkState.running)
          .toList();
      for (final running in runningItems) {
        final meta = running.continuationMetadata;
        final executingTools = List<String>.from(
          meta['currently_executing_tools'] as List? ?? const [],
        );
        final checkpointKind = meta['checkpoint_kind']?.toString();
        final hasRecognizedCheckpoint =
            checkpointKind == AgentRunner.checkpointKindInitialModelRequest ||
            checkpointKind == AgentRunner.checkpointKindAfterToolResult;
        final suspendedToolCallIds =
            suspendedToolCallIdsBySession[sessionId] ?? const <String>{};
        final isInteractiveWait = _isUnresolvedInteractiveWait(
          executingTools,
          suspendedToolCallIds,
        );

        if (await _terminalizeInterruptedShellTools(store, running)) {
          resumableWorkItemIds.add(running.workItemId);
          store.transitionWorkItemState(
            workItemId: running.workItemId,
            fromState: SessionWorkState.running,
            toState: SessionWorkState.queued,
          );
          continue;
        }

        if (isInteractiveWait) {
          _logger.info(
            'Restoring work item ${running.workItemId} as waiting because '
            'every executing tool is owned by an unresolved user-input '
            'checkpoint.',
          );
          store.transitionWorkItemState(
            workItemId: running.workItemId,
            fromState: SessionWorkState.running,
            toState: SessionWorkState.waiting,
          );
          continue;
        }

        if (checkpointKind ==
            ContinuationCheckpointCoordinator
                .checkpointKindModelRequestInFlight) {
          final recoveredMetadata =
              ContinuationCheckpointCoordinator.metadataForInterruptedProviderRetry(
                meta,
                requireExplicitRestartMarker: false,
              );
          if (recoveredMetadata != null) {
            _logger.info(
              'Restoring interrupted provider work item '
              '${running.workItemId} from its safe predecessor checkpoint.',
            );
            resumableWorkItemIds.add(running.workItemId);
            store.transitionWorkItemState(
              workItemId: running.workItemId,
              fromState: SessionWorkState.running,
              toState: SessionWorkState.queued,
              continuationMetadata: recoveredMetadata,
            );
            continue;
          }

          _logger.warning(
            'Provider request outcome is unknown and no safe predecessor is '
            'available for work item ${running.workItemId}; blocking recovery.',
          );
          store.transitionWorkItemState(
            workItemId: running.workItemId,
            fromState: SessionWorkState.running,
            toState: SessionWorkState.blocked,
          );
          if (getIt.isRegistered<RuntimeRecoveryService>()) {
            getIt<RuntimeRecoveryService>().reportFailure(
              sessionId: sessionId,
              reason: RuntimeFailureReason.unknown,
              requestId: running.requestId,
              providerInstanceId: running.providerInstanceId,
              title: 'Provider request was interrupted',
              message:
                  'The provider request outcome is unknown and no safe checkpoint is available. Stop the session or select another recovery action.',
              forceBlocked: true,
            );
          }
          continue;
        }

        if (hasActiveWaitingNotice && executingTools.isEmpty) {
          final waitingState = hasActiveBlockedNotice
              ? SessionWorkState.blocked
              : SessionWorkState.waiting;
          _logger.info(
            '🔁 [Orchestrator] Promoting running work item '
            '${running.workItemId} to $waitingState because a matching '
            'recovery notice was restored for session $sessionId',
          );
          try {
            store.transitionWorkItemState(
              workItemId: running.workItemId,
              fromState: SessionWorkState.running,
              toState: waitingState,
            );
          } catch (e) {
            _logger.warning(
              'Failed to promote running work item ${running.workItemId} '
              'to $waitingState: $e',
            );
          }
          continue;
        }

        final canResumeInterruptedTools =
            executingTools.isNotEmpty && hasRecognizedCheckpoint;
        final canRequeueWithoutToolRecovery = executingTools.isEmpty;
        if (canResumeInterruptedTools || canRequeueWithoutToolRecovery) {
          final recoveredMetadata = Map<String, dynamic>.from(meta);
          if (canResumeInterruptedTools) {
            recoveredMetadata[ContinuationCheckpointCoordinator
                    .automaticUnknownToolRecoveryKey] =
                true;
          }
          if (hasRecognizedCheckpoint) {
            resumableWorkItemIds.add(running.workItemId);
          }
          _logger.info(
            canResumeInterruptedTools
                ? 'Restoring interrupted tools for work item ${running.workItemId} as unknown outcomes.'
                : 'Queueing crashed work item ${running.workItemId} for recovery.',
          );
          store.transitionWorkItemState(
            workItemId: running.workItemId,
            fromState: SessionWorkState.running,
            toState: SessionWorkState.queued,
            continuationMetadata: recoveredMetadata,
          );
        } else {
          _logger.warning(
            'Crashed work item ${running.workItemId} has executing tools but no recognized checkpoint. Marking it blocked.',
          );
          store.transitionWorkItemState(
            workItemId: running.workItemId,
            fromState: SessionWorkState.running,
            toState: SessionWorkState.blocked,
          );

          if (getIt.isRegistered<RuntimeRecoveryService>()) {
            getIt<RuntimeRecoveryService>().reportFailure(
              sessionId: sessionId,
              reason: RuntimeFailureReason.unknown,
              requestId: running.requestId,
              providerInstanceId: running.providerInstanceId,
              title: 'Execution checkpoint is incomplete',
              message:
                  'The interrupted tool cannot be reconstructed because its checkpoint is incomplete. Stop the session or select another recovery action.',
              forceBlocked: true,
            );
          }
        }
      }

      // Re-fetch all items for the session after crash recovery.
      var updatedItems = store.findRestorableWorkItems(sessionId);

      // Repair state written by older startup logic that incorrectly blocked
      // an interactive wait as an interrupted non-idempotent tool. Both hops
      // stay inside the existing transition graph while returning the durable
      // owner to its truthful waiting state.
      for (final item in updatedItems.where(
        (candidate) => candidate.state == SessionWorkState.blocked,
      )) {
        final executingTools = List<String>.from(
          item.continuationMetadata['currently_executing_tools'] as List? ??
              const [],
        );
        final suspendedToolCallIds =
            suspendedToolCallIdsBySession[sessionId] ?? const <String>{};
        final isInteractiveWait = _isUnresolvedInteractiveWait(
          executingTools,
          suspendedToolCallIds,
        );
        if (!isInteractiveWait) continue;
        _logger.info(
          'Repairing falsely blocked interactive work item '
          '${item.workItemId} to waiting.',
        );
        store.transitionWorkItemState(
          workItemId: item.workItemId,
          fromState: SessionWorkState.blocked,
          toState: SessionWorkState.resuming,
        );
        store.transitionWorkItemState(
          workItemId: item.workItemId,
          fromState: SessionWorkState.resuming,
          toState: SessionWorkState.waiting,
        );
        store.deleteNotice(sessionId);
      }
      updatedItems = store.findRestorableWorkItems(sessionId);

      for (final item in updatedItems.where(
        (candidate) => candidate.state == SessionWorkState.resuming,
      )) {
        final executingTools = List<String>.from(
          item.continuationMetadata['currently_executing_tools'] as List? ??
              const [],
        );
        final decisionReadyToolCallIds =
            decisionReadyToolCallIdsBySession[sessionId] ?? const <String>{};
        final hasRecoverableDecision =
            executingTools.isNotEmpty &&
            executingTools.every(decisionReadyToolCallIds.contains);
        if (hasRecoverableDecision) {
          _logger.info(
            'Reclassifying interrupted resolved input for work item '
            '${item.workItemId} to waiting before reclaim.',
          );
          store.transitionWorkItemState(
            workItemId: item.workItemId,
            fromState: SessionWorkState.resuming,
            toState: SessionWorkState.waiting,
          );
          continue;
        }
        final suspendedToolCallIds =
            suspendedToolCallIdsBySession[sessionId] ?? const <String>{};
        // Checked after the decision-ready branch: the suspended set also
        // holds `decision_ready` ids. A pending user-input wait that was
        // claimed but never answered must return to `waiting` rather than
        // inherit unknown-outcome tool recovery, which would terminalize the
        // unresolved question.
        if (_isUnresolvedInteractiveWait(
          executingTools,
          suspendedToolCallIds,
        )) {
          _logger.info(
            'Reclassifying interrupted interactive wait for work item '
            '${item.workItemId} to waiting before reclaim.',
          );
          store.transitionWorkItemState(
            workItemId: item.workItemId,
            fromState: SessionWorkState.resuming,
            toState: SessionWorkState.waiting,
          );
          continue;
        }
        final recoveredMetadata = _metadataForAutomaticInterruptedResume(item);
        if (recoveredMetadata != null) {
          _logger.info(
            'Reclassifying owned interrupted resuming work item '
            '${item.workItemId} to waiting for an automatic resume claim.',
          );
          store.transitionWorkItemState(
            workItemId: item.workItemId,
            fromState: SessionWorkState.resuming,
            toState: SessionWorkState.waiting,
            continuationMetadata: recoveredMetadata,
          );
          autoResumeWorkItemIds.add(item.workItemId);
          if (getIt.isRegistered<RuntimeRecoveryService>()) {
            final recovery = getIt<RuntimeRecoveryService>();
            final staleNotice = recovery.activeNotice(sessionId);
            if (staleNotice?.status == RuntimeNoticeStatus.resuming) {
              recovery.clear(
                sessionId,
                runId: staleNotice?.runId,
                reasonOverride: 'daemon_restart_reclaim',
              );
            }
          }
        } else {
          _logger.warning(
            '⚠️ [Orchestrator] Interrupted resuming work item '
            '${item.workItemId} has no safe replay checkpoint. Marking it '
            'blocked to prevent duplicate side effects.',
          );
          store.transitionWorkItemState(
            workItemId: item.workItemId,
            fromState: SessionWorkState.resuming,
            toState: SessionWorkState.blocked,
          );
          _persistBlockedNoticeIfMissing(
            store,
            sessionId: sessionId,
            requestId: item.requestId,
            providerInstanceId: item.providerInstanceId,
          );
        }
      }

      final normalizedItems = store.findRestorableWorkItems(sessionId);
      store.executionState.normalizeAfterRestart(sessionId);

      // 2. Restore active/blocked run into _suspendedEvents (E.2.2)
      SessionWorkItem? activeWorkItem;
      for (final item in normalizedItems) {
        if (item.state == SessionWorkState.waiting ||
            item.state == SessionWorkState.blocked ||
            item.state == SessionWorkState.resuming) {
          activeWorkItem = item;
          break;
        }
      }

      var persistedNotice = store.findNotice(sessionId);
      if (activeWorkItem != null &&
          activeWorkItem.state == SessionWorkState.waiting &&
          !autoResumeWorkItemIds.contains(activeWorkItem.workItemId) &&
          !_hasProvableWaitingOwner(
            activeWorkItem,
            persistedNotice,
            suspendedToolCallIdsBySession[sessionId] ?? const <String>{},
          )) {
        _logger.warning(
          'Legacy waiting work ${activeWorkItem.workItemId} has no provable '
          'resume owner; converting it to blocked recovery.',
        );
        store.transitionWorkItemState(
          workItemId: activeWorkItem.workItemId,
          fromState: SessionWorkState.waiting,
          toState: SessionWorkState.blocked,
        );
        if (getIt.isRegistered<RuntimeRecoveryService>()) {
          getIt<RuntimeRecoveryService>().clear(
            sessionId,
            runId: persistedNotice?.runId,
          );
        } else {
          store.deleteNotice(sessionId);
        }
        _persistBlockedNoticeIfMissing(
          store,
          sessionId: sessionId,
          requestId: activeWorkItem.requestId,
          providerInstanceId: activeWorkItem.providerInstanceId,
        );
        persistedNotice = store.findNotice(sessionId);
        activeWorkItem = store.findActiveWorkItem(sessionId);
      }
      if (activeWorkItem != null &&
          activeWorkItem.state == SessionWorkState.blocked &&
          persistedNotice == null) {
        _persistBlockedNoticeIfMissing(
          store,
          sessionId: sessionId,
          requestId: activeWorkItem.requestId,
          providerInstanceId: activeWorkItem.providerInstanceId,
        );
      }

      if (activeWorkItem != null) {
        final payload = activeWorkItem.payload;
        final reconstructed = _reconstructGatewayEvent(
          sessionId: sessionId,
          message: payload['message'] as String? ?? '',
          metadata: Map<String, dynamic>.from(
            payload['eventMetadata'] as Map? ?? const {},
          ),
          requestId: activeWorkItem.requestId,
          runId: payload['runId'] as String?,
          workspaceId: activeWorkItem.workspaceId,
          providerInstanceId: activeWorkItem.providerInstanceId,
          model: activeWorkItem.modelId,
          thinkingMode: payload['thinkingMode'] as String?,
        );
        final request = _reconstructTurnRequest(
          sessionId: sessionId,
          message: payload['message'] as String? ?? '',
          workspaceId: activeWorkItem.workspaceId,
          providerInstanceId: activeWorkItem.providerInstanceId,
          model: activeWorkItem.modelId,
          thinkingMode: payload['thinkingMode'] as String?,
          requestId: activeWorkItem.requestId,
          metadata: Map<String, dynamic>.from(
            payload['eventMetadata'] as Map? ?? const {},
          ),
          workPayload: payload,
          // A promoted batch interrupted mid-step resumes from its claimed
          // durable row with the same single compaction bypass.
          promotedContinuation: isPromotedBatchContinuation(
            activeWorkItem,
            store,
          ),
        );
        _suspendedEvents[sessionId] = SuspendedRun(
          event: reconstructed,
          request: request,
          agentRunner: getIt<AgentRunner>(param1: sessionId),
          workItemId: activeWorkItem.workItemId,
        );
        restoredSuspendedCount++;
      }

      // 3. Restore queued items into _pendingEvents in FIFO order (E.2.1)
      final queuedItems = normalizedItems
          .where((item) => item.state == SessionWorkState.queued)
          .toList();
      queuedItems.sort((a, b) => a.sequence.compareTo(b.sequence));

      final queue = <QueuedRun>[];
      for (final item in queuedItems) {
        final payload = item.payload;
        final reconstructed = _reconstructGatewayEvent(
          sessionId: sessionId,
          message: payload['message'] as String? ?? '',
          metadata: Map<String, dynamic>.from(
            payload['eventMetadata'] as Map? ?? const {},
          ),
          requestId: item.requestId,
          runId: payload['runId'] as String?,
          workspaceId: item.workspaceId,
          providerInstanceId: item.providerInstanceId,
          model: item.modelId,
          thinkingMode: payload['thinkingMode'] as String?,
        );
        final request = _reconstructTurnRequest(
          sessionId: sessionId,
          message: payload['message'] as String? ?? '',
          workspaceId: item.workspaceId,
          providerInstanceId: item.providerInstanceId,
          model: item.modelId,
          thinkingMode: payload['thinkingMode'] as String?,
          requestId: item.requestId,
          metadata: Map<String, dynamic>.from(
            payload['eventMetadata'] as Map? ?? const {},
          ),
          workPayload: payload,
        );
        queue.add(
          QueuedRun(
            event: reconstructed,
            request: request,
            isResume: resumableWorkItemIds.contains(item.workItemId),
            workItemId: item.workItemId,
            restored: true,
          ),
        );
        restoredQueuedCount++;
      }
      _queueCoordinator.restoreQueue(sessionId, queue);

      // 4. Queue-only bootstrap: restart must not leave the oldest queued item
      // stranded until a newer user message arrives.
      final hasActiveRecoveryNotice =
          getIt.isRegistered<RuntimeRecoveryService>() &&
          getIt<RuntimeRecoveryService>().hasActiveNotice(sessionId);
      if (activeWorkItem == null &&
          !hasActiveRecoveryNotice &&
          queue.isNotEmpty) {
        _bootstrapQueueHead(sessionId);
      }

      if (activeWorkItem != null &&
          activeWorkItem.state == SessionWorkState.waiting &&
          autoResumeWorkItemIds.contains(activeWorkItem.workItemId) &&
          !hasActiveRecoveryNotice &&
          getIt.isRegistered<RuntimeRecoveryService>()) {
        _scheduleAtomicResume(sessionId);
      }
    }

    if (restoredSuspendedCount > 0 || restoredQueuedCount > 0) {
      _logger.info(
        'Restored $restoredSuspendedCount suspended run(s) and '
        '$restoredQueuedCount queued message(s) from session_work_items table',
      );
    }
  }

  /// Repairs a persisted `running`/`stopping` snapshot that outlived its
  /// durable owner: a crash before a claim, after one, or after the terminal
  /// commit but before publication. A snapshot with a durable active owner is
  /// left to normal turn restoration, and queued rows are retained because the
  /// recompute projects them as `queued`.
  void _repairSnapshotOnlyCompactions(PersistedRuntimeStateRepository store) {
    for (final snapshot in store.executionSnapshots.findNonIdleSnapshots()) {
      if (snapshot.state != SessionExecutionState.running &&
          snapshot.state != SessionExecutionState.stopping) {
        continue;
      }
      if (store.findActiveWorkItem(snapshot.sessionId) != null) continue;
      store.executionState.normalizeAfterRestart(snapshot.sessionId);
    }
  }

  /// Claims and starts the restored FIFO head.
  ///
  /// A failed claim never dequeues, so the head stays in place and is
  /// re-driven with the same bounded policy the running queue uses; an
  /// exhausted failure leaves it for recovery.
  void _bootstrapQueueHead(String sessionId, {int attempt = 0}) {
    if (!_canDrainQueue(sessionId)) return;
    final nextRun = _queueCoordinator.claimNext(sessionId);
    if (nextRun != null) {
      _busySessions.add(sessionId);
      Future.microtask(
        () => TurnStageTrace.runIn(
          nextRun.trace,
          () => _runTurnCallback(
            event: nextRun.event,
            turnRequest: nextRun.request,
            agentRunner: getIt<AgentRunner>(param1: sessionId),
            isResume: nextRun.isResume,
          ),
        ),
      );
      return;
    }
    final retained = _queueCoordinator.hasQueuedEvents(sessionId);
    if (retained &&
        !_queueCoordinator.scheduleClaimRetry(
          attempt,
          (nextAttempt) =>
              _bootstrapQueueHead(sessionId, attempt: nextAttempt),
        )) {
      _logger.warning(
        'Queue bootstrap could not claim the oldest queued work item for '
        'session $sessionId; the queue is retained for recovery.',
      );
    }
  }

  /// True when every interrupted tool call of a work item is still owned by an
  /// unresolved user-input checkpoint (`system_ask_user` question or a pending
  /// tool-permission prompt). Such a tool never ran far enough to produce side
  /// effects, so it must be restored as a durable wait instead of being
  /// terminalized as an unknown-outcome interruption.
  static bool _isUnresolvedInteractiveWait(
    List<String> executingToolCallIds,
    Set<String> suspendedToolCallIds,
  ) {
    return executingToolCallIds.isNotEmpty &&
        executingToolCallIds.every(suspendedToolCallIds.contains);
  }

  bool _hasProvableWaitingOwner(
    SessionWorkItem workItem,
    PersistedRuntimeNotice? notice,
    Set<String> suspendedToolCallIds,
  ) {
    final executingTools = List<String>.from(
      workItem.continuationMetadata['currently_executing_tools'] as List? ??
          const [],
    );
    if (_isUnresolvedInteractiveWait(executingTools, suspendedToolCallIds)) {
      return true;
    }
    if (notice == null || notice.status != 'waiting') return false;
    final resumeAt = notice.resumeAt == null
        ? null
        : DateTime.tryParse(notice.resumeAt!);
    if (resumeAt == null) return false;
    final ownerRunId = workItem.continuationMetadata['owner_run_id']
        ?.toString();
    if (ownerRunId == null ||
        ownerRunId.isEmpty ||
        notice.runId != ownerRunId) {
      return false;
    }
    if (workItem.requestId != null && notice.requestId != workItem.requestId) {
      return false;
    }
    return true;
  }

  void _deleteOrphanedRuntimeNotices(PersistedRuntimeStateRepository store) {
    var removed = 0;
    for (final sessionId in store.findAllNotices().keys) {
      if (store.findActiveWorkItem(sessionId) != null) continue;
      store.deleteNotice(sessionId);
      removed++;
    }
    if (removed > 0) {
      _logger.info(
        'Removed $removed orphaned runtime notice(s) without active work.',
      );
    }
  }

  void markRestoreFailureAsBlocked({Object? error}) {
    final store = _getPersistedState();
    if (store == null || !getIt.isRegistered<RuntimeRecoveryService>()) {
      return;
    }
    final recovery = getIt<RuntimeRecoveryService>();
    final sessionIds = store.findSessionIdsWithRestorableWorkItems();
    for (final sessionId in sessionIds) {
      final items = store.findRestorableWorkItems(sessionId);
      if (items.isEmpty) continue;
      SessionWorkItem? activeItem;
      for (final item in items) {
        if (item.state == SessionWorkState.running ||
            item.state == SessionWorkState.resuming ||
            item.state == SessionWorkState.waiting ||
            item.state == SessionWorkState.blocked) {
          activeItem = item;
          break;
        }
      }
      if (activeItem == null) {
        continue;
      }
      if (activeItem.state != SessionWorkState.blocked) {
        store.transitionWorkItemState(
          workItemId: activeItem.workItemId,
          fromState: activeItem.state,
          toState: SessionWorkState.blocked,
        );
      }
      recovery.reportFailure(
        sessionId: sessionId,
        reason: RuntimeFailureReason.unknown,
        requestId: activeItem.requestId,
        providerInstanceId: activeItem.providerInstanceId,
        title: 'Runtime recovery failed on startup',
        message:
            'The daemon could not safely restore persisted work during startup. '
            'The session was blocked so you can retry, change provider, or stop.',
        forceBlocked: true,
      );
      _logger.warning(
        'Marked session $sessionId as blocked after startup restore failure: $error',
      );
    }
  }

  GatewayEvent _reconstructGatewayEvent({
    required String sessionId,
    required String message,
    required Map<String, dynamic> metadata,
    String? requestId,
    String? runId,
    String? workspaceId,
    String? providerInstanceId,
    String? model,
    String? thinkingMode,
    String eventType = 'message',
  }) {
    final existingPayload = metadata['payload'];
    return GatewayEvent(
      sessionId: sessionId,
      platformId: '',
      type: eventType,
      message: Message(role: MessageRole.user, content: message),
      runId: runId,
      metadata: {
        ...metadata,
        // Keep the stored payload's own keys (attribution, authority, …):
        // only the routing fields below are reconstructed here.
        'payload': {
          if (existingPayload is Map)
            ...Map<String, dynamic>.from(existingPayload),
          'provider_instance_id': providerInstanceId,
          'model': model,
          'thinking_mode': thinkingMode,
          'request_id': requestId,
          'workspace_id': workspaceId,
        },
      },
    );
  }

  AgentTurnRequest _reconstructTurnRequest({
    required String sessionId,
    required String message,
    String? workspaceId,
    String? providerInstanceId,
    String? model,
    String? thinkingMode,
    String? requestId,
    Map<String, dynamic>? metadata,
    bool promotedContinuation = false,
    Map<String, dynamic>? workPayload,
  }) {
    // The durable event metadata keeps the ingress-stamped authority inside
    // its command payload; restore it so a recovered turn keeps its owner
    // authority (and its owner-only tool set) instead of reading unverified.
    // A pre-fix stored row may still carry a hooks document inside its
    // event payload; the restored turn never re-derives it (Task 720).
    final eventMetadata = scrubConversationHooksFromEventMetadata(
      metadata ?? const <String, dynamic>{},
    );
    final commandPayload = eventMetadata['payload'];
    final stamped =
        eventMetadata[CommandAuthority.payloadKey] ??
        (commandPayload is Map
            ? commandPayload[CommandAuthority.payloadKey]
            : null);
    final restoredMetadata = Map<String, dynamic>.from(eventMetadata)
      // The promoted-batch marker is daemon-owned: stored metadata alone
      // never arms a runner.
      ..remove(compactionCancelPromotedKey);
    if (promotedContinuation) {
      restoredMetadata[compactionCancelPromotedKey] = true;
    }
    if (runCommandMarkerInEventMetadata(eventMetadata)) {
      restoredMetadata[runCommandTurnMetadataKey] = true;
    }
    // Attachment ids ride inside the stored command payload, not the outer
    // event metadata copied above; restore them through the one shared
    // queued-payload reader so an image-only root survives the restart.
    final storedPayload = workPayload ?? const <String, dynamic>{};
    final attachmentIds = queuedSteerAttachmentIds(storedPayload);
    if (attachmentIds.isNotEmpty) {
      restoredMetadata['attachment_ids'] = attachmentIds;
    }
    final storedAttribution =
        storedPayload[workNotificationAttributionMetadataKey];
    if (storedAttribution != null) {
      restoredMetadata[workNotificationAttributionMetadataKey] =
          storedAttribution;
    }
    // A legacy wake row stored neither marker; its wake request id on an
    // otherwise empty request is the wake itself.
    final legacyWake =
        message.isEmpty &&
        attachmentIds.isEmpty &&
        isBackgroundWakeRequestId(requestId);
    if (storedPayload['machine_continuation'] == true || legacyWake) {
      restoredMetadata['machine_continuation'] = true;
    }
    return AgentTurnRequest(
      sessionId: sessionId,
      message: message,
      workspaceId: workspaceId,
      providerInstanceId: providerInstanceId,
      model: model,
      thinkingMode: thinkingMode,
      requestId: requestId,
      metadata: CommandAuthority.stampTurnMetadata(
        restoredMetadata,
        CommandAuthority.fromStamped(stamped),
      ),
    );
  }

  Map<String, dynamic>? _metadataForAutomaticInterruptedResume(
    SessionWorkItem item,
  ) {
    final metadata = item.continuationMetadata;
    final ownerRunId = metadata['owner_run_id']?.toString();
    final ownerGeneration = metadata['owner_generation'];
    if (ownerRunId == null ||
        ownerRunId.isEmpty ||
        (ownerGeneration is! int && int.tryParse('$ownerGeneration') == null)) {
      return null;
    }

    final checkpointKind = metadata['checkpoint_kind']?.toString();
    if (checkpointKind ==
        ContinuationCheckpointCoordinator.checkpointKindModelRequestInFlight) {
      return ContinuationCheckpointCoordinator.metadataForInterruptedProviderRetry(
        metadata,
        requireExplicitRestartMarker: false,
      );
    }
    final hasRecognizedCheckpoint =
        checkpointKind == AgentRunner.checkpointKindInitialModelRequest ||
        checkpointKind == AgentRunner.checkpointKindAfterToolResult;
    if (!hasRecognizedCheckpoint) return null;

    final recovered = Map<String, dynamic>.from(metadata);
    final executingTools = List<String>.from(
      metadata['currently_executing_tools'] as List? ?? const [],
    );
    if (executingTools.isNotEmpty) {
      recovered[ContinuationCheckpointCoordinator
              .automaticUnknownToolRecoveryKey] =
          true;
    }
    return recovered;
  }

  Future<bool> _terminalizeInterruptedShellTools(
    PersistedRuntimeStateRepository store,
    SessionWorkItem item,
  ) async {
    final metadata = item.continuationMetadata;
    final executing = List<String>.from(
      metadata['currently_executing_tools'] as List? ?? const [],
    );
    if (executing.isEmpty) return false;
    final runId = metadata['owner_run_id']?.toString();
    final generationRaw = metadata['owner_generation'];
    final generation = generationRaw is int
        ? generationRaw
        : int.tryParse('$generationRaw');
    if (runId == null || runId.isEmpty || generation == null) return false;

    final prepared = await const InterruptedToolResolver().prepare(
      sessionId: item.sessionId,
      continuationMetadata: metadata,
      history: const [],
      runId: runId,
      generation: generation,
      shellOnly: true,
    );
    if (prepared.isEmpty) return false;
    final commit = store.executionState.commitToolTerminals(
      sessionId: item.sessionId,
      workItemId: item.workItemId,
      runId: runId,
      generation: generation,
      checkpointOutputs: prepared.checkpointOutputs,
      historyMessages: prepared.historyMessages,
    );
    return commit.outcome == ToolTerminalCommitOutcome.committed;
  }

  void _scheduleAtomicResume(String sessionId) {
    Future.microtask(() async {
      try {
        await _resumeSuspendedCallback(sessionId);
      } catch (error, stackTrace) {
        _logger.severe(
          'Failed to auto-resume restored session $sessionId',
          error,
          stackTrace,
        );
      }
    });
  }

  void _persistBlockedNoticeIfMissing(
    PersistedRuntimeStateRepository store, {
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
  }) {
    if (store.findNotice(sessionId)?.status ==
        RuntimeNoticeStatus.blocked.name) {
      return;
    }
    store.upsertNotice(
      sessionId: sessionId,
      requestId: requestId,
      status: RuntimeNoticeStatus.blocked.name,
      reason: RuntimeFailureReason.unknown.name,
      title: 'Session recovery needs your input',
      message:
          'The daemon restored blocked work for this session. Review it and choose retry, change provider, or stop.',
      providerInstanceId: providerInstanceId,
      actions: const ['stop', 'retry', 'change_provider'],
    );
  }
}
