import 'dart:async';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/domain/models/device_processing_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/session_search.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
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
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';

class SocketConversationRepository
    implements
        ConversationRepository,
        ConversationResynchronizationSource,
        ConversationDeviceReadinessSource,
        ConversationOpenHistoryRefreshSource,
        AttachmentSendRepository,
        AttachmentReplayRepository {
  final ConversationClientRegistry _clientRegistry;

  SocketConversationRepository(this._clientRegistry);

  @override
  Stream<DeviceConfig> get resynchronizations {
    final registry = _clientRegistry;
    if (registry is ConversationResynchronizationSource) {
      return (registry as ConversationResynchronizationSource).resynchronizations;
    }
    return const Stream<DeviceConfig>.empty();
  }

  @override
  bool isDeviceReadyForRefresh(DeviceConfig agent) {
    final registry = _clientRegistry;
    final client = registry is ConversationClientLookupSource
        ? (registry as ConversationClientLookupSource).existingConversationClientForAgentId(agent.id)
        : _clientFor(agent);
    return client != null && client.config.isOnline && client.isConnected;
  }

  @override
  Future<void> awaitOpenHistoryRefresh(DeviceConfig agent, String sessionId) {
    final client = _clientFor(agent);
    if (client is! ConversationOpenHistoryRefreshClient) return Future<void>.value();
    return (client as ConversationOpenHistoryRefreshClient).awaitOpenHistoryRefresh(sessionId);
  }

  @override
  Future<void> retryOpenConversationHistoryRefresh(DeviceConfig agent, String sessionId) {
    final client = _clientFor(agent);
    if (client is! ConversationOpenHistoryRefreshClient) return Future<void>.value();
    return (client as ConversationOpenHistoryRefreshClient).retryOpenConversationHistoryRefresh(sessionId);
  }

  @override
  Stream<List<Session>> watchSessions(DeviceConfig agent) async* {
    final client = _clientFor(agent);
    if (agent.isOnline && client.isConnected) {
      try {
        final result = await client.getSessions();
        yield result.sessions;
      } catch (_) {}
    }
    yield* client.sessions;
  }

  @override
  Stream<Session> watchSessionCreated(DeviceConfig agent) => _clientFor(agent).sessionCreated;

  @override
  Stream<DeviceProcessingSnapshot> watchProcessing(DeviceConfig agent) => _clientFor(agent).processing;

  @override
  Stream<List<CanonicalEvent>> watchMessages(DeviceConfig agent) => _clientFor(agent).messages;

  @override
  Stream<List<CanonicalEvent>> watchQueuedMessages(DeviceConfig agent) => _clientFor(agent).queuedMessages;

  @override
  Stream<DeviceSuspendedRequest?> watchPendingSuspension(DeviceConfig agent) =>
      _clientFor(agent).pendingSuspendedRequest;

  @override
  Stream<RuntimeNotice?> watchRuntimeNotice(DeviceConfig agent) => _clientFor(agent).runtimeNotice;

  @override
  Stream<StopDraftRecovery> watchStopRecoveries(DeviceConfig agent) => _clientFor(agent).stopRecoveries;

  @override
  Stream<StopRecoveryHistorySnapshot> watchStopRecoveryHistory(DeviceConfig agent) =>
      _clientFor(agent).stopRecoveryHistory;

  @override
  Stream<PendingSteerSendNowResult> watchPendingSteerSendNowResults(
    DeviceConfig agent,
  ) => _clientFor(agent).pendingSteerSendNowResults;

  @override
  Stream<Map<String, SessionAttentionState>> watchAttentionStates(
    DeviceConfig agent,
  ) async* {
    final client = _clientFor(agent);
    yield client.currentAttentionStates;
    yield* client.attentionStates;
  }

  @override
  Stream<Map<String, SessionRouteSnapshot>> watchRouteSnapshots(
    DeviceConfig agent,
  ) async* {
    final client = _clientFor(agent);
    yield client.currentRouteSnapshots;
    yield* client.routeSnapshots;
  }

  @override
  List<CanonicalEvent> currentMessages(DeviceConfig agent) => _clientFor(agent).currentMessages;

  @override
  List<CanonicalEvent> currentQueuedMessages(DeviceConfig agent) => _clientFor(agent).currentQueuedMessages;

  @override
  bool isProcessing(DeviceConfig agent) => _clientFor(agent).isProcessing;

  @override
  bool isCurrentConversationProcessing(DeviceConfig agent) => _clientFor(agent).isCurrentConversationProcessing;

  @override
  bool isSessionProcessing(DeviceConfig agent, String? sessionId) => _clientFor(agent).isSessionProcessing(sessionId);

  @override
  DeviceSuspendedRequest? currentPendingSuspendedRequest(DeviceConfig agent) =>
      _clientFor(agent).currentPendingSuspendedRequest;

  @override
  RuntimeNotice? currentRuntimeNotice(DeviceConfig agent) => _clientFor(agent).currentRuntimeNotice;

  @override
  Map<String, SessionAttentionState> currentAttentionStates(
    DeviceConfig agent,
  ) => _clientFor(agent).currentAttentionStates;

  @override
  void invalidatePendingSnapshots(DeviceConfig agent) {
    final registry = _clientRegistry;
    final client = registry is ConversationClientLookupSource
        ? (registry as ConversationClientLookupSource).existingConversationClientForAgentId(agent.id)
        : null;
    client?.invalidatePendingSnapshots();
  }

  @override
  Map<String, SessionRouteSnapshot> currentRouteSnapshots(DeviceConfig agent) =>
      _clientFor(agent).currentRouteSnapshots;

  @override
  void activateSession(DeviceConfig agent, String sessionId) {
    _clientFor(agent).activateSession(sessionId);
  }

  @override
  void beginNewSession(DeviceConfig agent) {
    _clientFor(agent).beginNewSession();
  }

  @override
  Future<Session> createSession(
    DeviceConfig agent, {
    String? title,
    bool isTitlePlaceholder = false,
    String? workspaceId,
    String? providerId,
    String? model,
    String? thinkingMode,
  }) {
    return _clientFor(agent).createSession(
      title: title,
      isTitlePlaceholder: isTitlePlaceholder,
      workspaceId: workspaceId,
      providerId: providerId,
      model: model,
      thinkingMode: thinkingMode,
    );
  }

  @override
  Future<String?> sendMessage(
    DeviceConfig agent,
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
    return _clientFor(agent).sendMessage(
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
    DeviceConfig agent,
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
  }) {
    final client = _clientFor(agent);
    if (client is! AttachmentSendClient) {
      throw StateError('Attachment admission is unavailable.');
    }
    return (client as AttachmentSendClient).sendMessageWithAttachments(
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
  }

  @override
  Future<void> steerMessage(
    DeviceConfig agent,
    String message, {
    required String requestId,
    required String sessionId,
  }) {
    return _clientFor(agent).steerMessage(message, requestId: requestId, sessionId: sessionId);
  }

  @override
  Future<String?> deleteQueuedMessage(
    DeviceConfig agent, {
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  }) => _clientFor(agent).deleteQueuedMessage(
    requestId: requestId,
    sessionId: sessionId,
    commandRequestId: commandRequestId,
    recoveryOwnerToken: recoveryOwnerToken,
  );

  @override
  Future<String?> cancelPendingSteer(
    DeviceConfig agent, {
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  }) => _clientFor(agent).cancelPendingSteer(
    requestId: requestId,
    sessionId: sessionId,
    commandRequestId: commandRequestId,
    recoveryOwnerToken: recoveryOwnerToken,
  );

  @override
  Future<String?> sendPendingSteerNow(
    DeviceConfig agent, {
    required String sessionId,
    required String messageId,
    required String requestId,
  }) => _clientFor(agent).sendPendingSteerNow(
    sessionId: sessionId,
    messageId: messageId,
    requestId: requestId,
  );

  @override
  Future<String?> requestToolBackground(
    DeviceConfig agent, {
    required String sessionId,
    required String toolCallId,
  }) => _clientFor(agent).requestToolBackground(
    sessionId: sessionId,
    toolCallId: toolCallId,
  );

  @override
  Future<String?> cancelToolCall(
    DeviceConfig agent, {
    required String sessionId,
    required String toolCallId,
  }) => _clientFor(agent).cancelToolCall(
    sessionId: sessionId,
    toolCallId: toolCallId,
  );

  @override
  Future<String?> stop(
    DeviceConfig agent, {
    String? sessionId,
    String? requestId,
    String? recoveryOwnerToken,
  }) {
    return _clientFor(agent).stop(
      sessionId: sessionId,
      requestId: requestId,
      recoveryOwnerToken: recoveryOwnerToken,
    );
  }

  @override
  Future<String?> claimStopRecovery(
    DeviceConfig agent, {
    required String sessionId,
    required String stopRequestId,
    String? commandRequestId,
  }) => _clientFor(agent).claimStopRecovery(
    sessionId: sessionId,
    stopRequestId: stopRequestId,
    commandRequestId: commandRequestId,
  );

  @override
  Future<bool> acknowledgeStopRecovery(
    DeviceConfig agent, {
    required String sessionId,
    required String stopRequestId,
    String? claimantId,
    String? recoveryOwnerToken,
  }) => _clientFor(agent).acknowledgeStopRecovery(
    sessionId: sessionId,
    stopRequestId: stopRequestId,
    claimantId: claimantId,
    recoveryOwnerToken: recoveryOwnerToken,
  );

  @override
  Future<TurnReplayResult> replayTurn(
    DeviceConfig agent, {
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
  }) => _clientFor(agent).replayTurn(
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
  Future<TurnReplayResult> replayTurnWithAttachments(
    DeviceConfig agent, {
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
  }) {
    final client = _clientFor(agent);
    if (client is! AttachmentReplayClient) {
      return Future.value(
        const TurnReplayResult(
          outcome: 'attachments_unsupported',
          safety: TurnReplaySafety.unknown,
          requiresConfirmation: false,
        ),
      );
    }
    return (client as AttachmentReplayClient).replayTurnWithAttachments(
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
  }

  @override
  Future<SessionForkResult> forkSession(
    DeviceConfig agent, {
    required String sessionId,
    required String targetMessageId,
    required String targetTurnId,
  }) => _clientFor(agent).forkSession(
    sessionId: sessionId,
    targetMessageId: targetMessageId,
    targetTurnId: targetTurnId,
  );

  @override
  Future<void> compactSession(
    DeviceConfig agent, {
    required String sessionId,
  }) => _clientFor(agent).compactSession(sessionId: sessionId);

  @override
  Future<void> retryRuntimeNotice(
    DeviceConfig agent, {
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
    String? modelId,
  }) {
    return _clientFor(agent).retryRuntimeNotice(
      sessionId: sessionId,
      requestId: requestId,
      providerInstanceId: providerInstanceId,
      modelId: modelId,
    );
  }

  @override
  Future<void> continueWithProvider(
    DeviceConfig agent, {
    required String sessionId,
    required String providerInstanceId,
    String? requestId,
    String? modelId,
  }) {
    return _clientFor(agent).continueWithProvider(
      sessionId: sessionId,
      providerInstanceId: providerInstanceId,
      requestId: requestId,
      modelId: modelId,
    );
  }

  @override
  Future<void> updateSessionPreferences(
    DeviceConfig agent, {
    required String sessionId,
    String? providerId,
    String? model,
    String? thinkingMode,
    bool? notificationsEnabled,
  }) {
    return _clientFor(agent).updateSessionPreferences(
      sessionId: sessionId,
      providerId: providerId,
      model: model,
      thinkingMode: thinkingMode,
      notificationsEnabled: notificationsEnabled,
    );
  }

  @override
  Future<SessionQueryResult> getSessions(
    DeviceConfig agent, {
    SessionQueryRequest? query,
  }) {
    return _clientFor(agent).getSessions(query: query);
  }

  @override
  Future<SessionSearchPage> searchSessions(
    DeviceConfig agent, {
    required String query,
    int limit = 20,
    String? cursor,
  }) {
    return _clientFor(agent).searchSessions(
      query: query,
      limit: limit,
      cursor: cursor,
    );
  }

  @override
  Future<SessionQueryResult> refreshSessions(
    DeviceConfig agent, {
    SessionQueryRequest? query,
  }) {
    return _clientFor(agent).refreshSessions(query: query);
  }

  @override
  Future<List<DeviceWorkspace>> getWorkspaces(DeviceConfig agent) {
    return _clientFor(agent).getWorkspaces();
  }

  @override
  Future<List<SlashCommandEntry>> searchSlashCommands(
    DeviceConfig agent, {
    String? query,
    String? workspaceId,
  }) {
    return _clientFor(agent).searchSlashCommands(query: query, workspaceId: workspaceId);
  }

  @override
  Future<WorkspaceTreeSnapshot> browseWorkspaceTree(
    DeviceConfig agent, {
    String? workspaceId,
    String? path,
  }) {
    return _clientFor(agent).browseWorkspaceTree(workspaceId: workspaceId, path: path);
  }

  @override
  Future<WorkspaceFileContent> readWorkspaceFile(
    DeviceConfig agent,
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  }) {
    return _clientFor(agent).readWorkspaceFile(
      sessionId,
      workspaceId: workspaceId,
      path: path,
      offset: offset,
      limit: limit,
      expectedRevision: expectedRevision,
    );
  }

  @override
  Future<DeviceWorkspace> createWorkspace(
    DeviceConfig agent, {
    String? path,
    String? name,
    String? description,
  }) {
    return _clientFor(agent).createWorkspace(path: path, name: name, description: description);
  }

  @override
  Future<DeviceWorkspace> renameWorkspace(
    DeviceConfig agent, {
    required String workspaceId,
    required String displayName,
  }) {
    return _clientFor(agent).renameWorkspace(workspaceId: workspaceId, displayName: displayName);
  }

  @override
  Future<void> removeWorkspace(
    DeviceConfig agent, {
    required String workspaceId,
  }) {
    return _clientFor(agent).removeWorkspace(workspaceId: workspaceId);
  }

  @override
  Future<DeviceWorkspace> relocateWorkspace(
    DeviceConfig agent, {
    required String workspaceId,
    required String newPath,
  }) {
    return _clientFor(agent).relocateWorkspace(workspaceId: workspaceId, newPath: newPath);
  }

  @override
  Future<void> createFolder(
    DeviceConfig agent, {
    required String parentPath,
    required String name,
  }) {
    return _clientFor(agent).createFolder(parentPath: parentPath, name: name);
  }

  @override
  Future<void> renameFolder(
    DeviceConfig agent, {
    required String path,
    required String newName,
  }) {
    return _clientFor(agent).renameFolder(path: path, newName: newName);
  }

  @override
  Future<void> deleteFolder(DeviceConfig agent, {required String path}) {
    return _clientFor(agent).deleteFolder(path: path);
  }

  @override
  Stream<String> watchBackgroundTasksChanged(DeviceConfig agent) {
    final client = _clientFor(agent);
    return client is BackgroundTaskSourceClient
        ? (client as BackgroundTaskSourceClient).watchBackgroundTasksChanged(agent)
        : const Stream<String>.empty();
  }

  @override
  Future<AgentBackgroundTaskList?> loadBackgroundTasks(
    DeviceConfig agent,
    String sessionId, {
    int limit = 10,
    String? cursor,
  }) {
    final client = _clientFor(agent);
    return client is BackgroundTaskSourceClient
        ? (client as BackgroundTaskSourceClient).loadBackgroundTasks(agent, sessionId, limit: limit, cursor: cursor)
        : Future.value(null);
  }

  @override
  Future<AgentBackgroundTaskOutput?> loadBackgroundTaskOutput(
    DeviceConfig agent, {
    required String sessionId,
    required String taskId,
  }) {
    final client = _clientFor(agent);
    return client is BackgroundTaskSourceClient
        ? (client as BackgroundTaskSourceClient).loadBackgroundTaskOutput(
            agent,
            sessionId: sessionId,
            taskId: taskId,
          )
        : Future.value(null);
  }

  @override
  Future<List<CanonicalEvent>> loadSessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) {
    return _clientFor(agent).loadSessionHistory(sessionId);
  }

  @override
  Future<List<CanonicalEvent>> openSessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) {
    return _clientFor(agent).openSessionHistory(sessionId);
  }

  @override
  Future<List<CanonicalEvent>> openAnchoredSessionHistory(
    DeviceConfig agent,
    String sessionId,
    String anchorEventId,
  ) {
    return _clientFor(agent).openAnchoredSessionHistory(
      sessionId,
      anchorEventId,
    );
  }

  @override
  Future<void> reportConversationOpened(
    DeviceConfig agent,
    String sessionId,
  ) {
    return _clientFor(agent).reportConversationOpened(sessionId);
  }

  @override
  Future<void> reportNotificationDeviceUsed(
    DeviceConfig agent, {
    bool announceOnly = false,
  }) async {
    _clientFor(agent).reportNotificationDeviceUsed(announceOnly: announceOnly);
  }

  @override
  Future<void> reportNotificationVisibilityAnswer(
    DeviceConfig agent, {
    required String queryId,
    required String sessionId,
    String? requestId,
    required String kind,
    String? eventId,
    required bool seen,
  }) async {
    _clientFor(agent).reportNotificationVisibilityAnswer(
      queryId: queryId,
      sessionId: sessionId,
      requestId: requestId,
      kind: kind,
      eventId: eventId,
      seen: seen,
    );
  }

  @override
  Future<void> reportNotificationItemSeen(
    DeviceConfig agent, {
    required String sessionId,
    required String requestId,
    required String kind,
    required String eventId,
    required bool seen,
  }) async {
    _clientFor(agent).reportNotificationItemSeen(
      sessionId: sessionId,
      requestId: requestId,
      kind: kind,
      eventId: eventId,
      seen: seen,
    );
  }

  @override
  Future<void> querySessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) {
    return _clientFor(agent).querySessionHistory(sessionId);
  }

  @override
  Future<List<CanonicalEvent>> loadOlderSessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) {
    return _clientFor(agent).loadOlderSessionHistory(sessionId);
  }

  @override
  Future<List<CanonicalEvent>> loadAnchoredSessionHistory(
    DeviceConfig agent,
    String sessionId,
    String anchorEventId,
  ) {
    return _clientFor(agent).loadAnchoredSessionHistory(
      sessionId,
      anchorEventId,
    );
  }

  @override
  Future<List<CanonicalEvent>> loadNewerSessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) {
    return _clientFor(agent).loadNewerSessionHistory(sessionId);
  }

  @override
  bool historyHasMore(DeviceConfig agent) => _clientFor(agent).historyHasMore;

  @override
  bool historyHasNewer(DeviceConfig agent) => _clientFor(agent).historyHasNewer;

  @override
  Future<void> updateSessionTitle(
    DeviceConfig agent,
    String sessionId,
    String title,
  ) {
    return _clientFor(agent).updateSessionTitle(sessionId, title);
  }

  @override
  Future<void> deleteSession(DeviceConfig agent, String sessionId) {
    return _clientFor(agent).deleteSession(sessionId);
  }

  @override
  Future<void> respondToSuspendedRequest(
    DeviceConfig agent,
    DeviceSuspendedRequest request,
    SuspendedRequestResponse response,
  ) {
    return _clientFor(agent).respondToSuspendedRequest(request, response);
  }

  @override
  Future<WorkspacePolicy> getWorkspacePolicy(
    DeviceConfig agent,
    String workspacePath,
  ) {
    return _clientFor(agent).getWorkspacePolicy(workspacePath);
  }

  @override
  Future<WorkspacePolicy> setWorkspacePermissionMode(
    DeviceConfig agent, {
    required String workspaceId,
    required String workspacePath,
    required WorkspacePermissionMode mode,
    String? sessionId,
  }) {
    return _clientFor(agent).setWorkspacePermissionMode(
      workspaceId: workspaceId,
      workspacePath: workspacePath,
      mode: mode,
      sessionId: sessionId,
    );
  }

  @override
  Stream<WorkspacePolicy> watchWorkspacePolicy(
    DeviceConfig agent,
    String workspaceId,
  ) {
    return _clientFor(agent).watchWorkspacePolicy(workspaceId);
  }

  ConversationClient _clientFor(DeviceConfig agent) {
    return _clientRegistry.getOrCreateConversationClientForAgent(agent);
  }
}
