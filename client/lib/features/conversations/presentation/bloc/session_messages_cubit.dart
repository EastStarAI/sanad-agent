import 'dart:async';
import 'package:sanad_client/features/settings/data/workspace_security_client.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_cache_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachments.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/infrastructure/local_tools/local_tool_runtime_service.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_tool_runtime_context.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/devices/domain/device_preferences_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:logging/logging.dart';

import 'session_history_paging_coordinator.dart';
import 'session_intervention_coordinator.dart';
import 'session_message_submission_coordinator.dart';
import 'session_messages_state.dart';
import 'session_notification_switch_coordinator.dart';
import 'session_resume_refresh_coordinator.dart';
import 'session_route_context_coordinator.dart';
import 'session_workspace_coordinator.dart';

class SessionMessagesCubit extends Cubit<SessionMessagesState> {
  static const defaultThinkingMode = 'balanced';
  static final _logger = Logger('SessionMessagesCubit');
  final DeviceCubit agentCubit;
  final SessionCubit sessionCubit;
  final ConversationRepository conversationRepository;
  final ConversationCacheRepository? conversationCacheRepository;
  final IDevicePreferencesRepository preferencesRepository;
  final DeviceCapabilitiesStore? capabilitiesStore;
  final LocalToolRuntimeService? localToolRuntime;
  final WorkspaceToolRuntimeContext? workspaceRuntimeContext;
  late final SessionWorkspaceCoordinator _workspaceCoordinator;
  late final SessionRouteContextCoordinator _routeContext;
  late final SessionInterventionCoordinator _interventionCoordinator;
  late final SessionResumeRefreshCoordinator _resumeRefreshCoordinator;
  late final SessionHistoryPagingCoordinator _historyPaging;
  late final SessionMessageSubmissionCoordinator _submissionCoordinator;
  StreamSubscription? _agentStateSubscription;
  StreamSubscription<DeviceConversationCacheSnapshot>? _cacheSubscription;
  StreamSubscription? _sessionStateSubscription;
  StreamSubscription? _messageSubscription;
  StreamSubscription? _queuedMessagesSubscription;
  StreamSubscription? _attentionSubscription;

  /// Files of the draft recoveries this Client applied, for the composer
  /// owner to restore beside the recovered text.
  final StreamController<RecoveredDraftAttachments> _recoveredDraftAttachments = StreamController<RecoveredDraftAttachments>.broadcast();
  Stream<RecoveredDraftAttachments> get recoveredDraftAttachments => _recoveredDraftAttachments.stream;
  DeviceConfig? _currentAgent;
  String? _selectedSessionId;
  final Map<String, String> _nextMessageModelByAgentId = {};
  final Map<String, String> _nextMessageThinkingByAgentId = {};

  /// The thinking value the user (or the selected conversation's own stored
  /// selection) chose, per device. It differs from
  /// [_nextMessageThinkingByAgentId] only while a route default is admitted
  /// for display and the next send: an admitted default is never a choice, so
  /// it never reaches this map, a draft or the device preference (Task 122).
  final Map<String, String> _explicitThinkingByAgentId = {};
  final Map<String, String> _nextMessageProviderByAgentId = {};
  final Set<String> _freshSessionIdsAwaitingFirstTurn = {};
  final Map<String, String> _requestedHistoryAnchors = {};
  int _requestGeneration = 0;
  Timer? _delayedLoadingTimer;

  SessionMessagesCubit({
    required this.agentCubit,
    required this.sessionCubit,
    required this.conversationRepository,
    this.conversationCacheRepository,
    required this.preferencesRepository,
    this.capabilitiesStore,
    this.localToolRuntime,
    this.workspaceRuntimeContext,
    WorkspaceSecurityClient? workspaceSecurityClient,
  }) : super(const SessionMessagesState()) {
    _workspaceCoordinator = SessionWorkspaceCoordinator(
      conversationRepository: conversationRepository,
      workspaceSecurityClient: workspaceSecurityClient,
      conversationCacheRepository: conversationCacheRepository,
      capabilitiesStore: capabilitiesStore,
      localToolRuntime: localToolRuntime,
      workspaceRuntimeContext: workspaceRuntimeContext,
      sessionCubit: sessionCubit,
      getCurrentAgent: () => _currentAgent,
      getSelectedSessionId: () => _selectedSessionId,
      getState: () => state,
      emit: emit,
      getIsClosed: () => isClosed,
    );
    _routeContext = SessionRouteContextCoordinator(
      getCurrentAgent: () => _currentAgent,
      preferencesRepository: preferencesRepository,
      nextMessageProviderByAgentId: _nextMessageProviderByAgentId,
      nextMessageModelByAgentId: _nextMessageModelByAgentId,
      nextMessageThinkingByAgentId: _nextMessageThinkingByAgentId,
      setThinking: (deviceId, value, explicit) =>
          _setThinking(deviceId, value, explicit: explicit),
    );
    _interventionCoordinator = SessionInterventionCoordinator(
      conversationRepository: conversationRepository,
      sessionCubit: sessionCubit,
      preferencesRepository: preferencesRepository,
      getCurrentAgent: () => _currentAgent,
      getState: () => state,
      emit: emit,
      getIsClosed: () => isClosed,
      setPendingRouteSelection: _routeContext.setPendingRouteSelection,
      nextMessageProviderByAgentId: _nextMessageProviderByAgentId,
      nextMessageModelByAgentId: _nextMessageModelByAgentId,
      nextMessageThinkingByAgentId: _nextMessageThinkingByAgentId,
      selectedWorkspaceForAgent: _workspaceCoordinator.selectedWorkspaceForAgent,
      getSupportsPendingSteerSendNow: () => capabilitiesStore?.getForAgent(_currentAgent?.id ?? '').supportsPendingSteerSendNow ?? false,
      getSupportsBackgroundTools: () => capabilitiesStore?.getForAgent(_currentAgent?.id ?? '').backgroundCapableTools.isNotEmpty ?? false,
      getCapability: (agentId) => capabilitiesStore?.getForAgent(agentId) ?? const Capability(),
      publishRecoveredDraftAttachments: (recovered) {
        if (!_recoveredDraftAttachments.isClosed) _recoveredDraftAttachments.add(recovered);
      },
    );
    _resumeRefreshCoordinator = SessionResumeRefreshCoordinator(conversationRepository: conversationRepository,
      getAgent: () => _currentAgent, getState: () => state, emit: emit, getIsClosed: () => isClosed,
      scheduleDelayedLoading: _scheduleDelayedLoading, cancelDelayedLoading: () => _delayedLoadingTimer?.cancel(),
      getNavigationGeneration: () => _requestGeneration);
    _historyPaging = SessionHistoryPagingCoordinator(
      conversationRepository: conversationRepository,
      getAgent: () => _currentAgent,
      getState: () => state,
      emit: emit,
      getIsClosed: () => isClosed,
      getNavigationGeneration: () => _requestGeneration,
      logger: _logger,
    );
    _submissionCoordinator = SessionMessageSubmissionCoordinator(
      conversationRepository: conversationRepository,
      sessionCubit: sessionCubit,
      getCurrentAgent: () => _currentAgent,
      getState: () => state,
      emit: emit,
      nextMessageThinkingByAgentId: _nextMessageThinkingByAgentId,
      selectedWorkspaceForAgent: _workspaceCoordinator.selectedWorkspaceForAgent,
      requiresWorkspace: _workspaceCoordinator.requiresWorkspace,
      effectiveProviderFor: _effectiveProviderFor,
      effectiveModelFor: _effectiveModelFor,
      freshSessionIdsAwaitingFirstTurn: _freshSessionIdsAwaitingFirstTurn,
    );
    _agentStateSubscription = agentCubit.stream.listen(_handleDeviceStateChange);
    _cacheSubscription = conversationCacheRepository?.snapshotStream.listen(_handleCacheSnapshot);
    _sessionStateSubscription = sessionCubit.stream.listen(_handleSessionStateChange);
    // Initial check
    _handleDeviceStateChange(agentCubit.state);
    final cacheRepository = conversationCacheRepository;
    if (cacheRepository != null) {
      _handleCacheSnapshot(cacheRepository.snapshot);
    }
    _handleSessionStateChange(sessionCubit.state);
  }

  List<DeviceWorkspace> _workspacesForAgent(String? agentId) =>
      agentId == null ? const [] : _workspaceCoordinator.workspacesForAgent(agentId);

  bool _isLoadingWorkspaces(String? agentId) =>
      agentId != null && _workspaceCoordinator.isLoadingWorkspaces(agentId);

  void _handleCacheSnapshot(DeviceConversationCacheSnapshot snapshot) {
    _workspaceCoordinator.handleCacheSnapshot(snapshot);
  }

  void _handleDeviceStateChange(DeviceState agentState) {
    if (agentState is DeviceActive) {
      final nextAgent = agentState.activeAgent;
      if (nextAgent.id != _currentAgent?.id) {
        _subscribeToAgent(nextAgent);
      } else {
        _currentAgent = nextAgent;
      }
    } else {
      final isTransientWithoutActive =
          agentState is DeviceLoading ||
          agentState is AgentInitial ||
          agentState is AgentError ||
          (agentState is DeviceNoActive && agentState.agents.isNotEmpty);
      if (isTransientWithoutActive) return;

      _requestGeneration++;
      _delayedLoadingTimer?.cancel();
      _currentAgent = null;
      workspaceRuntimeContext?.clear();
      _workspaceCoordinator.clearState();
      unawaited(_messageSubscription?.cancel());
      unawaited(_queuedMessagesSubscription?.cancel());
      unawaited(_attentionSubscription?.cancel());
      _interventionCoordinator.unbindStopRecoveryStreams();
      _interventionCoordinator.clearInFlightStopRecoveryAcks();
      _selectedSessionId = null;
      emit(const SessionMessagesState());
    }
  }

  void _handleSessionStateChange(SessionState sessionState) {
    final selectedSession = sessionState.selectedSession;
    final nextSessionId = selectedSession?.id;
    if (nextSessionId == _selectedSessionId) {
      final adoptedDeferredThinking = _routeContext.adoptDeferredSessionThinking(selectedSession);
      final routeChangedForActiveSession =
          (nextSessionId != null && _routeContext.syncConfirmedRouteFromSession(selectedSession)) ||
          adoptedDeferredThinking;
      final currentWorkspace = _currentAgent == null ? null : _workspaceCoordinator.selectedWorkspaceForAgent(_currentAgent!);
      final newPermissionMode = _workspaceCoordinator.permissionModeForWorkspace(currentWorkspace);
      final permissionChanged = state.permissionMode != newPermissionMode;
      final workspaceChanged = state.selectedWorkspace?.id != currentWorkspace?.id;
      if (routeChangedForActiveSession || permissionChanged || workspaceChanged) {
        _emitCurrentState();
      }
      return;
    }

    final requestedAnchorKey = nextSessionId == null
        ? null
        : '${selectedSession?.deviceId ?? _currentAgent?.id}:$nextSessionId';
    _requestedHistoryAnchors.removeWhere(
      (key, _) => requestedAnchorKey == null || key != requestedAnchorKey,
    );
    final generation = ++_requestGeneration;
    _delayedLoadingTimer?.cancel();
    _selectedSessionId = nextSessionId;
    if (nextSessionId == null || nextSessionId.isEmpty) {
      final currentAgent = _currentAgent;
      emit(
        state.copyWith(
          messages: currentAgent == null
              ? const <CanonicalEvent>[]
              : conversationRepository.currentMessages(currentAgent),
          queuedMessages: currentAgent == null
              ? const <CanonicalEvent>[]
              : conversationRepository.currentQueuedMessages(currentAgent),
          isProcessing: false,
          clearActiveSessionId: true,
          nextMessageProviderId: currentAgent == null ? null : _nextMessageProviderByAgentId[currentAgent.id],
          clearNextMessageProviderId: currentAgent == null && state.nextMessageProviderId != null,
          nextMessageModel: currentAgent == null ? null : _nextMessageModelByAgentId[currentAgent.id],
          clearNextMessageModel: currentAgent == null && state.nextMessageModel != null,
          nextMessageThinkingMode: currentAgent == null ? null : _nextMessageThinkingByAgentId[currentAgent.id],
          clearNextMessageThinkingMode: currentAgent == null && state.nextMessageThinkingMode != null,
          availableWorkspaces: _workspacesForAgent(currentAgent?.id),
          selectedWorkspace: currentAgent == null ? null : _workspaceCoordinator.selectedWorkspaceForAgent(currentAgent),
          clearSelectedWorkspace: currentAgent == null,
          isLoadingWorkspaces: _isLoadingWorkspaces(currentAgent?.id),
          requiresWorkspace: currentAgent != null && _workspaceCoordinator.requiresWorkspace(currentAgent),
          clearPendingSuspendedRequest: true,
          clearRuntimeNotice: true,
          clearExecutionSnapshot: true,
          clearAttentionState: true,
          clearRequestedSessionId: true,
          isHistoryLoading: false,
          showDelayedLoading: false,
          hasOlderHistory: currentAgent != null && conversationRepository.historyHasMore(currentAgent),
          hasNewerHistory: currentAgent != null && conversationRepository.historyHasNewer(currentAgent),
          isOlderHistoryLoading: false,
          clearOlderHistoryError: true,
          isNewerHistoryLoading: false,
          clearNewerHistoryError: true,
        ),
      );
      return;
    }

    if (!SessionWorkspaceCoordinator.sessionMatchesAgent(selectedSession, _currentAgent)) {
      _scheduleDelayedLoading(nextSessionId);
      emit(
        state.copyWith(
          requestedSessionId: nextSessionId,
          isHistoryLoading: true,
          showDelayedLoading: false,
          clearHistoryLoadError: true,
        ),
      );
      return;
    }

    final agent = _currentAgent;
    if (agent != null) {
      final sessionWorkspace = _workspaceCoordinator.workspaceFromSession(selectedSession);
      _workspaceCoordinator.setSessionWorkspace(
        agent,
        sessionWorkspace,
        nextSessionId: nextSessionId,
      );
      _routeContext.replaceSessionRouteContext(agent.id, selectedSession);
    }

    if (agent != null && _freshSessionIdsAwaitingFirstTurn.remove(nextSessionId)) {
      final attention = _attentionFor(agent, nextSessionId);
      emit(
        state.copyWith(
          messages: conversationRepository.currentMessages(agent),
          queuedMessages: conversationRepository.currentQueuedMessages(agent),
          isProcessing: attention?.executionSnapshot.isExecuting ?? false,
          activeSessionId: nextSessionId,
          nextMessageProviderId: _effectiveProviderFor(agent, nextSessionId),
          clearNextMessageProviderId: _effectiveProviderFor(agent, nextSessionId) == null,
          nextMessageModel: _effectiveModelFor(agent, nextSessionId),
          clearNextMessageModel: _effectiveModelFor(agent, nextSessionId) == null,
          confirmedNextMessageProviderId: _nextMessageProviderByAgentId[agent.id],
          clearConfirmedNextMessageProviderId: _nextMessageProviderByAgentId[agent.id] == null,
          confirmedNextMessageModel: _nextMessageModelByAgentId[agent.id],
          clearConfirmedNextMessageModel: _nextMessageModelByAgentId[agent.id] == null,
          pendingNextMessageProviderId: _pendingProviderForSession(nextSessionId),
          pendingNextMessageModel: _pendingModelForSession(nextSessionId),
          nextMessageThinkingMode: _nextMessageThinkingByAgentId[agent.id],
          clearNextMessageThinkingMode: _nextMessageThinkingByAgentId[agent.id] == null,
          availableWorkspaces: _workspacesForAgent(agent.id),
          selectedWorkspace: _workspaceCoordinator.selectedWorkspaceForAgent(agent),
          clearSelectedWorkspace: _workspaceCoordinator.selectedWorkspaceForAgent(agent) == null,
          isLoadingWorkspaces: _isLoadingWorkspaces(agent.id),
          requiresWorkspace: _workspaceCoordinator.requiresWorkspace(agent),
          permissionMode: _workspaceCoordinator.permissionModeForWorkspace(_workspaceCoordinator.selectedWorkspaceForAgent(agent)),
          isLoadingPermissionMode: _workspaceCoordinator.isLoadingPermissionModeForWorkspace(
            _workspaceCoordinator.selectedWorkspaceForAgent(agent),
          ),
          pendingSuspendedRequest: attention?.pendingSuspendedRequest,
          pendingSuspendedRequests: attention?.pendingSuspendedRequests ?? const [],
          clearPendingSuspendedRequest: attention?.pendingSuspendedRequest == null,
          runtimeNotice: attention?.runtimeNotice,
          clearRuntimeNotice: attention?.runtimeNotice == null,
          executionSnapshot: attention?.executionSnapshot,
          clearExecutionSnapshot: attention == null,
          attentionState: attention,
          clearAttentionState: attention == null,
          clearRequestedSessionId: true,
          isHistoryLoading: false,
          showDelayedLoading: false,
          hasOlderHistory: conversationRepository.historyHasMore(agent),
          hasNewerHistory: conversationRepository.historyHasNewer(agent),
          isOlderHistoryLoading: false,
          clearOlderHistoryError: true,
          isNewerHistoryLoading: false,
          clearNewerHistoryError: true,
        ),
      );
    } else if (agent != null) {
      _scheduleDelayedLoading(nextSessionId);

      emit(
        state.copyWith(
          requestedSessionId: nextSessionId,
          isHistoryLoading: true,
          showDelayedLoading: false,
          clearHistoryLoadError: true,
          selectedWorkspace: _workspaceCoordinator.selectedWorkspaceForAgent(agent),
          clearSelectedWorkspace: _workspaceCoordinator.selectedWorkspaceForAgent(agent) == null,
        ),
      );

      unawaited(
        _loadHistoryForAtomicSwap(
          agent,
          nextSessionId,
          generation,
          explicitNavigation: true,
        ),
      );
    }
  }

  void _scheduleDelayedLoading(String sessionId) {
    _delayedLoadingTimer?.cancel();
    _delayedLoadingTimer = Timer(const Duration(milliseconds: 300), () {
      if (!isClosed && (state.requestedSessionId ?? state.activeSessionId) == sessionId) {
        emit(state.copyWith(showDelayedLoading: true));
      }
    });
  }

  /// Retries the currently requested history load without changing the
  /// presented session. Stream updates remain gated until the retry succeeds.
  void retryHistoryLoad() {
    final agent = _currentAgent;
    final requestedSessionId = state.requestedSessionId;
    final sessionId = requestedSessionId ?? state.activeSessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty) return;
    if (requestedSessionId == null) {
      _resumeRefreshCoordinator.retry(agent, sessionId);
      return;
    }
    emit(state.copyWith(isHistoryLoading: true, showDelayedLoading: false, clearHistoryLoadError: true));
    _loadNavigationHistory(agent, sessionId);
  }

  Future<void> loadOlderHistory() => _historyPaging.loadOlderHistory();

  Future<void> loadNewerHistory() => _historyPaging.loadNewerHistory();

  void requestHistoryAnchor({
    required String deviceId,
    required String sessionId,
    required String anchorEventId,
  }) {
    final anchor = anchorEventId.trim();
    if (anchor.isEmpty) return;
    _requestedHistoryAnchors['$deviceId:$sessionId'] = anchor;
  }

  Future<void> loadAnchoredHistory(
    String anchorEventId, {
    bool forceReopen = false,
  }) async {
    final agent = _currentAgent;
    final sessionId = state.activeSessionId;
    if (agent == null ||
        sessionId == null ||
        anchorEventId.trim().isEmpty ||
        state.requestedSessionId != null ||
        state.isHistoryLoading) {
      return;
    }
    final anchorIsLoaded = state.messages.any(
      (event) => event.id == anchorEventId || event.eventId == anchorEventId,
    );
    if (anchorIsLoaded && !forceReopen) return;
    final generation = ++_requestGeneration;
    try {
      if (!anchorIsLoaded) {
        await conversationRepository.openAnchoredSessionHistory(
          agent,
          sessionId,
          anchorEventId,
        );
      }
      if (isClosed || generation != _requestGeneration || state.activeSessionId != sessionId) {
        return;
      }
      _requestedHistoryAnchors.remove('${agent.id}:$sessionId');
      emit(
        state.copyWith(
          messages: conversationRepository.currentMessages(agent),
          hasOlderHistory: conversationRepository.historyHasMore(agent),
          hasNewerHistory: conversationRepository.historyHasNewer(agent),
          isOlderHistoryLoading: false,
          clearOlderHistoryError: true,
          isNewerHistoryLoading: false,
          clearNewerHistoryError: true,
          historyOpenRevision: forceReopen ? state.historyOpenRevision + 1 : state.historyOpenRevision,
        ),
      );
    } catch (error, stackTrace) {
      if (isClosed || generation != _requestGeneration) return;
      _logger.fine(
        'Saved history anchor unavailable device_id=${agent.id} '
        'session_id=$sessionId error_type=${error.runtimeType}',
        error,
        stackTrace,
      );
    }
  }

  /// Invalidates a deleted session even when it is merely the presentation
  /// retained underneath a newer requested destination.
  void invalidateDeletedSession(String deviceId, String sessionId) {
    if (_currentAgent?.id != deviceId && state.activeSessionId != sessionId) return;
    if (state.activeSessionId != sessionId && state.requestedSessionId != sessionId) return;
    final deletingRequested = state.requestedSessionId == sessionId;
    if (deletingRequested) {
      _requestGeneration++;
      _delayedLoadingTimer?.cancel();
    }
    emit(
      state.copyWith(
        messages: state.activeSessionId == sessionId ? const <CanonicalEvent>[] : null,
        queuedMessages: state.activeSessionId == sessionId ? const <CanonicalEvent>[] : null,
        clearActiveSessionId: state.activeSessionId == sessionId,
        clearRequestedSessionId: deletingRequested,
        isHistoryLoading: deletingRequested ? false : state.isHistoryLoading,
        showDelayedLoading: deletingRequested ? false : state.showDelayedLoading,
        clearHistoryLoadError: deletingRequested,
      ),
    );
  }

  /// Loads history as explicit foreground navigation: the opening intent
  /// travels with the read that presents the conversation.
  void _loadNavigationHistory(DeviceConfig agent, String sessionId) {
    final generation = ++_requestGeneration;
    _scheduleDelayedLoading(sessionId);
    unawaited(
      _loadHistoryForAtomicSwap(agent, sessionId, generation, explicitNavigation: true),
    );
  }

  Future<void> _loadHistoryForAtomicSwap(
    DeviceConfig agent,
    String sessionId,
    int generation, {
    bool explicitNavigation = false,
  }) async {
    try {
      final anchorKey = '${agent.id}:$sessionId';
      final requestedAnchor = _requestedHistoryAnchors[anchorKey];
      if (requestedAnchor == null) {
        if (explicitNavigation) {
          await conversationRepository.openSessionHistory(agent, sessionId);
        } else {
          await conversationRepository.loadSessionHistory(agent, sessionId);
        }
      } else if (explicitNavigation) {
        await conversationRepository.openAnchoredSessionHistory(
          agent,
          sessionId,
          requestedAnchor,
        );
      } else {
        await conversationRepository.loadAnchoredSessionHistory(
          agent,
          sessionId,
          requestedAnchor,
        );
      }
      if (isClosed || generation != _requestGeneration) {
        if (!isClosed && state.requestedSessionId == sessionId && _selectedSessionId != sessionId) {
          _delayedLoadingTimer?.cancel();
        }
        return;
      }
      _requestedHistoryAnchors.remove(anchorKey);

      _delayedLoadingTimer?.cancel();
      final attention = _attentionFor(agent, sessionId);
      emit(
        state.copyWith(
          messages: conversationRepository.currentMessages(agent),
          queuedMessages: conversationRepository.currentQueuedMessages(agent),
          isProcessing: attention?.executionSnapshot.isExecuting ?? false,
          activeSessionId: sessionId,
          nextMessageProviderId: _effectiveProviderFor(agent, sessionId),
          clearNextMessageProviderId: _effectiveProviderFor(agent, sessionId) == null,
          nextMessageModel: _effectiveModelFor(agent, sessionId),
          clearNextMessageModel: _effectiveModelFor(agent, sessionId) == null,
          confirmedNextMessageProviderId: _nextMessageProviderByAgentId[agent.id],
          clearConfirmedNextMessageProviderId: _nextMessageProviderByAgentId[agent.id] == null,
          confirmedNextMessageModel: _nextMessageModelByAgentId[agent.id],
          clearConfirmedNextMessageModel: _nextMessageModelByAgentId[agent.id] == null,
          pendingNextMessageProviderId: _pendingProviderForSession(sessionId),
          pendingNextMessageModel: _pendingModelForSession(sessionId),
          nextMessageThinkingMode: _nextMessageThinkingByAgentId[agent.id],
          clearNextMessageThinkingMode: _nextMessageThinkingByAgentId[agent.id] == null,
          availableWorkspaces: _workspacesForAgent(agent.id),
          selectedWorkspace: _workspaceCoordinator.selectedWorkspaceForAgent(agent),
          clearSelectedWorkspace: _workspaceCoordinator.selectedWorkspaceForAgent(agent) == null,
          isLoadingWorkspaces: _isLoadingWorkspaces(agent.id),
          requiresWorkspace: _workspaceCoordinator.requiresWorkspace(agent),
          permissionMode: _workspaceCoordinator.permissionModeForWorkspace(_workspaceCoordinator.selectedWorkspaceForAgent(agent)),
          isLoadingPermissionMode: _workspaceCoordinator.isLoadingPermissionModeForWorkspace(
            _workspaceCoordinator.selectedWorkspaceForAgent(agent),
          ),
          pendingSuspendedRequest: attention?.pendingSuspendedRequest,
          pendingSuspendedRequests: attention?.pendingSuspendedRequests ?? const [],
          clearPendingSuspendedRequest: attention?.pendingSuspendedRequest == null,
          runtimeNotice: attention?.runtimeNotice,
          clearRuntimeNotice: attention?.runtimeNotice == null,
          executionSnapshot: attention?.executionSnapshot,
          clearExecutionSnapshot: attention == null,
          attentionState: attention,
          clearAttentionState: attention == null,
          clearRequestedSessionId: true,
          isHistoryLoading: false,
          showDelayedLoading: false,
          hasOlderHistory: conversationRepository.historyHasMore(agent),
          hasNewerHistory: conversationRepository.historyHasNewer(agent),
          isOlderHistoryLoading: false,
          clearOlderHistoryError: true,
          isNewerHistoryLoading: false,
          clearNewerHistoryError: true,
        ),
      );
    } catch (error, stackTrace) {
      if (isClosed || generation != _requestGeneration) return;
      _logger.severe(
        'History hydration failed phase=atomic_history_swap '
        'device_id=${agent.id} session_id=$sessionId generation=$generation '
        'error_type=${error.runtimeType}',
        error,
        stackTrace,
      );
      _delayedLoadingTimer?.cancel();
      emit(
        state.copyWith(
          isHistoryLoading: false,
          showDelayedLoading: false,
          historyLoadError: 'Could not load this conversation.',
        ),
      );
    }
  }

  void _subscribeToAgent(DeviceConfig? agent) {
    unawaited(_messageSubscription?.cancel());
    unawaited(_queuedMessagesSubscription?.cancel());
    unawaited(_attentionSubscription?.cancel());
    _workspaceCoordinator.cancelPolicySubscription();
    _interventionCoordinator.unbindStopRecoveryStreams();

    _currentAgent = agent;

    if (agent != null) {
      unawaited(_workspaceCoordinator.ensureWorkspacesForAgent(agent));
      final selectedSession = sessionCubit.state.selectedSession;
      final shouldLoadSelectedSession =
          selectedSession?.id == _selectedSessionId && SessionWorkspaceCoordinator.sessionMatchesAgent(selectedSession, agent);
      final sessionWorkspace = shouldLoadSelectedSession ? _workspaceCoordinator.workspaceFromSession(selectedSession) : null;
      // Only a resolved session workspace replaces the agent's selection here;
      // without one the current (possibly manual) selection is kept.
      if (sessionWorkspace != null) {
        _workspaceCoordinator.setSessionWorkspace(
          agent,
          sessionWorkspace,
          nextSessionId: _selectedSessionId,
        );
      }

      final bool isFreshSession;
      if (shouldLoadSelectedSession && _selectedSessionId != null && _selectedSessionId!.isNotEmpty) {
        if (_freshSessionIdsAwaitingFirstTurn.remove(_selectedSessionId!)) {
          isFreshSession = true;
        } else {
          isFreshSession = false;
          // The read presenting the selected conversation after an Agent
          // switch is explicit navigation, exactly as a tapped conversation.
          _loadNavigationHistory(agent, _selectedSessionId!);
        }
      } else {
        isFreshSession = false;
      }

      // Load persisted preferences if not already in memory for this session.
      // Provider and model form one route and must survive together.
      if (!_nextMessageProviderByAgentId.containsKey(agent.id)) {
        final savedProvider = preferencesRepository.getLastProvider(agent.id);
        if (savedProvider != null) {
          _nextMessageProviderByAgentId[agent.id] = savedProvider;
        }
      }
      if (!_nextMessageModelByAgentId.containsKey(agent.id)) {
        final savedModel = preferencesRepository.getLastModel(agent.id);
        if (savedModel != null) {
          _nextMessageModelByAgentId[agent.id] = savedModel;
        }
      }
      if (!_nextMessageThinkingByAgentId.containsKey(agent.id)) {
        final savedThinking = preferencesRepository.getLastThinkingMode(agent.id)?.trim();
        final caps = capabilitiesStore?.getForAgent(agent.id);
        if (caps?.usesModelThinkingControls == true) {
          if (savedThinking != null && savedThinking.isNotEmpty) {
            _setThinking(agent.id, savedThinking);
          }
        } else {
          final thinkingMode = savedThinking?.isNotEmpty == true ? savedThinking! : defaultThinkingMode;
          _setThinking(agent.id, thinkingMode);
          if (savedThinking == null || savedThinking.isEmpty) {
            unawaited(preferencesRepository.setLastThinkingMode(agent.id, thinkingMode));
          }
        }
      }

      final initialAttention = shouldLoadSelectedSession ? _attentionFor(agent, _selectedSessionId) : null;
      final bool loadingExistingSession = shouldLoadSelectedSession && !isFreshSession;
      emit(
        loadingExistingSession
            ? state.copyWith(
                requestedSessionId: _selectedSessionId,
                isHistoryLoading: true,
                showDelayedLoading: false,
                clearHistoryLoadError: true,
              )
            : state.copyWith(
                messages: conversationRepository.currentMessages(agent),
                queuedMessages: conversationRepository.currentQueuedMessages(agent),
                isProcessing: initialAttention?.executionSnapshot.isExecuting ?? false,
                activeSessionId: isFreshSession ? _selectedSessionId : null,
                clearActiveSessionId: !isFreshSession,
                clearRequestedSessionId: true,
                isHistoryLoading: false,
                nextMessageProviderId: _effectiveProviderFor(agent, _selectedSessionId),
                nextMessageModel: _effectiveModelFor(agent, _selectedSessionId),
                confirmedNextMessageProviderId: _nextMessageProviderByAgentId[agent.id],
                confirmedNextMessageModel: _nextMessageModelByAgentId[agent.id],
                pendingNextMessageProviderId: _pendingProviderForSession(_selectedSessionId),
                pendingNextMessageModel: _pendingModelForSession(_selectedSessionId),
                nextMessageThinkingMode: _nextMessageThinkingByAgentId[agent.id],
                availableWorkspaces: _workspacesForAgent(agent.id),
                selectedWorkspace: _workspaceCoordinator.selectedWorkspaceForAgent(agent),
                clearSelectedWorkspace: _workspaceCoordinator.selectedWorkspaceForAgent(agent) == null,
                isLoadingWorkspaces: _isLoadingWorkspaces(agent.id),
                requiresWorkspace: _workspaceCoordinator.requiresWorkspace(agent),
                permissionMode: _workspaceCoordinator.permissionModeForWorkspace(_workspaceCoordinator.selectedWorkspaceForAgent(agent)),
                isLoadingPermissionMode: _workspaceCoordinator.isLoadingPermissionModeForWorkspace(_workspaceCoordinator.selectedWorkspaceForAgent(agent)),
                pendingSuspendedRequest: initialAttention?.pendingSuspendedRequest,
                pendingSuspendedRequests: initialAttention?.pendingSuspendedRequests ?? const [],
                clearPendingSuspendedRequest: initialAttention?.pendingSuspendedRequest == null,
                runtimeNotice: initialAttention?.runtimeNotice,
                clearRuntimeNotice: initialAttention?.runtimeNotice == null,
                executionSnapshot: initialAttention?.executionSnapshot,
                clearExecutionSnapshot: initialAttention == null,
                attentionState: initialAttention,
                clearAttentionState: initialAttention == null,
              ),
      );

      _messageSubscription = conversationRepository.watchMessages(agent).listen((messages) {
        if (state.requestedSessionId != null) {
          // A store publication after a failed atomic history load means the
          // device transport delivers again (for example the reconnect
          // re-sync). Re-issue the failed load instead of leaving the
          // conversation on its retry surface.
          if (state.historyLoadError != null && !state.isHistoryLoading) retryHistoryLoad();
          return;
        }
        final activeSessionId = _resolvedActiveSessionId();
        final attention = _attentionFor(agent, activeSessionId);
        emit(
          state.copyWith(
            messages: List.from(messages),
            hasOlderHistory: conversationRepository.historyHasMore(agent), hasNewerHistory: conversationRepository.historyHasNewer(agent),
            pendingSteerCancellationRequestIds:
                _interventionCoordinator.prunePendingSteerCancellations(messages),
            pendingSteerSendNowInFlightMessageIds:
                _interventionCoordinator.prunePendingSteerSendNowInFlight(messages),
            isProcessing: attention?.executionSnapshot.isExecuting ?? false,
            activeSessionId: activeSessionId,
            clearActiveSessionId: activeSessionId == null,
            nextMessageProviderId: _effectiveProviderFor(agent, activeSessionId),
            nextMessageModel: _effectiveModelFor(agent, activeSessionId),
            confirmedNextMessageProviderId: _nextMessageProviderByAgentId[agent.id],
            confirmedNextMessageModel: _nextMessageModelByAgentId[agent.id],
            pendingNextMessageProviderId: _pendingProviderForSession(activeSessionId),
            pendingNextMessageModel: _pendingModelForSession(activeSessionId),
            nextMessageThinkingMode: _nextMessageThinkingByAgentId[agent.id],
            availableWorkspaces: _workspacesForAgent(agent.id),
            selectedWorkspace: _workspaceCoordinator.selectedWorkspaceForAgent(agent),
            isLoadingWorkspaces: _isLoadingWorkspaces(agent.id),
            requiresWorkspace: _workspaceCoordinator.requiresWorkspace(agent),
            permissionMode: _workspaceCoordinator.permissionModeForWorkspace(_workspaceCoordinator.selectedWorkspaceForAgent(agent)),
            isLoadingPermissionMode: _workspaceCoordinator.isLoadingPermissionModeForWorkspace(_workspaceCoordinator.selectedWorkspaceForAgent(agent)),
            pendingSuspendedRequest: attention?.pendingSuspendedRequest,
            pendingSuspendedRequests: attention?.pendingSuspendedRequests ?? const [],
            clearPendingSuspendedRequest: attention?.pendingSuspendedRequest == null,
            runtimeNotice: attention?.runtimeNotice,
            clearRuntimeNotice: attention?.runtimeNotice == null,
            executionSnapshot: attention?.executionSnapshot,
            clearExecutionSnapshot: attention == null,
            attentionState: attention,
            clearAttentionState: attention == null,
          ),
        );
      });

      _queuedMessagesSubscription = conversationRepository.watchQueuedMessages(agent).listen((queuedMessages) {
        if (state.requestedSessionId != null) return;
        final visibleIds = queuedMessages
            .where((event) => event.metadata?['queue_mutation_outcome'] == null)
            .map((event) => event.requestId)
            .whereType<String>()
            .toSet();
        emit(
          state.copyWith(
            queuedMessages: List.from(queuedMessages),
            queuedMutationRequestIds: state.queuedMutationRequestIds.intersection(visibleIds),
          ),
        );
      });

      _attentionSubscription = conversationRepository
          .watchAttentionStates(agent)
          .listen((_) => _emitAuthoritativeAttention(agent));
      _interventionCoordinator.bindStopRecoveryStreams(agent);
      _interventionCoordinator.bindPendingSteerSendNow(agent);
    }
  }

  bool _selectedSessionBelongsToCurrentClient() {
    final selectedSession = sessionCubit.state.selectedSession;
    return selectedSession?.id == _selectedSessionId && SessionWorkspaceCoordinator.sessionMatchesAgent(selectedSession, _currentAgent);
  }

  String? _resolvedActiveSessionId() {
    if (_selectedSessionBelongsToCurrentClient()) {
      return _selectedSessionId;
    }
    return state.activeSessionId ?? _selectedSessionId;
  }

  SessionAttentionState? _attentionFor(
    DeviceConfig agent,
    String? sessionId,
  ) {
    if (sessionId == null || sessionId.isEmpty) return null;
    return conversationRepository.currentAttentionStates(agent)[sessionId];
  }

  void _emitAuthoritativeAttention(DeviceConfig agent) {
    if (state.requestedSessionId != null || _currentAgent?.id != agent.id) return;
    final activeSessionId = _resolvedActiveSessionId();
    final attention = _attentionFor(agent, activeSessionId);
    // A transport rebind must not replace the last accepted authoritative
    // snapshot with a transient absence. Navigation commits replace it only
    // after history hydration succeeds.
    if (attention == null && state.attentionState?.sessionId == activeSessionId) {
      return;
    }
    emit(
      state.copyWith(
        isProcessing: attention?.executionSnapshot.isExecuting ?? false,
        pendingSuspendedRequest: attention?.pendingSuspendedRequest,
        pendingSuspendedRequests: attention?.pendingSuspendedRequests ?? const [],
        clearPendingSuspendedRequest: attention?.pendingSuspendedRequest == null,
        runtimeNotice: attention?.runtimeNotice,
        clearRuntimeNotice: attention?.runtimeNotice == null,
        executionSnapshot: attention?.executionSnapshot,
        clearExecutionSnapshot: attention == null,
        attentionState: attention,
        clearAttentionState: attention == null,
      ),
    );
  }

  /// Consumes the draft a first send started from for [sessionId], if any.
  ConversationDestination? takeFirstTurnDraft(String sessionId) => _submissionCoordinator.takeFirstTurnDraft(sessionId);
  /// Sends [text], creating the session first when none is active. Delegates to
  /// the submission coordinator, which owns eager session creation, attachment
  /// admission/dispatch, thinking-mode application, and the acceptance marker.
  Future<bool> sendMessage(
    String text, {
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
    List<Map<String, dynamic>> attachments = const [],
    bool omitThinkingMode = false,
    SendLatencyStamp? sendStamp,
    AttachmentUploadProgressCallback? onAttachmentUploadProgress, void Function(String sessionId)? onSessionCreated,
  }) => _submissionCoordinator.sendMessage(
    text,
    intent: intent,
    attachments: attachments,
    omitThinkingMode: omitThinkingMode,
    sendStamp: sendStamp,
    onAttachmentUploadProgress: onAttachmentUploadProgress, onSessionCreated: onSessionCreated,
  );

  Future<void> steerMessage(String text, {required String requestId}) =>
      _interventionCoordinator.steerMessage(text, requestId: requestId);

  Future<void> deleteQueuedMessage({required String requestId}) =>
      _interventionCoordinator.deleteQueuedMessage(requestId: requestId);

  Future<void> cancelPendingSteer({required String requestId}) =>
      _interventionCoordinator.cancelPendingSteer(requestId: requestId);

  /// Registers the live composer editor's text access so a stop-draft
  /// recovery for the shown session merges with the current editor text
  /// (including edits not yet debounce-saved) before it is acknowledged.
  void registerStopRecoveryEditor({
    required String? Function(String sessionId) currentText,
    required void Function(String sessionId, String text) applyText,
  }) {
    _interventionCoordinator.currentEditorTextForSession = currentText;
    _interventionCoordinator.applyEditorTextForSession = applyText;
  }

  /// Drops a registration made by [registerStopRecoveryEditor], unless a
  /// newer editor has already replaced it.
  void unregisterStopRecoveryEditor({
    required String? Function(String sessionId) currentText,
    required void Function(String sessionId, String text) applyText,
  }) {
    if (identical(_interventionCoordinator.currentEditorTextForSession, currentText)) {
      _interventionCoordinator.currentEditorTextForSession = null;
    }
    if (identical(_interventionCoordinator.applyEditorTextForSession, applyText)) {
      _interventionCoordinator.applyEditorTextForSession = null;
    }
  }

  Future<void> sendPendingSteerNow({required String messageId}) =>
      _interventionCoordinator.sendPendingSteerNow(messageId: messageId);

  Future<void> requestToolBackground({required String toolCallId}) =>
      _interventionCoordinator.requestToolBackground(toolCallId: toolCallId);

  Future<bool> cancelToolCall({required String toolCallId}) =>
      _interventionCoordinator.cancelToolCall(toolCallId: toolCallId);

  Future<void> stop() => _interventionCoordinator.stop();

  Future<TurnReplayResult> replayTurn({
    required String targetRequestId,
    String? targetMessageId,
    String? targetTurnId,
    int? expectedHistoryRevision,
    required TurnReplayAction action,
    String? message, List<Map<String, dynamic>>? attachmentEdits,
    bool confirmedReplayUnsafe = false, bool confirmedDropSteers = false,
    bool requireLatestRoot = false,
  }) =>
      _interventionCoordinator.replayTurn(
        targetRequestId: targetRequestId,
        targetMessageId: targetMessageId,
        targetTurnId: targetTurnId,
        expectedHistoryRevision: expectedHistoryRevision,
        action: action,
        message: message,
        attachmentEdits: attachmentEdits,
        confirmedReplayUnsafe: confirmedReplayUnsafe,
        confirmedDropSteers: confirmedDropSteers,
        requireLatestRoot: requireLatestRoot,
      );

  Future<SessionForkResult> forkSession({
    required String targetMessageId,
    required String targetTurnId,
  }) =>
      _interventionCoordinator.forkSession(
        targetMessageId: targetMessageId,
        targetTurnId: targetTurnId,
      );

  Future<void> retryRuntimeNotice() => _interventionCoordinator.retryRuntimeNotice();

  Future<void> continueWithProvider({
    required String providerInstanceId,
    String? modelId,
  }) =>
      _interventionCoordinator.continueWithProvider(
        providerInstanceId: providerInstanceId,
        modelId: modelId,
      );

  Future<bool> respondToSuspendedRequest(
    DeviceSuspendedRequest request,
    SuspendedRequestResponse response,
  ) => _interventionCoordinator.respondToSuspendedRequest(request, response);

  Future<void> updateSessionPreferences({
    String? providerId,
    String? model,
    String? thinkingMode,
  }) async {
    final agent = _currentAgent;
    final sessionId = state.activeSessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty) {
      return;
    }

    try {
      final trimmedProviderId = providerId?.trim();
      final trimmedModel = model?.trim();
      final trimmedThinkingMode = thinkingMode?.trim();

      // 1. Immediately update SessionCubit state & cache
      sessionCubit.applySessionRoutePreferences(
        sessionId,
        providerId: trimmedProviderId,
        model: trimmedModel,
        thinkingMode: thinkingMode != null ? (trimmedThinkingMode ?? '') : null,
      );

      // 2. Persist device-level last preferences and in-memory nextMessage maps
      if (trimmedProviderId != null) {
        if (trimmedProviderId.isEmpty) {
          _nextMessageProviderByAgentId.remove(agent.id);
        } else {
          _nextMessageProviderByAgentId[agent.id] = trimmedProviderId;
          unawaited(preferencesRepository.setLastProvider(agent.id, trimmedProviderId));
        }
      }

      if (trimmedModel != null) {
        if (trimmedModel.isEmpty) {
          _nextMessageModelByAgentId.remove(agent.id);
          unawaited(preferencesRepository.clearPreferences(agent.id));
        } else {
          _nextMessageModelByAgentId[agent.id] = trimmedModel;
          unawaited(preferencesRepository.setLastModel(agent.id, trimmedModel));
        }
      }

      if (thinkingMode != null) {
        if (trimmedThinkingMode == null || trimmedThinkingMode.isEmpty) {
          _setThinking(agent.id, null);
          unawaited(preferencesRepository.clearLastThinkingMode(agent.id));
        } else {
          _setThinking(agent.id, trimmedThinkingMode);
          unawaited(preferencesRepository.setLastThinkingMode(agent.id, trimmedThinkingMode));
        }
      }

      emit(
        state.copyWith(
          nextMessageProviderId: _nextMessageProviderByAgentId[agent.id],
          nextMessageModel: _nextMessageModelByAgentId[agent.id],
          nextMessageThinkingMode: _nextMessageThinkingByAgentId[agent.id],
        ),
      );

      await conversationRepository.updateSessionPreferences(
        agent,
        sessionId: sessionId,
        providerId: providerId,
        model: model,
        thinkingMode: thinkingMode,
      );
    } catch (e) {
      emit(state.copyWith(error: e.toString()));
    }
  }

  /// Moves the conversation notification switch and reports a refusal.
  ///
  /// Returns the error text when the Agent refuses, after restoring the exact
  /// previous raw metadata value; returns null on success.
  Future<String?> setNotificationsEnabled(bool enabled) =>
      SessionNotificationSwitchCoordinator(
        sessionCubit: sessionCubit,
        conversationRepository: conversationRepository,
        currentAgent: _currentAgent,
        sessionId: _resolvedActiveSessionId(),
        onError: (error) => emit(state.copyWith(error: error)),
      ).set(enabled);

  /// Shows [thinkingMode] as the open conversation's effective selection and
  /// makes it the value the next send carries, in memory only. It writes no
  /// session preference and no device preference: opening or hydrating a
  /// conversation is never a user choice (live acceptance 106b r2 G2).
  ///
  /// The admitted value is not an explicit choice either, so it leaves
  /// [explicitNextMessageThinkingMode] untouched: a New Conversation draft
  /// persists only that explicit value (Task 122 D2).
  void admitNextMessageThinkingMode(String? thinkingMode) {
    final agent = _currentAgent;
    if (agent == null) return;
    _setThinking(agent.id, thinkingMode, explicit: false);
    emit(
      state.copyWith(
        nextMessageThinkingMode: _nextMessageThinkingByAgentId[agent.id],
        clearNextMessageThinkingMode: _nextMessageThinkingByAgentId[agent.id] == null,
      ),
    );
  }

  /// The thinking value the user explicitly chose for the next send on the
  /// current device (or the selected conversation's own stored selection),
  /// excluding any route default admitted only for display and the next send.
  String? get explicitNextMessageThinkingMode {
    final agent = _currentAgent;
    return agent == null ? null : _explicitThinkingByAgentId[agent.id];
  }

  /// Sets the next-send thinking value for [deviceId]. An [explicit] value is a
  /// user choice (or the selected conversation's own stored selection) and is
  /// recorded as such; an admitted route default changes only the next-send
  /// value.
  void _setThinking(String deviceId, String? value, {bool explicit = true}) {
    final normalized = value?.trim();
    void apply(Map<String, String> values) {
      if (normalized == null || normalized.isEmpty) {
        values.remove(deviceId);
      } else {
        values[deviceId] = normalized;
      }
    }

    apply(_nextMessageThinkingByAgentId);
    if (explicit) apply(_explicitThinkingByAgentId);
  }

  void replaceNextMessagePreferences({
    String? providerId,
    String? model,
    String? thinkingMode,
  }) {
    final agent = _currentAgent;
    if (agent == null) return;

    void replace(Map<String, String> values, String? value) {
      final normalized = value?.trim();
      if (normalized == null || normalized.isEmpty) {
        values.remove(agent.id);
      } else {
        values[agent.id] = normalized;
      }
    }

    replace(_nextMessageProviderByAgentId, providerId);
    replace(_nextMessageModelByAgentId, model);
    _setThinking(agent.id, thinkingMode);
    _emitCurrentState(error: null);
  }

  void setNextMessagePreferences({
    String? providerId,
    String? model,
    String? thinkingMode,
  }) {
    final agent = _currentAgent;
    if (agent == null) {
      return;
    }

    final trimmedModel = model?.trim();
    final trimmedThinkingMode = thinkingMode?.trim();
    final trimmedProviderId = providerId?.trim();

    if (trimmedProviderId != null) {
      if (trimmedProviderId.isEmpty) {
        _nextMessageProviderByAgentId.remove(agent.id);
      } else {
        _nextMessageProviderByAgentId[agent.id] = trimmedProviderId;
        unawaited(
          preferencesRepository.setLastProvider(agent.id, trimmedProviderId),
        );
      }
    }

    if (trimmedModel != null) {
      if (trimmedModel.isEmpty) {
        _nextMessageModelByAgentId.remove(agent.id);
        unawaited(preferencesRepository.clearPreferences(agent.id)); // Or just clear model?
      } else {
        _nextMessageModelByAgentId[agent.id] = trimmedModel;
        unawaited(preferencesRepository.setLastModel(agent.id, trimmedModel));
      }
    }

    if (trimmedThinkingMode != null) {
      if (trimmedThinkingMode.isEmpty) {
        _setThinking(agent.id, null);
        unawaited(preferencesRepository.clearLastThinkingMode(agent.id));
      } else {
        _setThinking(agent.id, trimmedThinkingMode);
        unawaited(preferencesRepository.setLastThinkingMode(agent.id, trimmedThinkingMode));
      }
      final activeSessionId = state.activeSessionId;
      if (activeSessionId != null && activeSessionId.isNotEmpty) {
        sessionCubit.applyThinkingMode(
          activeSessionId,
          trimmedThinkingMode.isEmpty ? null : trimmedThinkingMode,
        );
      }
    }

    _emitCurrentState(error: null);
  }

  void stagePendingRouteSelection({String? providerId, String? model}) {
    final sessionId = state.activeSessionId;
    if (sessionId == null || sessionId.isEmpty) return;
    _routeContext.setPendingRouteSelection(
      sessionId: sessionId,
      providerId: providerId,
      modelId: model,
    );
    final pendingProvider = _pendingProviderForSession(sessionId);
    final pendingModel = _pendingModelForSession(sessionId);
    emit(
      state.copyWith(
        pendingNextMessageProviderId: pendingProvider,
        clearPendingNextMessageProviderId: pendingProvider == null,
        pendingNextMessageModel: pendingModel,
        clearPendingNextMessageModel: pendingModel == null,
      ),
    );
  }

  void clearError() {
    emit(state.copyWith(error: null));
  }

  void _emitCurrentState({String? error}) {
    if (state.requestedSessionId != null) return;
    final agent = _currentAgent;
    final activeSessionId = _resolvedActiveSessionId();
    final attention = agent == null ? null : _attentionFor(agent, activeSessionId);
    final pendingProviderId = _pendingProviderForSession(activeSessionId);
    final pendingModelId = _pendingModelForSession(activeSessionId);
    emit(
      state.copyWith(
        messages: agent == null ? const <CanonicalEvent>[] : conversationRepository.currentMessages(agent),
        queuedMessages: agent == null ? const <CanonicalEvent>[] : conversationRepository.currentQueuedMessages(agent),
        isProcessing: attention?.executionSnapshot.isExecuting ?? false,
        activeSessionId: activeSessionId,
        clearActiveSessionId: activeSessionId == null,
        nextMessageProviderId: _effectiveProviderFor(agent, activeSessionId),
        clearNextMessageProviderId: _effectiveProviderFor(agent, activeSessionId) == null,
        nextMessageModel: _effectiveModelFor(agent, activeSessionId),
        clearNextMessageModel: _effectiveModelFor(agent, activeSessionId) == null,
        confirmedNextMessageProviderId: agent == null ? null : _nextMessageProviderByAgentId[agent.id],
        clearConfirmedNextMessageProviderId: agent == null || _nextMessageProviderByAgentId[agent.id] == null,
        confirmedNextMessageModel: agent == null ? null : _nextMessageModelByAgentId[agent.id],
        clearConfirmedNextMessageModel: agent == null || _nextMessageModelByAgentId[agent.id] == null,
        pendingNextMessageProviderId: pendingProviderId,
        clearPendingNextMessageProviderId: pendingProviderId == null,
        pendingNextMessageModel: pendingModelId,
        clearPendingNextMessageModel: pendingModelId == null,
        nextMessageThinkingMode: agent == null ? null : _nextMessageThinkingByAgentId[agent.id],
        clearNextMessageThinkingMode: agent == null || _nextMessageThinkingByAgentId[agent.id] == null,
        availableWorkspaces: _workspacesForAgent(agent?.id),
        selectedWorkspace: agent == null ? null : _workspaceCoordinator.selectedWorkspaceForAgent(agent),
        isLoadingWorkspaces: _isLoadingWorkspaces(agent?.id),
        requiresWorkspace: agent != null && _workspaceCoordinator.requiresWorkspace(agent),
        permissionMode: _workspaceCoordinator.permissionModeForWorkspace(agent == null ? null : _workspaceCoordinator.selectedWorkspaceForAgent(agent)),
        isLoadingPermissionMode: _workspaceCoordinator.isLoadingPermissionModeForWorkspace(
          agent == null ? null : _workspaceCoordinator.selectedWorkspaceForAgent(agent),
        ),
        pendingSuspendedRequest: attention?.pendingSuspendedRequest,
        pendingSuspendedRequests: attention?.pendingSuspendedRequests ?? const [],
        clearPendingSuspendedRequest: attention?.pendingSuspendedRequest == null,
        runtimeNotice: attention?.runtimeNotice,
        clearRuntimeNotice: attention?.runtimeNotice == null,
        executionSnapshot: attention?.executionSnapshot,
        clearExecutionSnapshot: attention == null,
        attentionState: attention,
        clearAttentionState: attention == null,
        error: error,
      ),
    );
  }

  String? _pendingProviderForSession(String? sessionId) =>
      _routeContext.pendingProviderForSession(sessionId);

  String? _pendingModelForSession(String? sessionId) =>
      _routeContext.pendingModelForSession(sessionId);

  String? _effectiveProviderFor(DeviceConfig? agent, String? sessionId) {
    return agent == null ? null : _nextMessageProviderByAgentId[agent.id];
  }

  String? _effectiveModelFor(DeviceConfig? agent, String? sessionId) {
    return agent == null ? null : _nextMessageModelByAgentId[agent.id];
  }

  Future<void> refreshWorkspaces() => _workspaceCoordinator.refreshWorkspaces();

  Future<void> compactSession() =>
      _interventionCoordinator.compactSession();

  Future<List<SlashCommandEntry>> searchSlashCommands({String? query}) =>
      _interventionCoordinator.searchSlashCommands(query: query);

  Future<WorkspaceTreeSnapshot> browseWorkspaceTree({String? path}) =>
      _workspaceCoordinator.browseWorkspaceTree(path: path);

  void selectWorkspace(DeviceWorkspace workspace) =>
      _workspaceCoordinator.selectWorkspace(workspace);

  void clearWorkspace() => _workspaceCoordinator.clearWorkspace();

  Future<DeviceWorkspace?> createWorkspace({
    String? path,
    String? name,
    String? description,
  }) =>
      _workspaceCoordinator.createWorkspace(
        path: path,
        name: name,
        description: description,
      );

  Future<WorkspacePolicyChangeFailure?> setWorkspacePermissionMode(WorkspacePermissionMode permissionMode) =>
      _workspaceCoordinator.setWorkspacePermissionMode(permissionMode);

  @override
  Future<void> close() async {
    _delayedLoadingTimer?.cancel(); _resumeRefreshCoordinator.dispose();
    _interventionCoordinator.clearInFlightStopRecoveryAcks();
    await _agentStateSubscription?.cancel();
    await _cacheSubscription?.cancel();
    await _sessionStateSubscription?.cancel();
    await _messageSubscription?.cancel();
    await _queuedMessagesSubscription?.cancel();
    await _interventionCoordinator.disposeStopRecoveryStreams();
    await _recoveredDraftAttachments.close();
    await _attentionSubscription?.cancel();
    await _workspaceCoordinator.dispose();
    return super.close();
  }
}
