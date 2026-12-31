import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/domain/models/device_processing_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/session_search.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_send_now_result.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';

abstract class ConversationClient {
  DeviceConfig get config;
  bool get isConnected;
  Stream<List<Session>> get sessions;
  Stream<Session> get sessionCreated;
  Stream<DeviceProcessingSnapshot> get processing;
  Stream<List<CanonicalEvent>> get messages;
  Stream<List<CanonicalEvent>> get queuedMessages;
  Stream<DeviceSuspendedRequest?> get pendingSuspendedRequest;
  Stream<RuntimeNotice?> get runtimeNotice;
  Stream<StopDraftRecovery> get stopRecoveries;
  Stream<StopRecoveryHistorySnapshot> get stopRecoveryHistory =>
      const Stream<StopRecoveryHistorySnapshot>.empty();
  Stream<PendingSteerSendNowResult> get pendingSteerSendNowResults =>
      const Stream<PendingSteerSendNowResult>.empty();
  Stream<Map<String, SessionAttentionState>> get attentionStates =>
      const Stream<Map<String, SessionAttentionState>>.empty();
  Stream<Map<String, SessionRouteSnapshot>> get routeSnapshots =>
      const Stream<Map<String, SessionRouteSnapshot>>.empty();

  List<CanonicalEvent> get currentMessages;
  List<CanonicalEvent> get currentQueuedMessages;
  bool get isProcessing;
  bool get isCurrentConversationProcessing;
  DeviceSuspendedRequest? get currentPendingSuspendedRequest;
  RuntimeNotice? get currentRuntimeNotice;
  Map<String, SessionAttentionState> get currentAttentionStates => const {};

  /// Drops loaded pending-ask snapshots so a stale snapshot never decides.
  void invalidatePendingSnapshots() {}

  Map<String, SessionRouteSnapshot> get currentRouteSnapshots => const {};

  bool isSessionProcessing(String? sessionId);
  void activateSession(String sessionId);
  void beginNewSession();
  Future<Session> createSession({
    String? title,
    bool isTitlePlaceholder = false,
    String? workspaceId,
    String? providerId,
    String? model,
    String? thinkingMode,
  });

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
  });
  Future<void> steerMessage(
    String message, {
    required String requestId,
    required String sessionId,
  });
  Future<String?> deleteQueuedMessage({
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  });
  Future<String?> cancelPendingSteer({
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  });
  Future<String?> sendPendingSteerNow({
    required String sessionId,
    required String messageId,
    required String requestId,
  });
  Future<String?> requestToolBackground({
    required String sessionId,
    required String toolCallId,
  });
  Future<String?> cancelToolCall({
    required String sessionId,
    required String toolCallId,
  });
  Future<String?> stop({
    String? sessionId,
    String? requestId,
    String? recoveryOwnerToken,
  });
  Future<String?> claimStopRecovery({
    required String sessionId,
    required String stopRequestId,
    String? commandRequestId,
  });
  Future<bool> acknowledgeStopRecovery({
    required String sessionId,
    required String stopRequestId,
    String? claimantId,
    String? recoveryOwnerToken,
  });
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
  }) async => const TurnReplayResult(
    outcome: 'unsupported',
    safety: TurnReplaySafety.unknown,
    requiresConfirmation: false,
  );
  Future<void> compactSession({
    required String sessionId,
  }) async {}

  Future<SessionForkResult> forkSession({
    required String sessionId,
    required String targetMessageId,
    required String targetTurnId,
  }) async => const SessionForkResult(outcome: 'unsupported');
  Future<void> retryRuntimeNotice({
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
    String? modelId,
  });
  Future<void> continueWithProvider({
    required String sessionId,
    required String providerInstanceId,
    String? requestId,
    String? modelId,
  });
  Future<void> updateSessionPreferences({
    required String sessionId,
    String? providerId,
    String? model,
    String? thinkingMode,
    bool? notificationsEnabled,
  });
  Future<SessionQueryResult> getSessions({SessionQueryRequest? query});
  Future<SessionSearchPage> searchSessions({
    required String query,
    int limit = 20,
    String? cursor,
  }) => throw UnsupportedError('Conversation search is not supported.');
  Future<SessionQueryResult> refreshSessions({SessionQueryRequest? query});
  Future<List<DeviceWorkspace>> getWorkspaces();
  Future<List<SlashCommandEntry>> searchSlashCommands({
    String? query,
    String? workspaceId,
  });
  Future<WorkspaceTreeSnapshot> browseWorkspaceTree({
    String? workspaceId,
    String? path,
  });
  Future<WorkspaceFileContent> readWorkspaceFile(
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  });
  Future<DeviceWorkspace> createWorkspace({
    String? path,
    String? name,
    String? description,
  });
  Future<DeviceWorkspace> renameWorkspace({
    required String workspaceId,
    required String displayName,
  });
  Future<void> removeWorkspace({required String workspaceId});
  Future<DeviceWorkspace> relocateWorkspace({
    required String workspaceId,
    required String newPath,
  });
  Future<void> createFolder({required String parentPath, required String name});
  Future<void> renameFolder({required String path, required String newName});
  Future<void> deleteFolder({required String path});
  Future<List<CanonicalEvent>> loadSessionHistory(String sessionId);

  /// Explicit foreground navigation: marks the existing history read so the
  /// Agent can withdraw pending results for this conversation. An older Agent
  /// ignores the optional field.
  Future<List<CanonicalEvent>> openSessionHistory(String sessionId) =>
      loadSessionHistory(sessionId);

  /// Anchored explicit foreground navigation, sharing the same optional field.
  Future<List<CanonicalEvent>> openAnchoredSessionHistory(
    String sessionId,
    String anchorEventId,
  ) => loadAnchoredSessionHistory(sessionId, anchorEventId);

  /// A no-read foreground restore of a conversation with a known pending
  /// result: the smallest history request, carrying only the open marker.
  Future<void> reportConversationOpened(String sessionId) async {}

  void reportNotificationDeviceUsed({bool announceOnly = false}) {}

  void reportNotificationItemSeen({
    required String sessionId,
    required String requestId,
    required String kind,
    required String eventId,
    required bool seen,
  }) {}

  void reportNotificationVisibilityAnswer({
    required String queryId,
    required String sessionId,
    String? requestId,
    required String kind,
    String? eventId,
    required bool seen,
  }) {}

  Future<void> querySessionHistory(String sessionId);

  Future<List<CanonicalEvent>> loadOlderSessionHistory(String sessionId) => loadSessionHistory(sessionId);

  Future<List<CanonicalEvent>> loadAnchoredSessionHistory(
    String sessionId,
    String anchorEventId,
  ) => loadSessionHistory(sessionId);

  Future<List<CanonicalEvent>> loadNewerSessionHistory(String sessionId) => loadSessionHistory(sessionId);

  bool get historyHasMore => false;

  String? get historyNextCursor => null;

  bool get historyHasNewer => false;

  String? get historyNextNewerCursor => null;
  Future<void> updateSessionTitle(String sessionId, String title);
  Future<void> deleteSession(String sessionId);
  Future<void> respondToSuspendedRequest(
    DeviceSuspendedRequest request,
    SuspendedRequestResponse response,
  );
  Future<WorkspacePolicy> getWorkspacePolicy(String workspacePath);

  /// Applies [mode] to the workspace policy of [workspacePath].
  ///
  /// When [sessionId] names the conversation the change was made in, the
  /// Agent also updates that session's own permission override, so a session
  /// started with `sanad run --allow-all-tools` really loses or gains its tool
  /// authority instead of only rendering a different label.
  Future<WorkspacePolicy> setWorkspacePermissionMode({
    required String workspaceId,
    required String workspacePath,
    required WorkspacePermissionMode mode,
    String? sessionId,
  });
  Stream<WorkspacePolicy> watchWorkspacePolicy(String workspaceId);
}

/// Optional capability exposed by a registry that announces when a managed
/// device client has been re-synchronized after the transport for that device
/// is proven ready (reconnect) or after the device re-announces Online.
abstract interface class ConversationResynchronizationSource {
  Stream<DeviceConfig> get resynchronizations;
}

/// Optional capability exposed by a conversation client that can report and
/// retry the resume/reconnect history refresh of its open conversation without
/// requesting the session list.
abstract interface class ConversationOpenHistoryRefreshClient {
  Future<void> awaitOpenHistoryRefresh(String sessionId);
  Future<void> retryOpenConversationHistoryRefresh(String sessionId);
}

/// Optional read-only capability exposed by a registry to inspect an existing
/// managed conversation client without creating one or mutating its config or
/// socket.
abstract interface class ConversationClientLookupSource {
  ConversationClient? existingConversationClientForAgentId(String agentId);
}

/// Optional capability exposed by a repository that can prove a device is
/// ready to answer a scoped section refresh right now.
abstract interface class ConversationDeviceReadinessSource {
  bool isDeviceReadyForRefresh(DeviceConfig agent);
}

/// Optional capability exposed by a repository that forwards the open
/// conversation's resume refresh to the matching device client.
abstract interface class ConversationOpenHistoryRefreshSource {
  Future<void> awaitOpenHistoryRefresh(DeviceConfig agent, String sessionId);
  Future<void> retryOpenConversationHistoryRefresh(DeviceConfig agent, String sessionId);
}

abstract class ConversationClientRegistry {
  ConversationClient getOrCreateConversationClientForAgent(DeviceConfig config);
}

abstract class ManagedConversationClientRegistry
    implements ConversationClientRegistry, ConversationResynchronizationSource {
  void retainClientsFor(List<DeviceConfig> agents);
  Future<void> resynchronizeAfterResume({required String agentId});
  void clear();
  void dispose();
}
