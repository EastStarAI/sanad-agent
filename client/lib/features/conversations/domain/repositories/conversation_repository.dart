import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/domain/models/device_processing_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/session_search.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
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
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_send_now_result.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';

/// The Agent's own background task source of one session (Task 927): the list,
/// one task's output and the live counts signal. A Client without it answers as
/// an older Agent does.
abstract interface class BackgroundTaskSourceClient {
  Stream<String> watchBackgroundTasksChanged(DeviceConfig agent);
  Future<AgentBackgroundTaskList?> loadBackgroundTasks(
    DeviceConfig agent,
    String sessionId, {
    int limit = 10,
    String? cursor,
  });
  Future<AgentBackgroundTaskOutput?> loadBackgroundTaskOutput(
    DeviceConfig agent, {
    required String sessionId,
    required String taskId,
  });
}

abstract interface class AttachmentSendClient {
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
  });
}

abstract interface class AttachmentSendRepository {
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
  });
}

abstract interface class AttachmentReplayClient {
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
  });
}

abstract interface class AttachmentReplayRepository {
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
  });
}

abstract class ConversationRepository {
  Stream<List<Session>> watchSessions(DeviceConfig agent);
  Stream<Session> watchSessionCreated(DeviceConfig agent);
  Stream<DeviceProcessingSnapshot> watchProcessing(DeviceConfig agent);
  Stream<List<CanonicalEvent>> watchMessages(DeviceConfig agent);
  Stream<List<CanonicalEvent>> watchQueuedMessages(DeviceConfig agent);
  Stream<DeviceSuspendedRequest?> watchPendingSuspension(DeviceConfig agent);
  Stream<RuntimeNotice?> watchRuntimeNotice(DeviceConfig agent);
  Stream<StopDraftRecovery> watchStopRecoveries(DeviceConfig agent);
  Stream<StopRecoveryHistorySnapshot> watchStopRecoveryHistory(DeviceConfig agent) =>
      const Stream<StopRecoveryHistorySnapshot>.empty();
  Stream<PendingSteerSendNowResult> watchPendingSteerSendNowResults(
    DeviceConfig agent,
  ) => const Stream<PendingSteerSendNowResult>.empty();
  Stream<Map<String, SessionAttentionState>> watchAttentionStates(
    DeviceConfig agent,
  ) => const Stream<Map<String, SessionAttentionState>>.empty();
  Stream<Map<String, SessionRouteSnapshot>> watchRouteSnapshots(
    DeviceConfig agent,
  ) => const Stream<Map<String, SessionRouteSnapshot>>.empty();

  /// Emits a session id whenever its Agent-reported background task counts
  /// change (the live counts signal, Task 927).
  Stream<String> watchBackgroundTasksChanged(DeviceConfig agent) => const Stream<String>.empty();

  List<CanonicalEvent> currentMessages(DeviceConfig agent);
  List<CanonicalEvent> currentQueuedMessages(DeviceConfig agent);
  bool isProcessing(DeviceConfig agent);
  bool isCurrentConversationProcessing(DeviceConfig agent);
  bool isSessionProcessing(DeviceConfig agent, String? sessionId);
  DeviceSuspendedRequest? currentPendingSuspendedRequest(DeviceConfig agent);
  RuntimeNotice? currentRuntimeNotice(DeviceConfig agent);
  Map<String, SessionAttentionState> currentAttentionStates(
    DeviceConfig agent,
  ) => const {};

  /// Drops loaded pending-ask snapshots so the next authoritative reply decides.
  void invalidatePendingSnapshots(DeviceConfig agent) {}

  Map<String, SessionRouteSnapshot> currentRouteSnapshots(DeviceConfig agent) => const {};

  void activateSession(DeviceConfig agent, String sessionId);
  void beginNewSession(DeviceConfig agent);
  Future<Session> createSession(
    DeviceConfig agent, {
    String? title,
    bool isTitlePlaceholder = false,
    String? workspaceId,
    String? providerId,
    String? model,
    String? thinkingMode,
  });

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
  });
  Future<void> steerMessage(
    DeviceConfig agent,
    String message, {
    required String requestId,
    required String sessionId,
  });
  Future<String?> deleteQueuedMessage(
    DeviceConfig agent, {
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  });
  Future<String?> cancelPendingSteer(
    DeviceConfig agent, {
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  });
  Future<String?> sendPendingSteerNow(
    DeviceConfig agent, {
    required String sessionId,
    required String messageId,
    required String requestId,
  });
  Future<String?> requestToolBackground(
    DeviceConfig agent, {
    required String sessionId,
    required String toolCallId,
  });
  Future<String?> cancelToolCall(
    DeviceConfig agent, {
    required String sessionId,
    required String toolCallId,
  });
  Future<String?> stop(
    DeviceConfig agent, {
    String? sessionId,
    String? requestId,
    String? recoveryOwnerToken,
  });
  Future<String?> claimStopRecovery(
    DeviceConfig agent, {
    required String sessionId,
    required String stopRequestId,
    String? commandRequestId,
  });
  Future<bool> acknowledgeStopRecovery(
    DeviceConfig agent, {
    required String sessionId,
    required String stopRequestId,
    String? claimantId,
    String? recoveryOwnerToken,
  });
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
  }) async => const TurnReplayResult(
    outcome: 'unsupported',
    safety: TurnReplaySafety.unknown,
    requiresConfirmation: false,
  );
  Future<void> compactSession(
    DeviceConfig agent, {
    required String sessionId,
  }) async {}

  Future<SessionForkResult> forkSession(
    DeviceConfig agent, {
    required String sessionId,
    required String targetMessageId,
    required String targetTurnId,
  }) async => const SessionForkResult(outcome: 'unsupported');
  Future<void> retryRuntimeNotice(
    DeviceConfig agent, {
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
    String? modelId,
  });
  Future<void> continueWithProvider(
    DeviceConfig agent, {
    required String sessionId,
    required String providerInstanceId,
    String? requestId,
    String? modelId,
  });
  Future<void> updateSessionPreferences(
    DeviceConfig agent, {
    required String sessionId,
    String? providerId,
    String? model,
    String? thinkingMode,
    bool? notificationsEnabled,
  });
  Future<SessionQueryResult> getSessions(
    DeviceConfig agent, {
    SessionQueryRequest? query,
  });
  Future<SessionSearchPage> searchSessions(
    DeviceConfig agent, {
    required String query,
    int limit = 20,
    String? cursor,
  }) => throw UnsupportedError('Conversation search is not supported.');
  Future<SessionQueryResult> refreshSessions(
    DeviceConfig agent, {
    SessionQueryRequest? query,
  });
  Future<List<DeviceWorkspace>> getWorkspaces(DeviceConfig agent);
  Future<List<SlashCommandEntry>> searchSlashCommands(
    DeviceConfig agent, {
    String? query,
    String? workspaceId,
  });
  Future<WorkspaceTreeSnapshot> browseWorkspaceTree(
    DeviceConfig agent, {
    String? workspaceId,
    String? path,
  });
  Future<WorkspaceFileContent> readWorkspaceFile(
    DeviceConfig agent,
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  });
  Future<DeviceWorkspace> createWorkspace(
    DeviceConfig agent, {
    String? path,
    String? name,
    String? description,
  });
  Future<DeviceWorkspace> renameWorkspace(
    DeviceConfig agent, {
    required String workspaceId,
    required String displayName,
  });
  Future<void> removeWorkspace(
    DeviceConfig agent, {
    required String workspaceId,
  });
  Future<DeviceWorkspace> relocateWorkspace(
    DeviceConfig agent, {
    required String workspaceId,
    required String newPath,
  });
  Future<void> createFolder(
    DeviceConfig agent, {
    required String parentPath,
    required String name,
  });
  Future<void> renameFolder(
    DeviceConfig agent, {
    required String path,
    required String newName,
  });
  Future<void> deleteFolder(DeviceConfig agent, {required String path});
  Future<List<CanonicalEvent>> loadSessionHistory(
    DeviceConfig agent,
    String sessionId,
  );

  /// Explicit foreground navigation through the one existing history request.
  Future<List<CanonicalEvent>> openSessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) => loadSessionHistory(agent, sessionId);

  /// Anchored explicit foreground navigation, carrying the same marker.
  Future<List<CanonicalEvent>> openAnchoredSessionHistory(
    DeviceConfig agent,
    String sessionId,
    String anchorEventId,
  ) => loadAnchoredSessionHistory(agent, sessionId, anchorEventId);

  /// No-read restore fallback for a conversation known to hold a pending
  /// result; the default is a no-op.
  Future<void> reportConversationOpened(
    DeviceConfig agent,
    String sessionId,
  ) async {}

  /// Additive notification policy report: the user used Sanad on this Client,
  /// or [announceOnly] refreshes the policy capability without claiming use.
  Future<void> reportNotificationDeviceUsed(
    DeviceConfig agent, {
    bool announceOnly = false,
  }) async {}

  /// Additive notification policy report: one item became seen or left.
  Future<void> reportNotificationVisibilityAnswer(
    DeviceConfig agent, {
    required String queryId,
    required String sessionId,
    String? requestId,
    required String kind,
    String? eventId,
    required bool seen,
  }) async {}

  Future<void> reportNotificationItemSeen(
    DeviceConfig agent, {
    required String sessionId,
    required String requestId,
    required String kind,
    required String eventId,
    required bool seen,
  }) async {}

  /// The Agent's own background task list for one session (Task 927); `null`
  /// on an Agent without `background_tools_v1.task_source` or a failed read.
  Future<AgentBackgroundTaskList?> loadBackgroundTasks(
    DeviceConfig agent,
    String sessionId, {
    int limit = 10,
    String? cursor,
  }) async => null;

  /// One task's partial output or delivered result; `null` when unsupported
  /// or failed.
  Future<AgentBackgroundTaskOutput?> loadBackgroundTaskOutput(
    DeviceConfig agent, {
    required String sessionId,
    required String taskId,
  }) async => null;

  Future<void> querySessionHistory(
    DeviceConfig agent,
    String sessionId,
  );

  Future<List<CanonicalEvent>> loadOlderSessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) => loadSessionHistory(agent, sessionId);

  Future<List<CanonicalEvent>> loadAnchoredSessionHistory(
    DeviceConfig agent,
    String sessionId,
    String anchorEventId,
  ) => loadSessionHistory(agent, sessionId);

  Future<List<CanonicalEvent>> loadNewerSessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) => loadSessionHistory(agent, sessionId);

  bool historyHasMore(DeviceConfig agent) => false;
  bool historyHasNewer(DeviceConfig agent) => false;
  Future<void> updateSessionTitle(
    DeviceConfig agent,
    String sessionId,
    String title,
  );
  Future<void> deleteSession(DeviceConfig agent, String sessionId);
  Future<void> respondToSuspendedRequest(
    DeviceConfig agent,
    DeviceSuspendedRequest request,
    SuspendedRequestResponse response,
  );
  Future<WorkspacePolicy> getWorkspacePolicy(
    DeviceConfig agent,
    String workspacePath,
  );
  Future<WorkspacePolicy> setWorkspacePermissionMode(
    DeviceConfig agent, {
    required String workspaceId,
    required String workspacePath,
    required WorkspacePermissionMode mode,
    String? sessionId,
  });
  Stream<WorkspacePolicy> watchWorkspacePolicy(
    DeviceConfig agent,
    String workspaceId,
  );
}
