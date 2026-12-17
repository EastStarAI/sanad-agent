import 'package:logging/logging.dart';
import 'dart:async';

import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/core/interfaces/socket_service.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/nav_trace.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/thinking_control.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/domain/stores/processing_store.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_projection.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_cache_snapshot.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:sanad_client/utils/wire_instant.dart';

import 'session_state.dart';

typedef DeletedSessionIdentity = ({String deviceId, String sessionId});

class SessionCubit extends Cubit<SessionState> {
  static final _logger = Logger('SessionCubit');

  final DeviceCubit agentCubit;
  final ISocketService socketService;
  final ConversationRepository conversationRepository;
  final ProcessingStore processingStore;
  final ConversationCacheRepository? conversationCacheRepository;
  final DeviceConnectionCoordinator? connectionCoordinator;
  final ConversationHistoryController historyController;

  final Map<String, StreamSubscription> _sessionsSubscriptions = {};
  final Map<String, StreamSubscription> _sessionCreatedSubscriptions = {};
  final Map<String, StreamSubscription> _processingSubscriptions = {};
  final Map<String, StreamSubscription> _attentionSubscriptions = {};
  final Map<String, StreamSubscription> _routeSubscriptions = {};
  late final bool _ownsProcessingStore;
  StreamSubscription? _agentStateSubscription;
  StreamSubscription<DeviceConversationCacheSnapshot>? _cacheSubscription;
  final List<StreamSubscription> _globalEventSubscriptions = [];
  String? _newConversationDeviceId;
  String? _newConversationWorkspaceId;
  final StreamController<DeletedSessionIdentity> _deletedSessionsController =
      StreamController<DeletedSessionIdentity>.broadcast();
  String? _lastRefreshedDeviceId;
  final Map<String, bool> _lastOnlineByDeviceId = {};
  final _mapper = UnifiedDeviceMapper();

  Stream<DeletedSessionIdentity> get deletedSessions => _deletedSessionsController.stream;

  SessionCubit({
    required this.agentCubit,
    required this.socketService,
    required this.conversationRepository,
    ConversationHistoryController? historyController,
    ProcessingStore? processingStore,
    this.conversationCacheRepository,
    this.connectionCoordinator,
  }) : historyController = historyController ?? ConversationHistoryController(),
       processingStore = processingStore ?? ProcessingStore(),
       super(const SessionState()) {
    _ownsProcessingStore = processingStore == null;
    _cacheSubscription = conversationCacheRepository?.snapshotStream.listen(
      _onCacheSnapshot,
    );
    if (conversationCacheRepository != null) {
      _onCacheSnapshot(conversationCacheRepository!.snapshot);
    }
    _agentStateSubscription = agentCubit.stream.listen(_onDeviceStateChanged);
    _listenToGlobalSessionEvents();
    _onDeviceStateChanged(agentCubit.state);
  }

  void _onDeviceStateChanged(DeviceState agentState) {
    if (agentState is AgentInitial || agentState is DeviceLoading || agentState is AgentError) {
      return;
    }
    final agents = _agentsFrom(agentState);
    if (agents.isEmpty) {
      _resetForEmptyAgents();
      return;
    }

    _retainProcessingForAgents(agents);
    final activeAgent = agentState is DeviceActive ? agentState.activeAgent : null;
    // A non-empty DeviceNoActive state is transitional while a persisted
    // identity resolves. Keep the last cache slice visible until replacement.
    if (activeAgent != null) {
      conversationCacheRepository?.selectDevice(activeAgent.id);
    }
    final cameOnline = activeAgent != null && _lastOnlineByDeviceId[activeAgent.id] == false && activeAgent.isOnline;
    if (activeAgent != null) _lastOnlineByDeviceId[activeAgent.id] = activeAgent.isOnline;
    if (activeAgent != null && _canRefreshConversations(activeAgent)) {
      if (_lastRefreshedDeviceId != activeAgent.id) {
        _lastRefreshedDeviceId = activeAgent.id;
        unawaited(conversationCacheRepository?.refreshDeviceSidebar(activeAgent));
      } else if (cameOnline) {
        // The device answers again: sections and the workspace list whose last
        // refresh failed are refreshed once instead of keeping their banner.
        unawaited(conversationCacheRepository?.refreshStaleResources(activeAgent));
      }
    }
    _listenToClientSessionStreams(agentState);
  }

  void _resetForEmptyAgents() {
    _lastRefreshedDeviceId = null;
    _lastOnlineByDeviceId.clear();
    processingStore.clear();
    _cancelClientSessionSubscriptions();
    emit(const SessionState());
  }

  void _retainProcessingForAgents(List<DeviceConfig> agents) {
    final liveAgentIds = agents.map((agent) => agent.id).toSet();
    processingStore.retainAgents(liveAgentIds);
    _emitProcessingFromStore();
  }

  void _listenToGlobalSessionEvents() {
    for (final subscription in _globalEventSubscriptions) {
      unawaited(subscription.cancel());
    }
    _globalEventSubscriptions.clear();

    final sources = <Stream<Map<String, dynamic>>>[
      socketService.events,
      if (connectionCoordinator != null) ...[
        ...connectionCoordinator!.eventStreams,
      ],
    ];

    final seenStreams = <Stream<Map<String, dynamic>>>{};
    for (final source in sources) {
      if (!seenStreams.add(source)) {
        continue;
      }
      _globalEventSubscriptions.add(source.listen(_handleGlobalSessionEvent));
    }
  }

  @visibleForTesting
  void handleGlobalSessionEventForTesting(Map<String, dynamic> event) => _handleGlobalSessionEvent(event);

  void _handleGlobalSessionEvent(Map<String, dynamic> event) {
    final eventName = event['event'] as String?;
    final deviceId = event['device_id'] as String?;
    final payload = event['payload'];

    if (deviceId == null || payload is! Map<String, dynamic>) return;

    if (eventName == 'session_created') {
      final session = _normalizeSessionForAgentId(
        deviceId,
        Session.fromJson(payload),
      );
      if (conversationCacheRepository != null) {
        conversationCacheRepository!.applySessionCreated(deviceId, session);
        final newDraft = conversationCacheRepository!.newConversationDraft(
          deviceId,
        );
        final eventRequestId = payload['request_id']?.toString();
        if (newDraft.pendingRequestId != null &&
            (eventRequestId == null || eventRequestId == newDraft.pendingRequestId)) {
          conversationCacheRepository!.transferNewConversationDraftToSession(
            deviceId,
            session.id,
          );
        }
      } else {
        _onSessionCreated(deviceId, session);
      }
    } else if (eventName == 'session_updated' || eventName == 'session_preferences_updated') {
      final sessionId = payload['session_id'] as String?;
      if (sessionId != null) {
        _onSessionUpdated(deviceId, sessionId, payload);
      }
    } else if (eventName == 'session_deleted') {
      final sessionId = payload['session_id'] as String?;
      if (sessionId != null) _onSessionDeleted(deviceId, sessionId);
    } else if (eventName == 'user_message' || eventName == 'session.pending_steer_changed') {
      final sessionId = payload['session_id'] as String? ?? event['session_id'] as String?;
      final pendingSteerState = payload['state']?.toString();
      final isAcceptedPendingSteer =
          eventName == 'session.pending_steer_changed' &&
          (pendingSteerState == 'pending' || pendingSteerState == 'delivering' || pendingSteerState == 'delivered');
      if (sessionId != null && (eventName == 'user_message' || isAcceptedPendingSteer)) {
        conversationCacheRepository?.applyUserMessageAccepted(
          deviceId,
          sessionId,
          timestamp: _eventTimestamp(payload) ?? _eventTimestamp(event),
          requestId: payload['request_id']?.toString(),
        );
      }
    } else if (eventName == 'final_answer' || eventName == 'session.runtime_notice') {
      _releaseRefusedAcceptanceWait(eventName, deviceId, payload, event);
    } else if (eventName == 'session.message_classified') {
      _releaseAcceptanceCommandRefusal(deviceId, payload, event);
    }
  }

  static const Set<String> _acceptanceRefusalCodes = {
    'duplicate_request',
    'request_id_conflict',
    'acceptance_evidence_expired',
    'history_repair_conflict',
  };

  /// End an acceptance wait when the daemon answers a retried send with a
  /// typed command-result disposition on the existing
  /// `session.message_classified` path. The command result never enters the
  /// conversation timeline or retained refusals; it only releases the matching
  /// draft wait so the user can edit or retry instead of waiting forever.
  void _releaseAcceptanceCommandRefusal(
    String deviceId,
    Map<String, dynamic> payload,
    Map<String, dynamic> event,
  ) {
    final repository = conversationCacheRepository;
    if (repository == null) return;
    final code =
        payload['code']?.toString() ?? payload['outcome']?.toString();
    if (code == null || !_acceptanceRefusalCodes.contains(code)) return;
    final sessionId =
        payload['session_id']?.toString() ??
        event['session_id']?.toString();
    final requestId =
        payload['target_request_id']?.toString() ??
        payload['request_id']?.toString() ??
        event['request_id']?.toString();
    if (sessionId == null ||
        sessionId.isEmpty ||
        requestId == null ||
        requestId.isEmpty) {
      return;
    }
    repository.releaseRefusedDraft(deviceId, sessionId, requestId);
  }

  /// End an acceptance wait whose send the daemon refused before accepting it.
  ///
  /// A turn can reach a terminal state without the daemon ever accepting (and
  /// persisting) the message: a typed refusal (`final_answer.error_code`) and a
  /// `blocked` runtime notice are the only such outcomes. Neither publishes the
  /// canonical `user_message` a draft waits for, so the wait ends here and the
  /// user's text stays editable for a retry. Identity comes from the mapped
  /// canonical event, the same wire→domain boundary the conversation store
  /// uses, so a refusal that names another request never releases this wait.
  void _releaseRefusedAcceptanceWait(
    String? eventName,
    String deviceId,
    Map<String, dynamic> payload,
    Map<String, dynamic> event,
  ) {
    final repository = conversationCacheRepository;
    if (repository == null) return;
    final canonical = _mapper.mapLiveEvent(event);
    final sessionId =
        canonical?.sessionId ??
        payload['session_id'] as String? ??
        event['session_id'] as String?;
    if (sessionId == null) return;
    final refusedAnswer =
        canonical != null &&
        canonical.kind == EventKind.finalAnswer &&
        canonical.metadata?['error_code']?.toString().isNotEmpty == true;
    if (refusedAnswer) {
      final requestId = canonical.requestId;
      repository.releaseRefusedDraft(
        deviceId,
        sessionId,
        requestId,
        // An older agent refuses the turn without naming the request it
        // answers. The composer admits one acceptance wait per session, so a
        // typed refusal without identity can only concern that wait.
        sessionScoped: requestId == null,
      );
      return;
    }
    if (eventName != 'session.runtime_notice' ||
        payload['status']?.toString() != 'blocked') {
      return;
    }
    final requestId =
        payload['request_id']?.toString() ?? event['request_id']?.toString();
    // An accepted turn can block while a newer send waits, so an unattributed
    // notice proves nothing about that wait and must leave it alone.
    if (requestId == null || requestId.isEmpty) return;
    repository.releaseRefusedDraft(deviceId, sessionId, requestId);
  }

  void _listenToClientSessionStreams(DeviceState agentState) {
    _cancelClientSessionSubscriptions();

    final agents = _agentsFrom(agentState);
    final activeAgent = agentState is DeviceActive ? agentState.activeAgent : null;

    for (final agent in agents) {
      if (activeAgent?.id != agent.id || agentState is! DeviceActive) continue;

      unawaited(_sessionsSubscriptions[agent.id]?.cancel());
      if (conversationCacheRepository == null) {
        _sessionsSubscriptions[agent.id] = conversationRepository.watchSessions(agent).listen((sessions) {
          final nextSessions = Map<String, List<Session>>.from(state.agentSessions);
          final normalizedSessions = _normalizeSessionsForAgent(agent, sessions);
          nextSessions[agent.id] = normalizedSessions;
          final refreshed = _refreshSelectedSessionFromLists(
            nextSessions,
            fallback: state.selectedSession,
          );
          emit(
            state.copyWith(
              agentSessions: nextSessions,
              selectedSession: refreshed,
              clearSelectedSession: refreshed == null && state.selectedSession != null,
            ),
          );
        });

        _sessionCreatedSubscriptions[agent.id] = conversationRepository.watchSessionCreated(agent).listen((session) {
          _onSessionCreated(agent.id, _normalizeSessionForAgent(agent, session));
        });
      }

      unawaited(_processingSubscriptions[agent.id]?.cancel());
      _processingSubscriptions[agent.id] = conversationRepository.watchProcessing(agent).listen((snapshot) {
        processingStore.setSnapshot(agent.id, snapshot);
        _emitProcessingFromStore();
      });
      unawaited(_attentionSubscriptions[agent.id]?.cancel());
      _attentionSubscriptions[agent.id] = conversationRepository
          .watchAttentionStates(agent)
          .listen((attention) => _applyAttentionStates(agent.id, attention));
      unawaited(_routeSubscriptions[agent.id]?.cancel());
      _routeSubscriptions[agent.id] = conversationRepository
          .watchRouteSnapshots(agent)
          .listen((routes) => _applyRouteSnapshots(agent.id, routes));
    }
  }

  void _cancelClientSessionSubscriptions() {
    for (final subscription in _sessionsSubscriptions.values) {
      unawaited(subscription.cancel());
    }
    for (final subscription in _sessionCreatedSubscriptions.values) {
      unawaited(subscription.cancel());
    }
    for (final subscription in _processingSubscriptions.values) {
      unawaited(subscription.cancel());
    }
    for (final subscription in _attentionSubscriptions.values) {
      unawaited(subscription.cancel());
    }
    for (final subscription in _routeSubscriptions.values) {
      unawaited(subscription.cancel());
    }
    _sessionsSubscriptions.clear();
    _sessionCreatedSubscriptions.clear();
    _processingSubscriptions.clear();
    _attentionSubscriptions.clear();
    _routeSubscriptions.clear();
  }

  Future<void> refreshSessions() async {
    final agentState = agentCubit.state;
    final activeAgent = agentState is DeviceActive ? agentState.activeAgent : null;
    if (activeAgent == null || !_canRefreshConversations(activeAgent)) {
      return;
    }

    _setDeviceLoading(activeAgent.id, true);
    try {
      if (conversationCacheRepository != null) {
        await conversationCacheRepository!.refreshDeviceSidebar(activeAgent, force: true);
      } else {
        await conversationRepository.refreshSessions(activeAgent);
      }
    } catch (e) {
      _logger.severe('[SessionCubit] Error refreshing sessions for ${activeAgent.name}: $e');
      emit(state.copyWith(error: e.toString()));
    } finally {
      _setDeviceLoading(activeAgent.id, false);
    }
  }

  Future<void> adoptForkedSession(Session session) async {
    final deviceId = session.deviceId;
    if (deviceId == null || deviceId.isEmpty) return;
    if (conversationCacheRepository != null) {
      conversationCacheRepository!.applySessionCreated(deviceId, session);
    } else {
      _onSessionCreated(deviceId, session);
    }
    await selectSession(session);
  }

  Future<void> selectSession(Session session) async {
    final agents = _agentsFrom(agentCubit.state);
    final activeAgent = agentCubit.state is DeviceActive ? (agentCubit.state as DeviceActive).activeAgent : null;
    final agent = agents.where((a) => a.id == session.deviceId).firstOrNull ?? _agentForSessionType(agents, session);

    final resolvedSession = _resolveSessionSelection(agent, session);
    _clearNewConversationPresentation();
    if (agent != null) {
      conversationCacheRepository?.recordLastDestination(
        ConversationDestination.session(
          deviceId: agent.id,
          sessionId: resolvedSession.id,
        ),
      );
    }
    emit(state.copyWith(selectedSession: resolvedSession));

    navTrace(
      'session.selectSession',
      'session=${shortId(resolvedSession.id)} device=${shortId(resolvedSession.deviceId ?? agent?.id)} agentFound=${agent != null}',
    );
    historyController.navigateTo(
      ConversationDestination.session(
        deviceId: resolvedSession.deviceId ?? agent?.id ?? '',
        sessionId: resolvedSession.id,
      ),
    );

    // SessionMessagesCubit owns activation through loadSessionHistory. Emit
    // the requested selection first so its atomic-swap gate is installed
    // before the target store can publish messages.
    if (agent != null && activeAgent?.id != agent.id) {
      await agentCubit.switchAgent(agent);
    }
  }

  /// Replaces an identity-placeholder selection with the authoritative [session]
  /// of the same id, without navigating or re-activating it.
  ///
  /// A route restore, or a list that has not loaded yet, can leave the selected
  /// session as nothing but an id: no workspace and no metadata. Adopting the
  /// authoritative copy is what makes the composer show that session's real
  /// workspace and permission mode instead of a placeholder.
  bool adoptSelectedSession(Session session) {
    final current = state.selectedSession;
    if (current == null || current.id != session.id) return false;
    if (!current.isIdentityPlaceholder || session.isIdentityPlaceholder) {
      return false;
    }
    _clearNewConversationPresentation();
    emit(state.copyWith(selectedSession: session));
    return true;
  }

  /// Synchronously marks [session] as the selected session in this cubit's
  /// state, without switching agents or re-activating the session in the
  /// repository. Used by [SessionMessagesCubit] right after it locally creates
  /// a session, so that downstream stream listeners (whose
  /// `_selectedSessionBelongsToCurrentClient` check reads
  /// `SessionCubit.state.selectedSession`) do not clear their own
  /// `activeSessionId` before the remote `session_created` event arrives.
  void markSessionSelectedSync(Session session) {
    final current = state.selectedSession;
    if (current?.id == session.id) {
      // The route may have presented the identity placeholder for this exact
      // session id before it was created locally. Adopting the authoritative
      // projection keeps the header off "Loading..." without re-emitting a
      // selection the presenter already committed.
      adoptSelectedSession(session);
      return;
    }
    _clearNewConversationPresentation();
    final deviceId = session.deviceId;
    if (deviceId != null) {
      conversationCacheRepository?.recordLastDestination(
        ConversationDestination.session(
          deviceId: deviceId,
          sessionId: session.id,
        ),
      );
    }
    emit(state.copyWith(selectedSession: session));
  }

  void applyHistoryRevision(String sessionId, int historyRevision) {
    final selected = state.selectedSession;
    if (selected == null || selected.id != sessionId) return;
    final hasStaleListEntry = state.agentSessions.values.any(
      (sessions) => sessions.any(
        (session) => session.id == sessionId && session.historyRevision != historyRevision,
      ),
    );
    if (selected.historyRevision == historyRevision && !hasStaleListEntry) return;
    final sessionsByAgent = {
      for (final entry in state.agentSessions.entries)
        entry.key: [
          for (final session in entry.value)
            if (session.id == sessionId) session.copyWith(historyRevision: historyRevision) else session,
        ],
    };
    emit(state.copyWith(
      selectedSession: selected.copyWith(historyRevision: historyRevision),
      agentSessions: sessionsByAgent,
    ));
  }

  void applySessionRoutePreferences(
    String sessionId, {
    String? providerId,
    String? model,
    String? thinkingMode,
  }) {
    final selected = state.selectedSession;
    final normalizedProvider = providerId?.trim();
    final effectiveProvider = (normalizedProvider == null || normalizedProvider.isEmpty) ? null : normalizedProvider;
    final normalizedModel = model?.trim();
    final effectiveModel = (normalizedModel == null || normalizedModel.isEmpty) ? null : normalizedModel;
    final normalizedThinking = thinkingMode?.trim();
    final effectiveThinking = (normalizedThinking == null || normalizedThinking.isEmpty) ? null : normalizedThinking;
    final hasThinkingKey = thinkingMode != null;

    String? foundDeviceId = selected?.id == sessionId ? selected?.deviceId : null;
    if (foundDeviceId == null) {
      for (final entry in state.agentSessions.entries) {
        if (entry.value.any((s) => s.id == sessionId)) {
          foundDeviceId = entry.key;
          break;
        }
      }
    }

    Session updateSession(Session s) {
      return s.copyWith(
        modelProvider: effectiveProvider ?? s.modelProvider,
        model: effectiveModel ?? s.model,
        thinkingMode: hasThinkingKey ? effectiveThinking : s.thinkingMode,
        clearThinkingMode: hasThinkingKey && effectiveThinking == null,
      );
    }

    if (conversationCacheRepository != null && foundDeviceId != null) {
      final list = conversationCacheRepository!.sessionsForDevice(foundDeviceId);
      final index = list.indexWhere((s) => s.id == sessionId);
      if (index != -1) {
        final updated = updateSession(list[index]);
        conversationCacheRepository!.applySessionUpdated(foundDeviceId, updated);
        if (selected?.id == sessionId) {
          emit(state.copyWith(selectedSession: updated));
        }
        return;
      }
    }

    final sessionsByAgent = {
      for (final entry in state.agentSessions.entries)
        entry.key: [
          for (final session in entry.value)
            if (session.id == sessionId) updateSession(session) else session,
        ],
    };
    final updatedSelected = selected?.id == sessionId ? updateSession(selected!) : selected;
    emit(state.copyWith(selectedSession: updatedSelected, agentSessions: sessionsByAgent));
  }

  void applyThinkingMode(String sessionId, String? thinkingMode) {
    applySessionRoutePreferences(
      sessionId,
      thinkingMode: thinkingMode ?? '',
    );
  }

  void transferNewConversationDraftToSession(
    String deviceId,
    String sessionId,
  ) {
    conversationCacheRepository?.transferNewConversationDraftToSession(
      deviceId,
      sessionId,
    );
  }

  void markSessionDraftAwaitingAcceptance(
    String deviceId,
    String sessionId,
    String requestId,
  ) {
    conversationCacheRepository?.markSessionDraftAwaitingAcceptance(
      deviceId,
      sessionId,
      requestId,
    );
  }

  void markNewConversationDraftAwaitingAcceptance(
    String deviceId,
    String requestId,
  ) {
    conversationCacheRepository?.markNewConversationDraftAwaitingAcceptance(
      deviceId,
      requestId,
    );
  }

  Session _resolveSessionSelection(DeviceConfig? agent, Session session) {
    if (agent == null) {
      return session;
    }

    final normalizedInput = _normalizeSessionForAgent(agent, session);
    final sessionsForAgent = state.agentSessions[agent.id] ?? const <Session>[];
    final matched = sessionsForAgent.where((item) => item.id == normalizedInput.id).firstOrNull;
    return matched ?? normalizedInput;
  }

  Session? _refreshSelectedSessionFromLists(
    Map<String, List<Session>> sessionsByAgent, {
    Session? fallback,
  }) {
    final current = fallback;
    if (current == null) {
      return null;
    }

    final deviceId = current.deviceId;
    if (deviceId == null) {
      return current;
    }

    final agentSessions = sessionsByAgent[deviceId] ?? const <Session>[];
    final matched = agentSessions.where((session) => session.id == current.id).firstOrNull;
    if (matched != null) return matched;

    // Snapshot absence is not proof of deletion: reconnect and transport
    // handoff can briefly return an incomplete list. Explicit
    // `session_deleted` events own removal of a selected persisted session.
    return current;
  }

  /// Resolve the typed destination a device should present right now.
  ///
  /// This is the single destination resolver shared by startup restore and the
  /// device switch: the device's persisted typed last destination when one
  /// exists (carrying its nullable New Conversation workspace preselection),
  /// otherwise New Conversation for that device.
  ConversationDestination resolveDeviceDestination(String deviceId) {
    final destination = conversationCacheRepository?.restartDestination(deviceId);
    return destination ?? ConversationDestination.newConversation(deviceId: deviceId);
  }

  /// Switch the active device as exactly one typed navigation.
  ///
  /// Ordering is the contract: the cache context switches first, its projection
  /// for the target device is awaited, and only then is the resolved destination
  /// committed to [historyController]. That keeps the URL, the history current
  /// destination, the sidebar selection, and the presented conversation
  /// describing the same device. Returns the destination the caller must
  /// navigate GoRouter to.
  Future<ConversationDestination> switchActiveDevice(DeviceConfig agent) async {
    final cacheRepository = conversationCacheRepository;
    Future<void> projectionSettled = Future<void>.value();
    if (cacheRepository != null && cacheRepository.activeDeviceId != agent.id) {
      // Subscribe before switching so the snapshot that carries the new active
      // device is observed even though it is delivered asynchronously.
      projectionSettled = cacheRepository.snapshotStream.firstWhere(
        (snapshot) => snapshot.activeDeviceId == agent.id,
      );
      cacheRepository.selectDevice(agent.id);
    }
    await agentCubit.switchAgent(agent);
    await projectionSettled;

    final destination = resolveDeviceDestination(agent.id);
    navTrace(
      'session.switchDevice',
      'device=${shortId(agent.id)} -> ${destTrace(destination)} selected=${shortId(state.selectedSession?.id)}',
    );
    historyController.navigateTo(destination);
    return destination;
  }

  /// Start a New Conversation and return the typed destination presenting it.
  ///
  /// The resolved `workspaceId` is part of the returned destination, so callers
  /// must route with it rather than building a New Conversation location from
  /// their own workspace guess; otherwise the same surface exists as two typed
  /// destinations and reconciling them adds a spurious history step.
  Future<ConversationDestination> startNewChat(DeviceConfig agent, {String? workspaceId}) async {
    final activeAgent = agentCubit.state is DeviceActive ? (agentCubit.state as DeviceActive).activeAgent : null;
    if (activeAgent?.id != agent.id) {
      await agentCubit.switchAgent(agent);
    }

    final cacheRepository = conversationCacheRepository;
    final selectedSession = state.selectedSession;
    // Leaving a conversation open on this device: the new draft takes that
    // conversation's full route (provider, model and its own thinking) — the
    // standing product rule for a user-initiated New chat.
    final leavesOpenSession = selectedSession?.deviceId == agent.id;
    // Otherwise (Client startup, a route entry or a device switch) nothing
    // is being left: a persisted draft that already holds a complete route is
    // the user's own and wins, including its explicit thinking. The
    // last-selected session seeds the route only when there is no complete
    // draft route (Task 122 D1).
    final persistedDraft = leavesOpenSession ? null : cacheRepository?.newConversationDraft(agent.id);
    final keepPersistedDraft = persistedDraft?.hasCompleteRoute == true;
    final previousSession = leavesOpenSession
        ? selectedSession
        : keepPersistedDraft
        ? null
        : cacheRepository?.lastSelectedSession(agent.id);
    final requestedWorkspaceId = workspaceId?.trim();
    final restoredWorkspaceId = keepPersistedDraft
        ? persistedDraft?.workspaceId?.trim()
        : previousSession?.workspaceId?.trim();
    final canRestoreWorkspace =
        restoredWorkspaceId?.isNotEmpty == true &&
        cacheRepository?.containsWorkspace(agent.id, restoredWorkspaceId!) == true;
    final targetWorkspaceId = requestedWorkspaceId?.isNotEmpty == true
        ? requestedWorkspaceId
        : canRestoreWorkspace
        ? restoredWorkspaceId
        : null;

    final destination = ConversationDestination.newConversation(
      deviceId: agent.id,
      workspaceId: targetWorkspaceId,
    );
    navTrace(
      'session.startNewChat',
      'device=${shortId(agent.id)} requestedWs=${shortId(workspaceId)} targetWs=${shortId(targetWorkspaceId)} selected=${shortId(state.selectedSession?.id)}',
    );
    if (_newConversationDeviceId == agent.id &&
        _newConversationWorkspaceId == targetWorkspaceId &&
        state.selectedSession == null) {
      historyController.navigateTo(destination);
      return destination;
    }

    // Persist the typed destination immediately. This prevents restart
    // recovery from treating the previous session as the current route.
    cacheRepository?.recordLastDestination(destination);

    // Keep the persisted last-selected session as the source for restoring
    // new-conversation context, but mark presentation ownership before the
    // draft update emits a cache snapshot. Otherwise that snapshot is
    // mistaken for startup hydration and re-selects the previous session.
    _newConversationDeviceId = agent.id;
    _newConversationWorkspaceId = targetWorkspaceId;
    conversationRepository.beginNewSession(agent);
    // Provider and model form one route: inherit provider, model and thinking
    // only as a complete pair. A half route (e.g. a cache-decoded session that
    // has not yet refreshed its provider) clears all three so the device route
    // or readiness default applies instead.
    if (keepPersistedDraft) {
      // Only the workspace follows the resolved destination; the persisted
      // route and thinking stay exactly as the user left them.
      cacheRepository?.setNewConversationDraft(
        agent.id,
        workspaceId: targetWorkspaceId,
        clearWorkspace: targetWorkspaceId == null,
        clearPermissionMode: true,
      );
      emit(state.copyWith(clearSelectedSession: true));
      historyController.navigateTo(destination);
      return destination;
    }
    final inheritRoute = ConversationDraft.isCompleteRoute(
      previousSession?.modelProvider,
      previousSession?.model,
    );
    cacheRepository?.setNewConversationDraft(
      agent.id,
      workspaceId: targetWorkspaceId,
      providerId: inheritRoute ? previousSession?.modelProvider : null,
      model: inheritRoute ? previousSession?.model : null,
      thinkingMode: inheritRoute ? previousSession?.thinkingMode : null,
      clearWorkspace: targetWorkspaceId == null,
      clearProvider: !inheritRoute,
      clearModel: !inheritRoute,
      clearThinkingMode: !inheritRoute || previousSession?.thinkingMode?.trim().isNotEmpty != true,
      clearPermissionMode: true,
    );
    emit(state.copyWith(clearSelectedSession: true));

    historyController.navigateTo(destination);
    return destination;
  }

  void _clearNewConversationPresentation() {
    _newConversationDeviceId = null;
    _newConversationWorkspaceId = null;
  }

  Future<void> updateSessionTitle({
    required DeviceConfig agent,
    required Session session,
    required String title,
  }) async {
    final trimmedTitle = title.trim();
    if (trimmedTitle.isEmpty) return;
    await conversationRepository.updateSessionTitle(agent, session.id, trimmedTitle);
  }

  void _handleDeletionFallback(
    String deviceId,
    String sessionId, {
    required bool isCurrent,
  }) {
    if (!isCurrent) {
      historyController.removeSessionFromHistory(deviceId, sessionId);
      return;
    }

    historyController.removeSessionFromHistory(deviceId, sessionId);
    bool isValidFallback(ConversationDestination destination) {
      if (destination.isNewConversation) return true;
      if (!destination.isSession || destination.sessionId == null) return false;
      return (state.agentSessions[deviceId] ?? const <Session>[]).any(
        (session) => session.id == destination.sessionId && session.id != sessionId,
      );
    }

    final fallback =
        historyController.takePreviousSameDevice(
          deviceId,
          isValid: isValidFallback,
        ) ??
        historyController.takeForwardSameDevice(
          deviceId,
          isValid: isValidFallback,
        ) ??
        ConversationDestination.newConversation(deviceId: deviceId);
    historyController.replaceCurrent(fallback);

    if (fallback.isNewConversation) {
      final agents = _agentsFrom(agentCubit.state);
      final agent = agents.where((candidate) => candidate.id == deviceId).firstOrNull;
      if (agent != null) {
        conversationRepository.beginNewSession(agent);
      }
      conversationCacheRepository?.recordLastDestination(fallback);
      emit(state.copyWith(clearSelectedSession: true));
    } else {
      unawaited(_selectFallbackSession(fallback));
    }
  }

  Future<void> _selectFallbackSession(ConversationDestination fallback) async {
    final agents = _agentsFrom(agentCubit.state);
    final activeAgent = agentCubit.state is DeviceActive ? (agentCubit.state as DeviceActive).activeAgent : null;
    final agent = agents.where((a) => a.id == fallback.deviceId).firstOrNull;

    if (agent != null && activeAgent?.id != agent.id) {
      await agentCubit.switchAgent(agent);
    }

    final sessionsForAgent = state.agentSessions[fallback.deviceId] ?? [];
    var fallbackSession = sessionsForAgent.where((s) => s.id == fallback.sessionId).firstOrNull;
    fallbackSession ??= Session(
      id: fallback.sessionId!,
      title: 'Loading...',
      deviceId: fallback.deviceId,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );

    if (agent != null) {
      conversationCacheRepository?.recordLastDestination(
        ConversationDestination.session(
          deviceId: agent.id,
          sessionId: fallbackSession.id,
        ),
      );
    }
    emit(state.copyWith(selectedSession: fallbackSession));
  }

  Future<void> deleteSession({
    required DeviceConfig agent,
    required Session session,
  }) async {
    await conversationRepository.deleteSession(agent, session.id);
    conversationCacheRepository?.applySessionDeleted(agent.id, session.id);
    _deletedSessionsController.add((deviceId: agent.id, sessionId: session.id));
    _handleDeletionFallback(
      agent.id,
      session.id,
      isCurrent: state.selectedSession?.id == session.id,
    );
    if (conversationCacheRepository == null) {
      _removeLegacySessionRow(agent.id, session.id);
    }
  }

  void _onSessionCreated(String deviceId, Session session) {
    final nextSessions = Map<String, List<Session>>.from(state.agentSessions);
    final list = List<Session>.from(nextSessions[deviceId] ?? []);

    final selectedSession = state.selectedSession;
    final replacedTemp = selectedSession != null && selectedSession.id.isEmpty && selectedSession.deviceId == deviceId;
    if (replacedTemp) {
      list.removeWhere((t) => t.id == selectedSession.id);
    }

    final existingIndex = list.indexWhere((t) => t.id == session.id);
    if (existingIndex == -1) {
      list.insert(0, session);
    } else {
      list[existingIndex] = session;
    }

    nextSessions[deviceId] = list;
    final activeAgent = agentCubit.state is DeviceActive ? (agentCubit.state as DeviceActive).activeAgent : null;
    final shouldSelect = replacedTemp || (state.selectedSession == null && activeAgent?.id == deviceId);
    emit(state.copyWith(agentSessions: nextSessions, selectedSession: shouldSelect ? session : null));
  }

  void _onSessionUpdated(String deviceId, String sessionId, Map<String, dynamic> payload) {
    final list = conversationCacheRepository?.sessionsForDevice(deviceId) ?? state.agentSessions[deviceId];
    if (list == null) return;

    final index = list.indexWhere((session) => session.id == sessionId);
    if (index == -1) return;

    final nextSessions = Map<String, List<Session>>.from(state.agentSessions);
    final nextList = List<Session>.from(list);
    final existing = nextList[index];

    final title = payload['title'] as String?;
    final model = payload['model'] as String?;
    final modelProvider =
        payload['model_provider'] as String? ??
        payload['provider_id'] as String? ??
        payload['provider_instance_id'] as String?;
    final routeRevision = payload['route_revision'];
    final correctionRaw = payload['thinking_correction'];
    final hasCorrection = correctionRaw is Map;
    final hasThinkingModeKey = payload.containsKey('thinking_mode');
    final thinkingMode = hasThinkingModeKey ? payload['thinking_mode'] as String? : existing.thinkingMode;
    final thinkingControlRaw = payload['thinking_control'];

    final updated = existing.copyWith(
      title: title ?? existing.title,
      model: model ?? existing.model,
      modelProvider: modelProvider ?? existing.modelProvider,
      routeRevision: routeRevision is num ? routeRevision.toInt() : existing.routeRevision,
      thinkingMode: hasCorrection && !hasThinkingModeKey
          ? null
          : (hasThinkingModeKey ? thinkingMode : existing.thinkingMode),
      clearThinkingMode: hasCorrection && !hasThinkingModeKey,
      thinkingControl: thinkingControlRaw is Map
          ? ThinkingControlDescriptorDto.fromJson(
              Map<String, dynamic>.from(thinkingControlRaw),
            )
          : (hasCorrection ? null : existing.thinkingControl),
      clearThinkingControl: hasCorrection && thinkingControlRaw == null,
      updatedAt: DateTime.now(),
    ).withOwnedSessionUpdate(payload);
    if (conversationCacheRepository != null) {
      conversationCacheRepository!.applySessionUpdated(deviceId, updated);
      if (state.selectedSession?.id == sessionId) {
        emit(state.copyWith(selectedSession: updated));
      }
      return;
    }
    nextList[index] = updated;
    nextSessions[deviceId] = nextList;

    emit(
      state.copyWith(
        agentSessions: nextSessions,
        selectedSession: state.selectedSession?.id == sessionId ? updated : null,
      ),
    );
  }

  void _onSessionDeleted(String deviceId, String sessionId) {
    _deletedSessionsController.add((deviceId: deviceId, sessionId: sessionId));
    final isCurrentSession = state.selectedSession?.id == sessionId && state.selectedSession?.deviceId == deviceId;

    if (conversationCacheRepository != null) {
      conversationCacheRepository!.applySessionDeleted(deviceId, sessionId);
    } else {
      _removeLegacySessionRow(deviceId, sessionId);
    }
    _handleDeletionFallback(deviceId, sessionId, isCurrent: isCurrentSession);
  }

  /// Mirrors a confirmed deletion into the legacy (no cache repository)
  /// in-memory projection, so a delete never needs a session-list fetch.
  void _removeLegacySessionRow(String deviceId, String sessionId) {
    final list = state.agentSessions[deviceId];
    if (list == null) return;
    final nextSessions = Map<String, List<Session>>.from(state.agentSessions);
    nextSessions[deviceId] = list.where((session) => session.id != sessionId).toList();
    emit(state.copyWith(agentSessions: nextSessions));
  }

  void _setDeviceLoading(String deviceId, bool isLoading) {
    final nextLoading = Map<String, bool>.from(state.loadingSessions);
    nextLoading[deviceId] = isLoading;
    emit(state.copyWith(loadingSessions: nextLoading));
  }

  List<Session> _normalizeSessionsForAgent(DeviceConfig agent, List<Session> sessions) {
    final routes = conversationRepository.currentRouteSnapshots(agent);
    return sessions
        .map(
          (session) => applySessionRouteSnapshot(
            _normalizeSessionForAgent(agent, session),
            routes[session.id],
          ),
        )
        .toList();
  }

  Session _normalizeSessionForAgent(DeviceConfig agent, Session session) {
    if (session.deviceId == agent.id) {
      return session;
    }

    return session.copyWith(
      deviceId: session.deviceId ?? agent.id,
    );
  }

  Session _normalizeSessionForAgentId(String deviceId, Session session) {
    final agent = _agentsFrom(agentCubit.state).where((agent) => agent.id == deviceId).firstOrNull;
    if (agent == null) {
      return session.copyWith(deviceId: session.deviceId ?? deviceId);
    }
    return _normalizeSessionForAgent(agent, session);
  }

  DeviceConfig? _agentForSessionType(List<DeviceConfig> agents, Session session) {
    final matches = agents.where((agent) => agent.id == session.deviceId).toList();
    return matches.length == 1 ? matches.first : null;
  }

  void _emitProcessingFromStore() {
    final nextProcessing = processingStore.processingSessionIdsByAgentId;
    if (_processingMapsEqual(state.processingSessionIds, nextProcessing)) return;
    emit(state.copyWith(processingSessionIds: nextProcessing));
  }

  void _applyAttentionStates(
    String deviceId,
    Map<String, SessionAttentionState> attention,
  ) {
    final nextAttention = Map<String, Map<String, SessionAttentionState>>.from(
      state.attentionStates,
    );
    if (attention.isEmpty) {
      nextAttention.remove(deviceId);
    } else {
      nextAttention[deviceId] = Map.unmodifiable(attention);
    }
    final nextProcessing = Map<String, Set<String>>.from(
      state.processingSessionIds,
    );
    final executing = attention.values
        .where((entry) => entry.executionSnapshot.isExecuting)
        .map((entry) => entry.sessionId)
        .toSet();
    if (executing.isEmpty) {
      nextProcessing.remove(deviceId);
    } else {
      nextProcessing[deviceId] = executing;
    }
    final nextSuspended = Map<String, Set<String>>.from(
      state.suspendedSessionIds,
    );
    final suspended = attention.values
        .where(
          (entry) =>
              entry.pendingSuspendedRequest != null ||
              entry.visualState == SessionAttentionVisualState.blockedOrFatal ||
              entry.visualState == SessionAttentionVisualState.waiting,
        )
        .map((entry) => entry.sessionId)
        .toSet();
    if (suspended.isEmpty) {
      nextSuspended.remove(deviceId);
    } else {
      nextSuspended[deviceId] = suspended;
    }
    emit(
      state.copyWith(
        attentionStates: nextAttention,
        processingSessionIds: nextProcessing,
        suspendedSessionIds: nextSuspended,
      ),
    );
  }

  void _applyRouteSnapshots(
    String deviceId,
    Map<String, SessionRouteSnapshot> routes,
  ) {
    final nextRoutes = Map<String, Map<String, SessionRouteSnapshot>>.from(
      state.routeSnapshots,
    );
    if (routes.isEmpty) {
      nextRoutes.remove(deviceId);
    } else {
      nextRoutes[deviceId] = Map.unmodifiable(routes);
    }
    final sourceSessions =
        conversationCacheRepository?.sessionsForDevice(deviceId) ?? state.agentSessions[deviceId] ?? const <Session>[];
    final updatedSessions = sourceSessions
        .map((session) => applySessionRouteSnapshot(session, routes[session.id]))
        .toList(growable: false);
    final nextSessions = Map<String, List<Session>>.from(state.agentSessions);
    if (updatedSessions.isNotEmpty || nextSessions.containsKey(deviceId)) {
      nextSessions[deviceId] = updatedSessions;
    }
    final selected = state.selectedSession;
    final updatedSelected = selected?.deviceId == deviceId
        ? applySessionRouteSnapshot(selected!, routes[selected.id])
        : selected;
    emit(
      state.copyWith(
        routeSnapshots: nextRoutes,
        agentSessions: nextSessions,
        selectedSession: updatedSelected,
      ),
    );
  }

  bool _processingMapsEqual(Map<String, Set<String>> a, Map<String, Set<String>> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      final other = b[entry.key];
      if (other == null || other.length != entry.value.length || !other.containsAll(entry.value)) {
        return false;
      }
    }
    return true;
  }

  bool _canRefreshConversations(DeviceConfig agent) {
    if (!agent.isOnline) return false;
    return !agent.isLocalInventoryDevice || agent.isLocalReachable;
  }

  List<DeviceConfig> _agentsFrom(DeviceState agentState) {
    return switch (agentState) {
      DeviceActive(agents: final agents) => agents,
      DeviceNoActive(agents: final agents) => agents,
      _ => const <DeviceConfig>[],
    };
  }

  void _onCacheSnapshot(DeviceConversationCacheSnapshot snapshot) {
    if (isClosed) return;
    final sessionsByDevice = <String, List<Session>>{
      for (final deviceId in snapshot.contexts.keys)
        deviceId: conversationCacheRepository!
            .sessionsForDevice(deviceId)
            .map(
              (session) => applySessionRouteSnapshot(
                session,
                state.routeSnapshots[deviceId]?[session.id],
              ),
            )
            .toList(growable: false),
    };
    final activeDeviceId = snapshot.activeDeviceId;
    final lastDestination = activeDeviceId == null ? null : snapshot.contexts[activeDeviceId]?.lastDestination;
    final presentsNewConversation =
        activeDeviceId != null &&
        (_newConversationDeviceId == activeDeviceId || lastDestination == null || lastDestination.isNewConversation);
    // When the active device changed, the previously selected session belongs
    // to another device. It must not survive as the current selection:
    // keeping it would leave the new device's sidebar with no highlighted
    // conversation (its rows compare against a foreign session id) and block
    // restoring that device's last destination. Invalidate it so the fallback
    // below restores the new device's own last selected session.
    final currentSelected = state.selectedSession;
    final fallback = (currentSelected != null && activeDeviceId != null && currentSelected.deviceId != activeDeviceId)
        ? null
        : currentSelected;
    var selected = presentsNewConversation
        ? null
        : _refreshSelectedSessionFromLists(
            sessionsByDevice,
            fallback: fallback,
          );
    if (lastDestination?.isSession == true && selected == null && activeDeviceId != null) {
      final lastSessionId = lastDestination!.sessionId;
      if (lastSessionId != null) {
        selected = sessionsByDevice[activeDeviceId]?.where((session) => session.id == lastSessionId).firstOrNull;
      }
    }

    emit(
      state.copyWith(
        agentSessions: sessionsByDevice,
        selectedSession: selected,
        clearSelectedSession: selected == null && state.selectedSession != null,
      ),
    );
  }

  DateTime? _eventTimestamp(Map<String, dynamic> payload) {
    for (final key in const [
      'last_user_message_at',
      'timestamp',
      'created_at',
    ]) {
      final parsed = WireInstant.tryParse(payload[key]);
      if (parsed != null) return parsed;
    }
    return null;
  }

  @override
  Future<void> close() async {
    await _agentStateSubscription?.cancel();
    await _cacheSubscription?.cancel();
    for (final subscription in _globalEventSubscriptions) {
      await subscription.cancel();
    }
    _globalEventSubscriptions.clear();
    for (final subscription in _sessionsSubscriptions.values) {
      await subscription.cancel();
    }
    for (final subscription in _sessionCreatedSubscriptions.values) {
      await subscription.cancel();
    }
    for (final subscription in _processingSubscriptions.values) {
      await subscription.cancel();
    }
    for (final subscription in _attentionSubscriptions.values) {
      await subscription.cancel();
    }
    for (final subscription in _routeSubscriptions.values) {
      await subscription.cancel();
    }
    if (_ownsProcessingStore) {
      processingStore.dispose();
    }
    await _deletedSessionsController.close();
    return super.close();
  }
}
