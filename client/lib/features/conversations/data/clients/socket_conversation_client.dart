import 'dart:async';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/domain/stores/device_capabilities_store.dart';
import 'package:sanad_client/features/conversations/domain/models/device_conversation_store_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/device_processing_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/session_search.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/data/mappers/device_event_mapper.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_background_task_commands.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_commands.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_event_handler.dart';
import 'package:sanad_client/features/conversations/data/transport/notification_report_commands.dart';
import 'package:sanad_client/features/conversations/data/clients/conversation_resync_coordinator.dart';
import 'package:sanad_client/features/conversations/data/clients/conversation_sessions_owner.dart';
import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
import 'package:sanad_client/features/conversations/domain/models/history_hydration_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_send_now_result.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/infrastructure/socket/sanad_socket_service.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';

class SocketConversationClient
    implements
        ConversationClient,
        ConversationOpenHistoryRefreshClient,
        AttachmentSendClient,
        AttachmentReplayClient,
        BackgroundTaskSourceClient {
  DeviceConfig _config;
  final DeviceEventMapper _mapper;
  final DeviceConversationStore _store;
  final DeviceCapabilitiesStore _capabilitiesStore;
  final _sessionCreatedController = StreamController<Session>.broadcast();
  ConversationCommandGateway? _gateway;
  ConversationCommands? _commands;
  BackgroundTaskCommands? _backgroundCommands;
  NotificationReportCommands? _notificationReports;
  ConversationEventHandler? _eventHandler;
  StreamSubscription<Map<String, dynamic>>? _sessionEventsSubscription;
  StreamSubscription<SocketLifecycleState>? _socketLifecycleSubscription;
  SanadSocketService? _socketService;
  late final _resyncCoordinator = ConversationResyncCoordinator(
    listSessions: getSessions, activeSessionId: () => _store.currentSessionId,
    isConnected: () => isConnected, commands: () => _commands,
  );
  late final _sessionsOwner = ConversationSessionsOwner(
    isConnected: () => isConnected,
    commands: () => _commands,
    markSessionsResolved: (sessions) => _resyncCoordinator.markSessionsResolved(sessions),
  );

  SocketConversationClient({
    required DeviceConfig config,
    required SanadSocketService socketService,
    required DeviceCapabilitiesStore capabilitiesStore,
    DeviceConversationStoreSnapshot? initialStoreSnapshot,
  }) : _config = config,
       _mapper = UnifiedDeviceMapper(),
       _capabilitiesStore = capabilitiesStore,
       _store = DeviceConversationStore(
         thinkingStreamMode: capabilitiesStore.getForAgent(config.id).thinkingStreamMode,
         initialSnapshot: initialStoreSnapshot,
       ) {
    _bindSocketService(socketService);
    unawaited(
      capabilitiesStore.ensureFreshForAgent(_config).then((caps) {
        _store.setThinkingStreamMode(caps.thinkingStreamMode);
        _store.attachStreamRepair(supported: caps.supportsStreamSequence);
      }),
    );
  }

  @override
  DeviceConfig get config => _config;

  @override
  bool get isConnected => _socketService?.isConnected ?? false;

  @override
  Stream<List<Session>> get sessions => _sessionsOwner.sessions;

  @override
  Stream<Session> get sessionCreated => _sessionCreatedController.stream;

  @override
  Stream<DeviceProcessingSnapshot> get processing => _store.processing;

  @override
  Stream<List<CanonicalEvent>> get messages => _store.messages;

  @override
  Stream<List<CanonicalEvent>> get queuedMessages => _store.queuedMessages;

  @override
  Stream<DeviceSuspendedRequest?> get pendingSuspendedRequest => _store.pendingSuspendedRequest;

  @override
  Stream<RuntimeNotice?> get runtimeNotice => _store.runtimeNotice;

  @override
  Stream<StopDraftRecovery> get stopRecoveries => _store.stopRecoveries;
  @override
  Stream<StopRecoveryHistorySnapshot> get stopRecoveryHistory => _store.stopRecoveryHistory;

  @override
  Stream<PendingSteerSendNowResult> get pendingSteerSendNowResults => _store.pendingSteerSendNowResults;

  @override
  Stream<Map<String, SessionAttentionState>> get attentionStates => _store.attentionStates;

  @override
  Stream<Map<String, SessionRouteSnapshot>> get routeSnapshots => _store.routeSnapshots;

  @override
  List<CanonicalEvent> get currentMessages => _store.currentMessages;

  @override
  List<CanonicalEvent> get currentQueuedMessages => _store.currentQueuedMessages;

  @override
  DeviceSuspendedRequest? get currentPendingSuspendedRequest => _store.currentPendingSuspendedRequest;

  @override
  RuntimeNotice? get currentRuntimeNotice => _store.currentRuntimeNotice;

  @override
  Map<String, SessionAttentionState> get currentAttentionStates => _store.currentAttentionStates;

  @override
  void invalidatePendingSnapshots() => _store.invalidatePendingSnapshots();

  /// Marks state learned over the previous connection epoch stale; the next
  /// list row, live event, or tail reply settles it.
  void markConnectionChanged() {
    _store.markConnectionChanged();
    _sessionsOwner.invalidate();
  }

  @override
  Map<String, SessionRouteSnapshot> get currentRouteSnapshots => _store.currentRouteSnapshots;

  DeviceConversationStoreSnapshot get storeSnapshot => _store.snapshot;

  @override
  bool get isProcessing => _store.isProcessing;

  @override
  bool get isCurrentConversationProcessing => _store.isCurrentConversationProcessing;

  @override
  bool isSessionProcessing(String? sessionId) => _store.isSessionProcessing(sessionId);

  @override
  void activateSession(String sessionId) {
    _resyncCoordinator.markSessionResolved(sessionId);
    _store.activateSession(sessionId);
  }

  @override
  void beginNewSession() {
    _store.beginNewSession();
  }

  @override
  Future<Session> createSession({
    String? title,
    bool isTitlePlaceholder = false,
    String? workspaceId,
    String? providerId,
    String? model,
    String? thinkingMode,
  }) {
    return _commands!
        .createSession(
          title: title,
          isTitlePlaceholder: isTitlePlaceholder,
          workspaceId: workspaceId,
          providerId: providerId,
          model: model,
          thinkingMode: thinkingMode,
        )
        .then((session) {
          _sessionsOwner.invalidate();
          _resyncCoordinator.markSessionResolved(session.id);
          return session;
        });
  }

  @override
  Future<String?> sendMessage(
    String message, {
    String? sessionId,
    String? workspaceId,
    String? context,
    String? providerId,
    String? model,
    String? thinkingMode,
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
    SendLatencyStamp? sendStamp,
  }) {
    return _commands!.sendMessage(
      message,
      sessionId: sessionId,
      workspaceId: workspaceId,
      context: context,
      providerId: providerId,
      model: model,
      thinkingMode: thinkingMode,
      intent: intent,
      sendStamp: sendStamp,
    );
  }

  @override
  Future<String?> sendMessageWithAttachments(
    String message, {
    required String sessionId,
    String? workspaceId,
    String? context,
    String? providerId,
    String? model,
    String? thinkingMode,
    required List<Map<String, dynamic>> attachments,
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
    SendLatencyStamp? sendStamp,
    void Function(int fileIndex, double progress)? onAttachmentUploadProgress,
  }) => _commands!.sendMessageWithAttachments(
    message,
    sessionId: sessionId,
    workspaceId: workspaceId,
    context: context,
    providerId: providerId,
    model: model,
    thinkingMode: thinkingMode,
    attachments: attachments,
    intent: intent,
    sendStamp: sendStamp,
    onAttachmentUploadProgress: onAttachmentUploadProgress,
  );

  @override
  Future<void> steerMessage(
    String message, {
    required String requestId,
    required String sessionId,
  }) {
    return _commands!.steerMessage(
      message,
      requestId: requestId,
      sessionId: sessionId,
    );
  }

  @override
  Future<String?> deleteQueuedMessage({
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  }) => _commands!.deleteQueuedMessage(
    requestId: requestId,
    sessionId: sessionId,
    commandRequestId: commandRequestId,
    recoveryOwnerToken: recoveryOwnerToken,
  );

  @override
  Future<String?> cancelPendingSteer({
    required String requestId, required String sessionId,
    String? commandRequestId, String? recoveryOwnerToken,
  }) => _commands!.cancelPendingSteer(
    requestId: requestId, sessionId: sessionId,
    commandRequestId: commandRequestId, recoveryOwnerToken: recoveryOwnerToken,
  );

  @override
  Future<String?> sendPendingSteerNow({
    required String sessionId,
    required String messageId,
    required String requestId,
  }) => _commands!.sendPendingSteerNow(sessionId: sessionId, messageId: messageId, requestId: requestId);

  @override
  Future<String?> requestToolBackground({
    required String sessionId,
    required String toolCallId,
  }) => _commands!.requestToolBackground(sessionId: sessionId, toolCallId: toolCallId);

  @override
  Future<String?> cancelToolCall({
    required String sessionId,
    required String toolCallId,
  }) => _commands!.cancelToolCall(sessionId: sessionId, toolCallId: toolCallId);

  @override
  Future<String?> stop({
    String? sessionId,
    String? requestId,
    String? recoveryOwnerToken,
  }) {
    return _commands!.stop(
      sessionId: sessionId,
      requestId: requestId,
      recoveryOwnerToken: recoveryOwnerToken,
    );
  }

  @override
  Future<String?> claimStopRecovery({
    required String sessionId,
    required String stopRequestId,
    String? commandRequestId,
  }) => _commands!.claimStopRecovery(
    sessionId: sessionId,
    stopRequestId: stopRequestId,
    commandRequestId: commandRequestId,
  );

  @override
  Future<bool> acknowledgeStopRecovery({
    required String sessionId,
    required String stopRequestId,
    String? claimantId,
    String? recoveryOwnerToken,
  }) => _commands!.acknowledgeStopRecovery(
    sessionId: sessionId,
    stopRequestId: stopRequestId,
    claimantId: claimantId,
    recoveryOwnerToken: recoveryOwnerToken,
  );

  @override
  Future<TurnReplayResult> replayTurn({
    required String sessionId,
    required String targetRequestId,
    String? targetMessageId,
    String? targetTurnId,
    int? expectedHistoryRevision,
    required TurnReplayAction action,
    String? message,
    String? providerInstanceId,
    String? modelId,
    String? thinkingMode,
    bool confirmedReplayUnsafe = false,
    bool confirmedDropSteers = false,
    bool requireLatestRoot = false,
  }) => _commands!.replayTurn(
    sessionId: sessionId,
    targetRequestId: targetRequestId,
    targetMessageId: targetMessageId,
    targetTurnId: targetTurnId,
    expectedHistoryRevision: expectedHistoryRevision,
    action: action,
    message: message,
    providerInstanceId: providerInstanceId,
    modelId: modelId,
    thinkingMode: thinkingMode,
    confirmedReplayUnsafe: confirmedReplayUnsafe,
    confirmedDropSteers: confirmedDropSteers,
    requireLatestRoot: requireLatestRoot,
  );

  @override
  Future<TurnReplayResult> replayTurnWithAttachments({
    required String sessionId,
    required String targetRequestId,
    String? targetMessageId,
    String? targetTurnId,
    required int expectedHistoryRevision,
    required TurnReplayAction action,
    required String message,
    required List<Map<String, dynamic>> attachmentEdits,
    String? providerInstanceId,
    String? modelId,
    String? thinkingMode,
    bool confirmedReplayUnsafe = false,
    bool confirmedDropSteers = false,
    bool requireLatestRoot = false,
  }) => _commands!.replayTurn(
    sessionId: sessionId,
    targetRequestId: targetRequestId,
    targetMessageId: targetMessageId,
    targetTurnId: targetTurnId,
    expectedHistoryRevision: expectedHistoryRevision,
    action: action,
    message: message,
    attachmentEdits: attachmentEdits,
    providerInstanceId: providerInstanceId,
    modelId: modelId,
    thinkingMode: thinkingMode,
    confirmedReplayUnsafe: confirmedReplayUnsafe,
    confirmedDropSteers: confirmedDropSteers,
    requireLatestRoot: requireLatestRoot,
  );

  @override
  Future<SessionForkResult> forkSession({
    required String sessionId,
    required String targetMessageId,
    required String targetTurnId,
  }) => _commands!.forkSession(
    sessionId: sessionId,
    targetMessageId: targetMessageId,
    targetTurnId: targetTurnId,
  );

  @override
  Future<void> compactSession({required String sessionId}) =>
      _commands!.compactSession(sessionId: sessionId);

  @override
  Future<void> retryRuntimeNotice({
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
    String? modelId,
  }) {
    return _commands!.retryRuntimeNotice(
      sessionId: sessionId,
      requestId: requestId,
      providerInstanceId: providerInstanceId,
      modelId: modelId,
    );
  }

  @override
  Future<void> continueWithProvider({
    required String sessionId,
    required String providerInstanceId,
    String? requestId,
    String? modelId,
  }) {
    return _commands!.continueWithProvider(
      sessionId: sessionId,
      providerInstanceId: providerInstanceId,
      requestId: requestId,
      modelId: modelId,
    );
  }

  @override
  Future<void> updateSessionPreferences({
    required String sessionId,
    String? providerId,
    String? model,
    String? thinkingMode,
    bool? notificationsEnabled,
  }) {
    return _commands!.updateSessionPreferences(
      sessionId: sessionId,
      providerId: providerId,
      model: model,
      thinkingMode: thinkingMode,
      notificationsEnabled: notificationsEnabled,
    );
  }

  @override
  Future<SessionQueryResult> getSessions({SessionQueryRequest? query}) =>
      _sessionsOwner.getSessions(query: query);

  @override
  Future<SessionSearchPage> searchSessions({
    required String query,
    int limit = 20,
    String? cursor,
  }) {
    if (!isConnected || _commands == null) {
      throw const SessionSearchException(
        'device_unavailable',
        'The selected device is unavailable.',
      );
    }
    return _commands!.searchSessions(
      query: query,
      limit: limit,
      cursor: cursor,
    );
  }

  @override
  Future<SessionQueryResult> refreshSessions({SessionQueryRequest? query}) =>
      _sessionsOwner.refreshSessions(query: query);

  @override
  Future<List<DeviceWorkspace>> getWorkspaces() {
    return _commands!.getWorkspaces();
  }

  @override
  Future<List<SlashCommandEntry>> searchSlashCommands({
    String? query,
    String? workspaceId,
  }) {
    return _commands!.searchSlashCommands(
      query: query,
      workspaceId: workspaceId,
    );
  }

  @override
  Future<WorkspaceTreeSnapshot> browseWorkspaceTree({
    String? workspaceId,
    String? path,
  }) {
    return _commands!.browseWorkspaceTree(workspaceId: workspaceId, path: path);
  }

  @override
  Future<WorkspaceFileContent> readWorkspaceFile(
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  }) => _commands!.readWorkspaceFile(
    sessionId: sessionId,
    workspaceId: workspaceId,
    path: path,
    offset: offset,
    limit: limit,
    expectedRevision: expectedRevision,
  );

  @override
  Future<DeviceWorkspace> createWorkspace({
    String? path,
    String? name,
    String? description,
  }) {
    return _commands!.createWorkspace(
      path: path,
      name: name,
      description: description,
    );
  }

  @override
  Future<DeviceWorkspace> renameWorkspace({
    required String workspaceId,
    required String displayName,
  }) {
    return _commands!.renameWorkspace(
      workspaceId: workspaceId,
      displayName: displayName,
    );
  }

  @override
  Future<void> removeWorkspace({required String workspaceId}) {
    return _commands!.removeWorkspace(workspaceId: workspaceId);
  }

  @override
  Future<DeviceWorkspace> relocateWorkspace({
    required String workspaceId,
    required String newPath,
  }) {
    return _commands!.relocateWorkspace(
      workspaceId: workspaceId,
      newPath: newPath,
    );
  }

  @override
  Future<void> createFolder({
    required String parentPath,
    required String name,
  }) {
    return _commands!.createFolder(parentPath: parentPath, name: name);
  }

  @override
  Future<void> renameFolder({required String path, required String newName}) {
    return _commands!.renameFolder(path: path, newName: newName);
  }

  @override
  Future<void> deleteFolder({required String path}) {
    return _commands!.deleteFolder(path: path);
  }

  @override
  Future<List<CanonicalEvent>> loadSessionHistory(String sessionId) {
    return _commands!.loadSessionHistory(sessionId);
  }

  /// Legacy conversation-open markers only exist for older Agents. A policy
  /// Agent owns seen proof from explicit item reports, so a scrolled-up open
  /// must not cancel its unseen result.
  bool get _usesLegacyConversationOpened {
    if (!_capabilitiesStore.capabilitiesByAgentId.containsKey(_config.id)) {
      return false;
    }
    return !_capabilitiesStore.getForAgent(_config.id).supportsNotificationPolicy;
  }

  @override
  Future<List<CanonicalEvent>> openSessionHistory(String sessionId) {
    return _commands!.loadSessionHistory(
      sessionId,
      markConversationOpened: _usesLegacyConversationOpened,
    );
  }

  @override
  Future<List<CanonicalEvent>> openAnchoredSessionHistory(
    String sessionId,
    String anchorEventId,
  ) {
    return _commands!.loadSessionHistory(
      sessionId,
      anchorEventId: anchorEventId,
      markConversationOpened: _usesLegacyConversationOpened,
    );
  }

  @override
  Future<void> reportConversationOpened(String sessionId) {
    return _commands!.querySessionHistory(
      sessionId,
      conversationOpened: _usesLegacyConversationOpened,
    );
  }

  @override
  void reportNotificationDeviceUsed({bool announceOnly = false}) {
    _notificationReports?.reportDeviceUsed(announceOnly: announceOnly);
  }

  @override
  void reportNotificationVisibilityAnswer({
    required String queryId,
    required String sessionId,
    String? requestId,
    required String kind,
    String? eventId,
    required bool seen,
  }) {
    _notificationReports?.reportVisibilityAnswer(
      queryId: queryId,
      sessionId: sessionId,
      requestId: requestId,
      kind: kind,
      eventId: eventId,
      seen: seen,
    );
  }

  @override
  void reportNotificationItemSeen({
    required String sessionId,
    required String requestId,
    required String kind,
    required String eventId,
    required bool seen,
  }) {
    _notificationReports?.reportItemSeen(
      sessionId: sessionId,
      requestId: requestId,
      kind: kind,
      eventId: eventId,
      seen: seen,
    );
  }

  @override
  Future<void> querySessionHistory(String sessionId) {
    return _commands!.querySessionHistory(sessionId);
  }

  @override
  Future<List<CanonicalEvent>> loadOlderSessionHistory(String sessionId) {
    return _commands!.loadOlderSessionHistory(sessionId);
  }

  @override
  Future<List<CanonicalEvent>> loadAnchoredSessionHistory(
    String sessionId,
    String anchorEventId,
  ) {
    return _commands!.loadAnchoredSessionHistory(sessionId, anchorEventId);
  }

  @override
  Future<List<CanonicalEvent>> loadNewerSessionHistory(String sessionId) {
    return _commands!.loadNewerSessionHistory(sessionId);
  }

  @override
  bool get historyHasMore => _store.historyHasMore;

  @override
  String? get historyNextCursor => _store.historyNextCursor;

  @override
  bool get historyHasNewer => _store.historyHasNewer;

  @override
  String? get historyNextNewerCursor => _store.historyNextNewerCursor;

  /// Re-syncs the session list and the open conversation concurrently.
  Future<void> synchronizeAfterReconnect() {
    _eventHandler?.resetPermissionResolutionObservation();
    _sessionsOwner.invalidate();
    return _resyncCoordinator.synchronize();
  }

  @override
  Future<void> awaitOpenHistoryRefresh(String sessionId) => _resyncCoordinator.awaitOpenHistoryRefresh(sessionId);
  @override
  Future<void> retryOpenConversationHistoryRefresh(String sessionId) =>
      _resyncCoordinator.retryOpenConversationHistoryRefresh(sessionId);

  @override
  Future<void> updateSessionTitle(String sessionId, String title) {
    return _commands!.updateSessionTitle(sessionId, title).then((_) {
      _sessionsOwner.invalidate();
    });
  }

  @override
  Future<void> deleteSession(String sessionId) {
    return _commands!.deleteSession(sessionId).then((_) {
      _sessionsOwner.invalidate();
    });
  }

  @override
  Future<void> respondToSuspendedRequest(
    DeviceSuspendedRequest request,
    SuspendedRequestResponse response,
  ) {
    return _commands!.respondToSuspendedRequest(request, response);
  }

  void updateConfig(DeviceConfig config) {
    if (config.id != _config.id) {
      throw ArgumentError.value(config.id, 'config.id', 'Cannot replace the managed device identity.');
    }
    final retainedCloudDeviceId = config.cloudDeviceId ?? _config.cloudDeviceId;
    final updatedConfig = retainedCloudDeviceId == config.cloudDeviceId
        ? config
        : config.copyWith(
            metadata: {
              ...?config.metadata,
              'cloud_device_id': retainedCloudDeviceId,
            },
          );
    final aliasesChanged = updatedConfig.cloudDeviceId != _config.cloudDeviceId;
    _config = updatedConfig;
    final socketService = _socketService;
    if (aliasesChanged && socketService != null) {
      _bindSocketService(socketService);
    }
  }

  void updateSocketService(SanadSocketService socketService) {
    if (identical(_socketService, socketService)) {
      return;
    }
    _bindSocketService(socketService);
  }

  void _bindSocketService(SanadSocketService socketService) {
    _disposeTransportBindings();
    _sessionsOwner.markHydrationPending();
    _socketService = socketService;

    final gateway = SocketConversationCommandGateway(
      config: _config,
      controller: socketService,
    );
    _gateway = gateway;
    _backgroundCommands = BackgroundTaskCommands(gateway: gateway);
    _notificationReports = NotificationReportCommands(gateway: gateway);
    _commands = ConversationCommands(
      gateway: gateway,
      conversationStore: _store,
      mapper: _mapper,
      onSessionHydrated: _resyncCoordinator.markSessionResolved,
      supportsWorkspaceFileRead: () => _capabilitiesStore.getForAgent(_config.id).supportsWorkspaceFileRead,
    );
    _eventHandler = ConversationEventHandler(
      device: _config,
      gateway: gateway,
      conversationStore: _store,
      mapper: _mapper,
      onReplayTailHydrationRequired: (sessionId) async {
        await _commands?.loadSessionHistory(sessionId);
      },
      onPendingPermissionsRefreshRequired: (sessionId) async {
        await _commands?.loadSessionHistory(
          sessionId,
          intent: HistoryHydrationIntent.reconcileTail,
        );
      },
    );
    // The store owns ordering; the transport only supplies the one narrow
    // repair query and the peer's declared support for it.
    _store.attachStreamRepair(
      request: _commands!.readStreamState,
      supported: _capabilitiesStore.getForAgent(_config.id).supportsStreamSequence,
    );
    _sessionEventsSubscription = gateway.events.listen(_forwardSessionEvent);
    _socketLifecycleSubscription = socketService.lifecycleStateStream.listen((state) {
      if (state != SocketLifecycleState.ready) {
        _sessionsOwner.markHydrationPending();
        _eventHandler?.resetPermissionResolutionObservation();
      }
    });
  }

  void _forwardSessionEvent(Map<String, dynamic> event) {
    final payload = event['payload'] as Map<String, dynamic>? ?? {};
    final eventName = event['event'] as String?;
    final requestId = event['request_id'] as String? ?? payload['request_id'] as String?;

    if (eventName == 'sessions_list') {
      if (requestId != null && requestId.isNotEmpty) {
        return;
      }
      final sessions = payload['sessions'] as List? ?? [];
      final openSessionId = _store.currentSessionId;
      final listedSessionIds = <String>{};
      final mapped = sessions.map((session) {
        final sessionPayload = Map<String, dynamic>.from(session as Map);
        final sessionId = (sessionPayload['session_id'] ?? sessionPayload['id'])?.toString();
        if (sessionId != null && sessionId.isNotEmpty) {
          listedSessionIds.add(sessionId);
          _store.applyBackgroundTaskSummary(sessionId, sessionPayload['background_tasks'], notify: false);
          _store.hydrateSessionState(
            sessionPayload,
            sessionId: sessionId,
            source: ExecutionApplySource.reconciliation,
            applyExecution: sessionId != openSessionId,
          );
        }
        return Session.fromJson(sessionPayload);
      }).toList();
      _store.clearStaleSessionStateNotIn(listedSessionIds);
      _resyncCoordinator.markSessionsResolved(mapped);
      _sessionsOwner.applySessionsList(
        sessions: mapped,
        nextCursor: payload['next_cursor']?.toString(),
        hasMore: payload['has_more'] == true,
      );
      return;
    }

    if (eventName == 'session.background_tasks_changed') {
      // Live counts of one session: never conversation activity, only the
      // sidebar summary and the panel's refresh trigger.
      final sessionId = payload['session_id']?.toString() ?? event['session_id']?.toString();
      if (sessionId != null && sessionId.isNotEmpty) {
        _store.applyBackgroundTaskSummary(sessionId, payload['background_tasks']);
      }
      return;
    }

    if (eventName == 'session_created') {
      _sessionsOwner.invalidate();
      final sessionPayload = Map<String, dynamic>.from(payload);
      final deviceId = event['device_id'] as String?;
      if (deviceId != null && sessionPayload['device_id'] == null) {
        sessionPayload['device_id'] = deviceId;
      }
      if (!_sessionCreatedController.isClosed) {
        _sessionCreatedController.add(Session.fromJson(sessionPayload));
      }
      return;
    }

    if (eventName == 'session_updated' || eventName == 'session_deleted' || eventName == 'user_message') {
      // A canonical session change is applied locally by its owner and only
      // invalidates the shared snapshot here; it never triggers a list fetch.
      _sessionsOwner.invalidate();
    }
  }

  void _disposeTransportBindings() {
    final sessionEventsSubscription = _sessionEventsSubscription;
    if (sessionEventsSubscription != null) {
      unawaited(sessionEventsSubscription.cancel());
    }
    _sessionEventsSubscription = null;

    final socketLifecycleSubscription = _socketLifecycleSubscription;
    if (socketLifecycleSubscription != null) {
      unawaited(socketLifecycleSubscription.cancel());
    }
    _socketLifecycleSubscription = null;

    final eventHandler = _eventHandler;
    if (eventHandler != null) {
      eventHandler.dispose();
    }
    _eventHandler = null;

    final gateway = _gateway;
    if (gateway != null) {
      gateway.dispose();
    }
    _gateway = null;
    _commands = null;
    _backgroundCommands = null;
    _notificationReports = null;
  }

  @override
  Stream<String> watchBackgroundTasksChanged(DeviceConfig agent) => _store.backgroundTaskSummaries.changed;

  @override
  Future<AgentBackgroundTaskList?> loadBackgroundTasks(
    DeviceConfig agent,
    String sessionId, {
    int limit = 10,
    String? cursor,
  }) async => _backgroundCommands?.readList(sessionId: sessionId, limit: limit, cursor: cursor);

  @override
  Future<AgentBackgroundTaskOutput?> loadBackgroundTaskOutput(
    DeviceConfig agent, {
    required String sessionId,
    required String taskId,
  }) async => _backgroundCommands?.readOutput(sessionId: sessionId, taskId: taskId);

  @override
  Future<WorkspacePolicy> getWorkspacePolicy(String workspacePath) async {
    if (_gateway == null) {
      throw StateError('Command gateway not initialized');
    }
    return _commands!.getWorkspacePolicy(workspacePath);
  }

  @override
  Future<WorkspacePolicy> setWorkspacePermissionMode({
    required String workspaceId,
    required String workspacePath,
    required WorkspacePermissionMode mode,
    String? sessionId,
  }) async {
    if (_gateway == null) {
      throw StateError('Command gateway not initialized');
    }
    return _commands!.setWorkspacePermissionMode(
      workspaceId: workspaceId,
      workspacePath: workspacePath,
      mode: mode,
      sessionId: sessionId,
    );
  }

  @override
  Stream<WorkspacePolicy> watchWorkspacePolicy(String workspaceId) {
    if (_gateway == null) {
      return const Stream.empty();
    }
    return _commands!.watchWorkspacePolicy(workspaceId);
  }

  void dispose() {
    _resyncCoordinator.dispose();
    _disposeTransportBindings();
    _sessionsOwner.dispose();
    unawaited(_sessionCreatedController.close());
    _store.dispose();
  }
}
