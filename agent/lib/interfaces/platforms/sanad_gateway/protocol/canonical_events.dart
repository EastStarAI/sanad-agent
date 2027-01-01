import 'dart:convert';
import 'dart:typed_data';

import '../../../../core/models/view_image_media_metadata.dart';
export '../../../../core/models/view_image_media_metadata.dart'
    show CanonicalMediaAvailability;

import '../../../../core/models/message.dart';
import '../../../../core/models/persisted_tool_media.dart';
import '../../../../core/models/tool_execution_result.dart';
import '../../../../evolution/media/tool_result_media_store.dart';
import '../../../models/delivery/models.dart';
import '../../../models/device_control.dart';
import '../../../models/remote_cli.dart';

final class CanonicalViewImageMedia extends ViewImageMediaMetadata {
  const CanonicalViewImageMedia({
    required super.mediaId,
    required super.safeName,
    required super.mimeType,
    required super.width,
    required super.height,
    required super.availability,
    this.bytes,
  });

  /// Agent-internal retrieval bytes. Inherited serialization is byte-free.
  final Uint8List? bytes;
}

final class ViewImageMediaProjection {
  static CanonicalViewImageMedia? project({
    required String sessionId,
    required String? toolName,
    required String? toolCallId,
    required ToolExecutionResult? result,
    List<PersistedToolImageMedia> persisted = const [],
  }) {
    final metadata = ViewImageMediaMetadata.project(
      sessionId: sessionId,
      toolName: toolName,
      toolCallId: toolCallId,
      result: result,
      persisted: persisted,
    );
    if (metadata == null) return null;
    final image = result!.blocks.whereType<ToolImageBlock>().firstOrNull;
    return CanonicalViewImageMedia(
      mediaId: metadata.mediaId,
      safeName: metadata.safeName,
      mimeType: metadata.mimeType,
      width: metadata.width,
      height: metadata.height,
      availability: metadata.availability,
      bytes: image == null
          ? null
          : Uint8List.fromList(base64.decode(image.dataBase64)),
    );
  }

  /// Resolves one published media identity against durable history.
  ///
  /// Identity comes from the message's own bytes while the image is inline, and
  /// from its binary-free durable reference after pruning. The reference is
  /// authoritative even when the originating tool-call pairing is no longer in
  /// the provided history. Both the local authenticated route and the hosted
  /// relay use this single resolver, so an authorized conversation sees the same
  /// bytes on either transport.
  static Future<CanonicalViewImageMedia?> resolve({
    required String sessionId,
    required String mediaId,
    required List<Message> messages,
    ToolResultMediaStore? mediaStore,
  }) async {
    final toolNames = <String, String>{};
    for (final message in messages) {
      for (final call in message.toolCalls ?? const []) {
        toolNames[call.id] = call.name;
      }
      if (message.role != MessageRole.tool) continue;
      final callId =
          message.toolCallId ?? message.metadata?['tool_call_id']?.toString();
      final persisted = PersistedToolImageMedia.readFromMetadata(
        message.metadata,
      );
      PersistedToolImageMedia? ref;
      for (final media in persisted) {
        if (media.mediaId == mediaId) ref = media;
      }
      final projection = project(
        sessionId: sessionId,
        toolName: callId != null ? toolNames[callId] : null,
        toolCallId: callId,
        result: message.toolResult,
        persisted: persisted,
      );
      if (projection?.mediaId != mediaId && ref == null) continue;
      if (projection?.bytes != null) return projection;
      if (ref == null) return projection;
      final store = mediaStore;
      if (store == null) return projection;
      final bytes = await store.readVerified(sessionId: sessionId, media: ref);
      if (bytes == null) return projection;
      return CanonicalViewImageMedia(
        mediaId: ref.mediaId,
        safeName: ViewImageMediaMetadata.safeNameFor(ref.mimeType),
        mimeType: ref.mimeType,
        width: ref.width,
        height: ref.height,
        availability: CanonicalMediaAvailability.available,
        bytes: bytes,
      );
    }
    return null;
  }
}

typedef ViewImageMediaHistoryLoader = List<Message> Function(String sessionId);

/// Represents a standard event in the Sanad Unified Protocol.
class CanonicalEvent {
  final String type;
  final Map<String, dynamic> payload;
  final String? sessionId;
  final String? runId;

  /// Phase 27 — canonical event id, preserved across all local/cloud copies.
  final String? eventId;

  /// Phase 27 — declarative delivery policy authored by the runtime.
  final DeliveryPolicy? delivery;

  CanonicalEvent({
    required this.type,
    required this.payload,
    this.sessionId,
    this.runId,
    this.eventId,
    this.delivery,
  });

  Map<String, dynamic> toJson() => {
    'type': type,
    'payload': payload,
    if (sessionId != null) 'session_id': sessionId,
    if (runId != null) 'run_id': runId,
    if (eventId != null) 'event_id': eventId,
    if (delivery != null) 'delivery': delivery!.toJson(),
  };

  factory CanonicalEvent.fromJson(Map<String, dynamic> json) {
    return CanonicalEvent(
      type: json['type'] as String,
      payload: json['payload'] as Map<String, dynamic>,
      sessionId: json['session_id'] as String?,
      runId: json['run_id'] as String?,
      eventId: json['event_id']?.toString(),
      delivery: json['delivery'] is Map<String, dynamic>
          ? DeliveryPolicy.fromJson(json['delivery'] as Map<String, dynamic>)
          : null,
    );
  }
}

/// Standard event types for Sanad Gateway
class CanonicalEventTypes {
  static const String thought = 'thought';
  static const String thoughtStream = 'thought_stream';
  static const String reasoningStream = 'reasoning_stream';
  static const String reasoning = 'reasoning';
  static const String toolCall = 'tool_call';
  static const String finalAnswer = 'final_answer';

  /// Additive display-only terminal failure row/event (Plan 460a).
  static const String failedTurn = 'failed_turn';

  static const String getSessionHistory = 'get_session_history';
  static const String sessionHistory = 'session_history';

  /// Bounded whole-session status projection for polling observers. It never
  /// loads a history page, projects rows, or embeds messages.
  static const String getSessionStatus = 'get_session_status';
  static const String sessionStatus = 'session_status';

  /// Task 175 — narrow read of the in-flight stream projection. It never
  /// paginates, projects rows, or rebuilds history: it answers with the one
  /// running assistant stream (or an explicit `absent`) so a consumer that lost
  /// or misordered deltas can adopt authoritative text without a full reload.
  static const String sessionStreamState = 'session.stream_state';
  static const String sessionStreamStateResult = 'session.stream_state_result';
  static const String getSessions = 'get_sessions';
  static const String sessionsList = 'sessions_list';
  static const String searchSessions = 'search_sessions';
  static const String sessionSearchResults = 'session_search_results';
  static const String updateSessionTitle = 'update_session_title';
  static const String setSessionPermissionMode = 'set_session_permission_mode';
  static const String sessionUpdated = 'session_updated';
  static const String deleteSession = 'delete_session';
  static const String sessionDeleted = 'session_deleted';

  static const String updateSessionPreferences = 'update_session_preferences';
  static const String sessionPreferencesUpdated = 'session_preferences_updated';
  static const String listWorkspaces = 'list_workspaces';
  static const String workspacesList = 'workspaces_list';
  static const String createWorkspace = 'create_workspace';
  static const String workspaceCreated = 'workspace_created';
  static const String renameWorkspace = 'workspace.rename';
  static const String workspaceRenamed = 'workspace.renamed';
  static const String removeWorkspace = 'workspace.remove';
  static const String workspaceRemoved = 'workspace.removed';
  static const String relocateWorkspace = 'workspace.relocate';
  static const String workspaceRelocated = 'workspace.relocated';
  static const String relocateWorkspacePreview = 'workspace.relocate.preview';
  static const String browseWorkspaceTree = 'browse_workspace_tree';
  static const String workspaceTree = 'workspace_tree';

  /// Owner-only bounded read of one workspace file. The reply is
  /// [workspaceFileContent] or a typed error; it never enters model history.
  static const String readWorkspaceFile = 'read_workspace_file';
  static const String workspaceFileContent = 'workspace_file_content';
  static const String listMcpServers = 'list_mcp_servers';
  static const String mcpServersList = 'mcp_servers_list';
  static const String saveMcpServer = 'save_mcp_server';
  static const String mcpServerSaved = 'mcp_server_saved';
  static const String mcpServerSavePreview = 'mcp.server.save.preview';
  static const String deleteMcpServer = 'delete_mcp_server';
  static const String mcpServerDeleted = 'mcp_server_deleted';
  static const String mcpServerDeletePreview = 'mcp.server.delete.preview';
  static const String replaceMcpConfig = 'replace_mcp_config';
  static const String mcpConfigReplaced = 'mcp_config_replaced';
  static const String inspectMcpServer = 'inspect_mcp_server';
  static const String mcpServerInspected = 'mcp_server_inspected';
  static const String mcpServerInspectPreview = 'mcp.server.inspect.preview';
  static const String previewMcpImport = 'preview_mcp_import';
  static const String mcpImportPreviewed = 'mcp_import_previewed';
  static const String exportMcpServers = 'export_mcp_servers';
  static const String mcpServersExported = 'mcp_servers_exported';
  static const String readAdvancedMcpServer = 'read_advanced_mcp_server';
  static const String mcpAdvancedRead = 'mcp_advanced_read';
  static const String previewAdvancedMcpServer = 'preview_advanced_mcp_server';
  static const String mcpAdvancedPreviewed = 'mcp_advanced_previewed';
  static const String saveAdvancedMcpServer = 'save_advanced_mcp_server';
  static const String mcpAdvancedSaved = 'mcp_advanced_saved';
  static const String startMcpOAuth = 'start_mcp_oauth';
  static const String mcpOAuthStarted = 'mcp_oauth_started';
  static const String getMcpOAuthStatus = 'get_mcp_oauth_status';
  static const String mcpOAuthStatus = 'mcp_oauth_status';
  static const String cancelMcpOAuth = 'cancel_mcp_oauth';
  static const String mcpOAuthCancelled = 'mcp_oauth_cancelled';
  static const String completeMcpOAuth = 'complete_mcp_oauth';
  static const String mcpOAuthCompleted = 'mcp_oauth_completed';
  static const String mcpOAuthCompletePreview = 'mcp.oauth.complete.preview';
  static const String listConnectorCatalog = 'list_connector_catalog';
  static const String connectorCatalogList = 'connector_catalog_list';
  static const String connectConnector = 'connect_connector';
  static const String connectorConnected = 'connector_connected';
  static const String revokeConnectorAuthorization =
      'revoke_connector_authorization';
  static const String connectorAuthorizationRevoked =
      'connector_authorization_revoked';
  static const String connectorAuthorizationRevokePreview =
      'connector.authorization.revoke.preview';
  static const String searchSlashCommands = 'search_slash_commands';
  static const String slashCommandsList = 'slash_commands_list';
  static const String listSkills = 'list_skills';
  static const String skillsList = 'skills_list';
  static const String toolPermissionRequest = 'tool_permission_request';
  static const String toolPermissionResponse = 'tool_permission_response';
  static const String toolPermissionResolved = 'tool_permission_resolved';

  /// Additive evidence that an allowed tool call really began running (after
  /// its permission gate, or with no ask). An older Client ignores it.
  static const String toolExecutionStarted = 'tool_execution_started';
  static const String platformToolCall = 'platform_tool_call';
  static const String platformToolResult = 'platform_tool_result';

  // ── Plan 252: background tools ──────────────────────────────────────────
  /// Asks the Agent to move one still-running tool call to the background.
  static const String toolBackgroundRequest = 'tool_background_request';

  /// Asks the Agent to cancel exactly one live tool call, foreground or
  /// background.
  static const String toolCancelRequest = 'tool_cancel_request';

  /// The second appearance of one background call: the machine-origin entry
  /// that a finished task writes to history, published live with the same
  /// identity. A reader that does not know it ignores the event, so an older
  /// Client never renders it as a user bubble.
  static const String backgroundResult = 'background_result';

  /// Output of a user-configured hook, saved once in the conversation and
  /// published live with the same durable identity. A reader that does not
  /// know it ignores the event, so an older Client still opens the
  /// conversation.
  static const String hookOutput = 'hook_output';

  // ── Task 927: the Client's background task source ───────────────────────
  /// Asks for one session's live background tasks and a page of its finished
  /// ones.
  static const String getBackgroundTasks = 'get_background_tasks';

  /// The correlated answer of [getBackgroundTasks].
  static const String backgroundTasksList = 'background_tasks_list';

  /// Asks for the output of one background task.
  static const String getBackgroundTaskOutput = 'get_background_task_output';

  /// The correlated answer of [getBackgroundTaskOutput].
  static const String backgroundTaskOutput = 'background_task_output';

  /// Counts only; old Clients must not apply it as a session update.
  static const String backgroundTasksChanged =
      'session.background_tasks_changed';

  // ── Plan 174: Agent-owned notification delivery ────────────────────────
  /// One dispatch step of the notification policy, addressed to one target.
  static const String notificationDispatch = 'notification.dispatch';

  /// Withdrawal of a notification the account may already show.
  static const String notificationWithdraw = 'notification.withdraw';

  /// Client -> Agent additive reports driving `notification_policy.md`.
  static const String notificationDeviceUsed = 'notification.device_used';
  static const String notificationItemSeen = 'notification.item_seen';

  /// Agent -> Client coarse handoff signal: another Client instance reported
  /// last-used, so the receiver resets its passive interaction throttle.
  static const String notificationLastUsed = 'notification.last_used';

  /// Agent -> Client silent visibility question asked before the first alert.
  static const String notificationVisibilityCheck =
      'notification.visibility_check';

  /// Client -> Agent answer to [notificationVisibilityCheck].
  static const String notificationVisibilityAnswer =
      'notification.visibility_answer';

  /// A visible conversation tells the Agent to cancel its result escalation
  /// timer and withdraw its result notification.

  // ── Provider Runtime (Plan 19) ────────────────────────────────────────
  static const String providerSetupStatus = 'provider.setup_status';
  static const String providerRuntimeCheck = 'provider.runtime_check';
  static const String providerList = 'provider.list';
  static const String providerListConfigured = 'provider.list_configured';
  static const String providerSaveApiKey = 'provider.save_api_key';
  static const String providerSaveCustomEndpoint =
      'provider.save_custom_endpoint';
  static const String providerRemove = 'provider.remove';
  static const String providerAuthStart = 'provider.auth.start';
  static const String providerAuthPoll = 'provider.auth.poll';
  static const String providerAuthSubmit = 'provider.auth.submit';
  static const String providerAuthCancel = 'provider.auth.cancel';
  static const String providerAuthStatus = 'provider.auth.status';

  static const String providerListResult = 'provider.list_result';
  static const String providerListConfiguredResult =
      'provider.list_configured_result';
  static const String providerSaved = 'provider_saved';
  static const String providerRemoved = 'provider_removed';
  static const String providerAuthStarted = 'provider_auth_started';
  static const String providerAuthPolled = 'provider_auth_polled';
  static const String providerAuthCancelled = 'provider_auth_cancelled';
  static const String providerAuthStatusResult = 'provider_auth_status_result';
  static const String providerReadinessResult = 'provider_readiness_result';

  static const String modelOptions = 'model.options';
  static const String modelRecommendedDefault = 'model.recommended_default';
  static const String modelSetDefault = 'model.set_default';
  static const String modelOptionsResult = 'model_options_result';
  static const String modelRecommendedDefaultResult =
      'model_recommended_default_result';
  static const String modelSetDefaultResult = 'model_set_default_result';

  // ── Plan 24: live provider/model switching ────────────────────────────
  static const String capabilitiesChanged = 'capabilities_changed';
  static const String modelSwitched = 'model_switched';
  static const String providerConfiguredOptions = 'provider.configured_options';
  static const String providerConfiguredOptionsResult =
      'provider_configured_options_result';
  // ── Computer Use (OS UI Automation) ──────────────────────────────────
  static const String systemCheckComputerUsePermissions =
      'system.check_computer_use_permissions';
  static const String systemRequestComputerUsePermissions =
      'system.request_computer_use_permissions';
  static const String systemToggleComputerUse = 'system.toggle_computer_use';

  static const String systemCheckComputerUsePermissionsResult =
      'system_check_computer_use_permissions_result';
  static const String systemRequestComputerUsePermissionsResult =
      'system_request_computer_use_permissions_result';
  static const String systemToggleComputerUseResult =
      'system_toggle_computer_use_result';

  // ── Device runtime settings ───────────────────────────────────────────
  static const String deviceSettingsGet = 'device.settings.get';
  static const String deviceSettingsUpdate = 'device.settings.update';
  static const String deviceSettingsSnapshot = 'device.settings.snapshot';
  static const String deviceSettingsUpdated = 'device.settings.updated';

  // ── Appearance Protocol ────────────────────────────────────────────────
  static const String getAppearance = 'get_appearance';
  static const String updateAppearance = 'update_appearance';
  static const String appearanceSnapshot = 'appearance_snapshot';
  static const String appearanceUpdated = 'appearance_updated';

  // ── Plan 25: workspace policy relocation ──────────────────────────────
  static const String workspaceGetPolicy = 'workspace.get_policy';
  static const String workspaceSetPermissionMode =
      'workspace.set_permission_mode';
  static const String workspacePolicyChanged = 'workspace.policy_changed';

  // ── Plan 546f: workspace tool groups ──────────────────────────────────
  static const String toolsGroups = 'tools.groups';
  static const String toolsSetGroup = 'tools.set_group';
  static const String toolsGroupsResult = 'tools_groups_result';
  static const String toolsSetGroupResult = 'tools_set_group_result';

  // ── Folder Operations ─────────────────────────────────────────────────
  static const String createFolder = 'workspace.create_folder';
  static const String folderCreated = 'workspace.folder_created';
  static const String renameFolder = 'workspace.rename_folder';
  static const String folderRenamed = 'workspace.folder_renamed';
  static const String deleteFolder = 'workspace.delete_folder';
  static const String folderDeleted = 'workspace.folder_deleted';
  static const String deleteFolderPreview = 'workspace.delete_folder.preview';

  // ── Plan 29: Multi-account & Model cache ────────────────────────────────
  static const String providerTemplatesList = 'provider.templates.list';
  static const String providerTemplatesResult = 'provider.templates.result';
  static const String providerInstancesList = 'provider.instances.list';
  static const String providerInstancesResult = 'provider.instances.result';
  static const String providerInstanceCreate = 'provider.instance.create';
  static const String providerInstanceCreated = 'provider.instance.created';
  static const String providerInstanceUpdate = 'provider.instance.update';
  static const String providerInstanceUpdated = 'provider.instance.updated';
  static const String providerInstanceRename = 'provider.instance.rename';
  static const String providerInstanceRenamed = 'provider.instance.renamed';
  static const String providerInstanceRemove = 'provider.instance.remove';
  static const String providerInstanceRemoved = 'provider.instance.removed';
  static const String providerInstanceSetDefault =
      'provider.instance.set_default';
  static const String providerInstanceDefaultChanged =
      'provider.instance.default_changed';
  static const String providerAbilitySet = 'provider.ability.set';
  static const String providerAbilityResult = 'provider.ability.result';
  static const String providerInstanceTest = 'provider.instance.test';
  static const String providerInstanceTestResult =
      'provider.instance.test_result';
  static const String providerCredentialUpdate = 'provider.credential.update';
  static const String providerCredentialUpdated = 'provider.credential.updated';
  static const String providerAuthReconnect = 'provider.auth.reconnect';
  static const String providerAuthDisconnect = 'provider.auth.disconnect';
  static const String modelSnapshot = 'model.snapshot';
  static const String modelSnapshotResult = 'model.snapshot_result';
  static const String modelRefresh = 'model.refresh';
  static const String modelCacheUpdated = 'model.cache_updated';
  static const String modelRecentList = 'model.recent.list';
  static const String modelRecentResult = 'model.recent.recent_result';
  static const String modelRecentRecord = 'model.recent.record';
  static const String modelRecentRecorded = 'model.recent.recent_recorded';
  static const String providerInstancesChanged = 'provider_instances_changed';

  // ── Plan 30: Runtime Recovery & Rate Limits ─────────────────────────────
  static const String sessionRuntimeNotice = 'session.runtime_notice';
  static const String sessionRuntimeNoticeCleared =
      'session.runtime_notice_cleared';
  static const String sessionExecutionStateChanged =
      'session.execution_state_changed';
  static const String sessionRuntimeRetry = 'session.runtime_retry';
  static const String sessionRuntimeStop = 'session.runtime_stop';
  static const String sessionRuntimeContinueWithProvider =
      'session.runtime_continue_with_provider';
  static const String sessionMessageClassified = 'session.message_classified';
  static const String sessionPendingSteerChanged =
      'session.pending_steer_changed';
  static const String sessionPendingSteerCancel =
      'session.pending_steer_cancel';
  static const String sessionPendingSteerCancelResult =
      'session.pending_steer_cancel_result';
  // Plan 566: atomic send-now promotion of pending steers.
  static const String sessionPendingSteerSendNow =
      'session.pending_steer_send_now';
  static const String sessionPendingSteerSendNowResult =
      'session.pending_steer_send_now_result';
  static const String sessionQueuedMessageDelete =
      'session.queued_message_delete';
  static const String sessionQueuedMessageDeleteResult =
      'session.queued_message_delete_result';
  static const String sessionStopDraftRecovery = 'session.stop_draft_recovery';
  static const String sessionStopRecoveryAck = 'session.stop_recovery_ack';
  static const String sessionStopRecoveryClaim = 'session.stop_recovery_claim';

  // ── Task 49: historical turn edit/retry ────────────────────────────────
  static const String sessionTurnReplay = 'session.turn_replay';
  static const String sessionTurnReplayResult = 'session.turn_replay_result';

  // ── Plan 53: Context compaction lifecycle ───────────────────────────────
  static const String contextCompactionStarted = 'context_compaction.started';
  static const String contextCompactionCompleted =
      'context_compaction.completed';
  static const String contextCompactionFailed = 'context_compaction.failed';
  static const String sessionCompact = 'session.compact';
  static const String sessionCompactResult = 'session.compact_result';

  // ── Task 52: materialized conversation fork ────────────────────────────
  static const String sessionFork = 'session.fork';
  static const String sessionForkResult = 'session.fork_result';
  static const String sessionForked = 'session.forked';

  // ── Task 55: Provider account usage limits ─────────────────────────────
  static const String providerUsageGet = 'provider.usage.get';
  static const String providerUsageResult = 'provider.usage.result';
  static const String providerUsageReset = 'provider.usage.reset';
  static const String providerUsageResetResult = 'provider.usage.reset_result';
  static const String providerUsageSupport = 'provider.usage.support';
  static const String providerUsageSupportResult =
      'provider.usage.support_result';
  // Task 662: CLI explicit usage read (bounded live attempt + last-good cache).
  static const String providerUsageRead = 'provider.usage.read';
  static const String providerUsageReadResult = 'provider.usage.read_result';

  // ── Task 82: remote device control ────────────────────────────────────
  static const String deviceUpdateCheck = DeviceControlCommands.updateCheck;
  static const String deviceUpdateCheckResult =
      DeviceControlCommands.updateCheckResult;
  static const String deviceUpdateApply = DeviceControlCommands.updateApply;
  static const String deviceUpdateApplyAccepted =
      DeviceControlCommands.updateApplyAccepted;
  static const String deviceUpdateProgress =
      DeviceControlCommands.updateProgress;
  static const String deviceUpdateResult = DeviceControlCommands.updateResult;
  static const String deviceRuntimeRestart =
      DeviceControlCommands.runtimeRestart;
  static const String deviceRuntimeRestartAccepted =
      DeviceControlCommands.runtimeRestartAccepted;

  // ── Plan 102: Remote CLI Relay ──────────────────────────────────────
  static const String deviceCliExecute = RemoteCliCommands.execute;
  static const String deviceCliCancel = RemoteCliCommands.cancel;
  static const String deviceCliStdout = RemoteCliCommands.stdout;
  static const String deviceCliStderr = RemoteCliCommands.stderr;
  static const String deviceCliEvent = RemoteCliCommands.event;
  static const String deviceCliResult = RemoteCliCommands.result;

  // ── Task 140: User Secrets Protocol ──────────────────────────────────
  static const String secretsList = 'secrets.list';
  static const String secretsListResult = 'secrets.list_result';
  static const String secretSet = 'secret.set';
  static const String secretSaved = 'secret.saved';
  static const String secretDelete = 'secret.delete';
  static const String secretDeleted = 'secret.deleted';
  static const String secretsChanged = 'secrets.changed';

  // ── Task 139: Schedule Control Protocol ──────────────────────────────
  static const String scheduleList = 'schedule.list';
  static const String scheduleListResult = 'schedule.list_result';
  static const String schedulePreview = 'schedule.preview';
  static const String schedulePreviewResult = 'schedule.preview_result';
  static const String scheduleCreate = 'schedule.create';
  static const String scheduleCreated = 'schedule.created';
  static const String scheduleUpdate = 'schedule.update';
  static const String scheduleUpdated = 'schedule.updated';
  static const String schedulePause = 'schedule.pause';
  static const String scheduleResume = 'schedule.resume';
  static const String scheduleRunNow = 'schedule.run_now';
  static const String scheduleRunAccepted = 'schedule.run_accepted';
  static const String scheduleDelete = 'schedule.delete';
  static const String scheduleDeleted = 'schedule.deleted';
  static const String scheduleRuns = 'schedule.runs';
  static const String scheduleRunsResult = 'schedule.runs_result';
  static const String scheduleChanged = 'schedule.changed';
  static const String scheduleRunFailed = 'schedule.run_failed';

  // ── Task 1348: read aloud ────────────────────────────────────────────
  static const String readAloudSpeak = 'read_aloud.speak';
  static const String readAloudCancel = 'read_aloud.cancel';
  static const String readAloudState = 'read_aloud.state';
  static const String readAloudStateResult = 'read_aloud.state_result';
  static const String readAloudAudio = 'read_aloud.audio';
  static const String readAloudDone = 'read_aloud.done';
  static const String readAloudError = 'read_aloud.error';

  // ── Task 1384: read aloud voice list and choice ─────────────────────
  static const String readAloudOptions = 'read_aloud.options';
  static const String readAloudVoices = 'read_aloud.voices';
  static const String readAloudSelect = 'read_aloud.select';
  static const String readAloudOptionsResult = 'read_aloud.options_result';
  static const String readAloudVoicesResult = 'read_aloud.voices_result';
  static const String readAloudSelectResult = 'read_aloud.select_result';

  // ── Task 1398: read aloud voice sample ───────────────────────────────
  static const String readAloudSample = 'read_aloud.sample';

  // ── Task 1397: read aloud voice package install ──────────────────────
  static const String readAloudPackage = 'read_aloud.package';
  static const String readAloudPackageProgress = 'read_aloud.package_progress';
  static const String readAloudPackageStatus = 'read_aloud.package_status';
}

/// Additive `background` block carried on an existing tool event (Plan 252).
///
/// It says the call outlived its turn: [state] is the durable task status name,
/// [taskId] is the globally unique task id, and the two timestamps are
/// optional. The block sits inside the open tool payload, so an older reader
/// ignores the whole key: no event type, no terminal status and no field an
/// older reader resolves changes.
abstract final class BackgroundToolWire {
  static const String key = 'background';
  static const String state = 'state';
  static const String taskId = 'task_id';
  static const String movedAt = 'moved_at';
  static const String deadlineAt = 'deadline_at';

  /// The block shape, pinned by a spec test and documented in
  /// `docs/technical/communication_protocols.md`.
  static const Set<String> requiredKeys = {state, taskId};
  static const Set<String> optionalKeys = {movedAt, deadlineAt};
  static const Set<String> keys = {...requiredKeys, ...optionalKeys};
}

/// The additive Client-facing background task source (Task 927).
///
/// Its two reads answer from the durable task rows and the live registry, and
/// the same per-session counts ride `sessions_list` rows and the live
/// `session.background_tasks_changed` signal. An older peer omits
/// or ignores the capability member, the commands and the count field.
abstract final class BackgroundTaskSourceWire {
  /// Member of `background_tools_v1` advertising both reads and the counts.
  static const String capabilityMember = 'task_source';
  static const int capabilityVersion = 1;

  /// Per-session counts, `{running, awaiting}`. On a `sessions_list` row the
  /// field is omitted when both counts are zero; the live signal always
  /// carries both so ending the last task clears them.
  static const String summaryKey = 'background_tasks';
  static const String running = 'running';
  static const String awaiting = 'awaiting';

  /// The tool-call identities of awaiting tasks, so a Client can match a held
  /// waiting card whose history row is outside the loaded window. Additive:
  /// omitted when there is no awaiting task identity.
  static const String awaitingToolCallIds = 'awaiting_tool_call_ids';

  /// The list reply's two arrays, and the finished page's cursor pair.
  static const String liveKey = 'live';
  static const String finishedKey = 'finished';
  static const String hasMoreKey = 'has_more';
  static const String nextCursorKey = 'next_cursor';

  /// One item of either array.
  static const String taskId = 'task_id';
  static const String toolCallId = 'tool_call_id';
  static const String toolName = 'tool_name';
  static const String arguments = 'arguments';
  static const String state = 'state';
  static const String startedAt = 'started_at';
  static const String movedAt = 'moved_at';
  static const String finishedAt = 'finished_at';
  static const String runtimeMs = 'runtime_ms';

  /// The output reply: the bounded tail of the task's output.
  static const String output = 'output';
  static const String truncated = 'truncated';

  /// Required/optional item keys, pinned by a contract test.
  static const Set<String> requiredItemKeys = {
    taskId,
    toolCallId,
    toolName,
    arguments,
    state,
    startedAt,
  };
  static const Set<String> optionalItemKeys = {movedAt, finishedAt, runtimeMs};
}
