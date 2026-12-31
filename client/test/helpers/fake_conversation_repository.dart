import 'dart:async';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/conversations/domain/models/device_processing_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/session_search.dart';
import 'package:sanad_client/features/conversations/domain/models/session_workspace_scope.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_send_now_result.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';
import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';

class FakeConversationRepository
    implements
        ConversationRepository,
        AttachmentSendRepository,
        AttachmentReplayRepository,
        ConversationResynchronizationSource {
  bool transportReady = true;
  final Map<String, List<Session>> _sessionsByAgentId = {};
  final Map<String, List<CanonicalEvent>> _messagesByAgentId = {};
  final Map<String, List<CanonicalEvent>> _queuedMessagesByAgentId = {};
  final Map<String, DeviceProcessingSnapshot> _processingByAgentId = {};
  final Map<String, StreamController<List<Session>>> _sessionsControllers = {};
  final Map<String, StreamController<Session>> _sessionCreatedControllers = {};
  final Map<String, StreamController<DeviceProcessingSnapshot>> _processingControllers = {};
  final Map<String, StreamController<List<CanonicalEvent>>> _messagesControllers = {};
  final Map<String, StreamController<List<CanonicalEvent>>> _queuedMessagesControllers = {};
  final Map<String, StreamController<DeviceSuspendedRequest?>> _pendingSuspensionControllers = {};
  final Map<String, StreamController<RuntimeNotice?>> _runtimeNoticeControllers = {};
  final Map<String, DeviceSuspendedRequest?> _pendingSuspendedByAgentId = {};
  final Map<String, RuntimeNotice?> _runtimeNoticeByAgentId = {};
  final Map<String, Map<String, SessionAttentionState>> _attentionByAgentId = {};
  final Map<String, StreamController<Map<String, SessionAttentionState>>> _attentionControllers = {};
  final Map<String, Map<String, SessionRouteSnapshot>> _routesByAgentId = {};
  final Map<String, StreamController<Map<String, SessionRouteSnapshot>>> _routeControllers = {};
  final StreamController<StopDraftRecovery> _stopRecoveriesController = StreamController.broadcast();
  final StreamController<StopRecoveryHistorySnapshot> _stopRecoveryHistoryController =
      StreamController<StopRecoveryHistorySnapshot>.broadcast();
  final StreamController<PendingSteerSendNowResult> _pendingSteerSendNowResultsController =
      StreamController<PendingSteerSendNowResult>.broadcast();
  int acknowledgeStopRecoveryCalls = 0;
  bool acknowledgeStopRecoverySucceeds = true;
  Completer<void>? acknowledgeStopRecoveryGate;
  final List<Map<String, String?>> acknowledgedStopRecoveries = [];

  /// Agent background task source (Task 929): every list read records its
  /// session and cursor; the responses are what the test sets.
  final List<(String sessionId, String? cursor)> backgroundTaskListRequests = [];
  final Map<String, AgentBackgroundTaskOutput> backgroundTaskOutputs = {};
  AgentBackgroundTaskList? backgroundTaskListResponse;
  Map<String, AgentBackgroundTaskList> backgroundTaskListResponseByCursor = {};
  final StreamController<String> _backgroundTasksChangedController = StreamController.broadcast();
  final StreamController<DeviceConfig> _resynchronizationsController = StreamController.broadcast();

  void emitBackgroundTasksChanged(String sessionId) => _backgroundTasksChangedController.add(sessionId);

  @override
  Stream<DeviceConfig> get resynchronizations => _resynchronizationsController.stream;

  void emitResynchronized(DeviceConfig agent) => _resynchronizationsController.add(agent);

  void emitStopRecovery(StopDraftRecovery recovery) {
    _stopRecoveriesController.add(recovery);
  }

  void emitStopRecoveryHistory(String sessionId, {String? stopRequestId}) {
    _stopRecoveryHistoryController.add(
      StopRecoveryHistorySnapshot(
        sessionId: sessionId,
        stopRequestId: stopRequestId,
      ),
    );
  }

  void emitPendingSteerSendNowResult(PendingSteerSendNowResult result) {
    _pendingSteerSendNowResultsController.add(result);
  }

  final List<String> activatedSessionIds = [];
  final List<String> loadedHistorySessionIds = [];
  final List<String> openedHistorySessionIds = [];
  final List<String> reportedOpenedSessionIds = [];
  final List<String> reportedDeviceUsedAgentIds = [];
  final List<bool> reportedDeviceUsedAnnounceOnly = [];
  final List<({
    String agentId,
    String sessionId,
    String requestId,
    String kind,
    String eventId,
    bool seen,
  })> reportedSeenItems = [];
  final List<String> loadedOlderHistorySessionIds = [];
  final List<String> loadedNewerHistorySessionIds = [];
  final List<(String sessionId, String eventId)> loadedAnchorRequests = [];
  bool historyHasMoreValue = false;
  bool historyHasNewerValue = false;
  Future<List<CanonicalEvent>> Function(DeviceConfig agent, String sessionId)? loadOlderHistoryHandler;
  Future<List<CanonicalEvent>> Function(
    DeviceConfig agent,
    String sessionId,
    String anchorEventId,
  )?
  loadAnchoredHistoryHandler;
  final List<String> sentMessages = [];
  final List<Map<String, String?>> sentMessageRequests = [];
  final List<List<Map<String, dynamic>>> sentAttachmentRequests = [];
  bool failAttachmentAdmission = false;
  void Function(int fileIndex, double progress)? lastAttachmentUploadProgress;

  /// Awaited before attachment admission resolves, to order it against other
  /// client work in tests.
  Future<void> Function()? beforeAttachmentAdmission;

  /// Awaited before a created session is returned, so tests can interleave a
  /// user session switch while New-conversation creation is still pending.
  Future<void> Function()? beforeCreateSession;
  final List<Map<String, String?>> steerMessageRequests = [];
  final List<Map<String, String?>> cancelPendingSteerRequests = [];
  bool cancelPendingSteerDisconnected = false;
  Future<void> Function(Map<String, String?> request)? beforeCancelPendingSteer;
  final List<Map<String, String?>> deleteQueuedMessageRequests = [];
  bool deleteQueuedMessageDisconnected = false;
  Future<void> Function(Map<String, String?> request)? beforeDeleteQueuedMessage;
  Future<void> Function(DeviceConfig agent, String sessionId)? onLoadSessionHistory;
  final List<Map<String, String>> sendPendingSteerNowRequests = [];
  bool sendPendingSteerNowDisconnected = false;
  final List<Map<String, String>> requestToolBackgroundRequests = [];
  final List<Map<String, String>> cancelToolCallRequests = [];
  final List<String?> stoppedSessionIds = [];
  final List<Map<String, String?>> retriedRuntimeNotices = [];
  final List<Map<String, String?>> continuedRuntimeNotices = [];
  Future<void> Function()? compactSessionHandler;
  int compactSessionCalls = 0;
  final List<Map<String, dynamic>> updatedSessionPreferences = [];

  /// Held before an update answers, so a test can observe the optimistic move.
  Completer<void>? updateSessionPreferencesGate;

  /// Refuses the next update instead of recording success.
  Object? updateSessionPreferencesError;
  final List<Map<String, Object?>> createdSessionRequests = [];
  final List<DeviceWorkspace> workspaces = [];
  Future<SessionSearchPage> Function(
    DeviceConfig agent,
    String query,
    String? cursor,
  )?
  searchSessionsHandler;
  final List<Map<String, String?>> createdWorkspaces = [];
  final List<String> removedWorkspaceIds = [];
  final List<Map<String, String?>> slashCommandSearchRequests = [];
  final List<Map<String, String?>> browseWorkspaceTreeRequests = [];
  final List<Map<String, String?>> workspaceFileReadRequests = [];
  WorkspaceFileContent? workspaceFileReadResult;
  final List<Map<String, String>> folderMutations = [];
  final List<Map<String, dynamic>> permissionResponses = [];
  final List<Map<String, String>> relocateRequests = [];
  Future<DeviceWorkspace> Function(
    DeviceConfig agent,
    String workspaceId,
    String newPath,
  )?
  relocateWorkspaceHandler;
  List<SlashCommandEntry> slashCommandResults = const [];
  WorkspaceTreeSnapshot? workspaceTreeSnapshot;
  Future<SessionQueryResult> Function(DeviceConfig agent, SessionQueryRequest? query)? refreshSessionsHandler;

  /// Queries received by [refreshSessions], in arrival order. Section
  /// refreshes (first pages) are the only production caller, so this list is
  /// the per-section request log used by fetch-admission tests.
  final List<SessionQueryRequest?> refreshSessionQueries = [];

  /// Queries received by [getSessions], including the delegation from
  /// [refreshSessions], in arrival order. Every fetch a section refresh, a
  /// Load more, or the legacy default subscription issues appears here once.
  final List<SessionQueryRequest?> getSessionQueries = [];

  /// Awaited by [deleteSession] before the session leaves the fake inventory, so
  /// a test can hold the delete round-trip open or refuse it.
  Future<void> Function(DeviceConfig agent, String sessionId)? deleteSessionHandler;
  Future<List<DeviceWorkspace>> Function(DeviceConfig agent)? getWorkspacesHandler;
  Future<WorkspaceTreeSnapshot> Function({
    DeviceConfig? agent,
    String? workspaceId,
    String? path,
  })?
  browseWorkspaceTreeHandler;
  int beginNewSessionCalls = 0;
  int stopCalls = 0;
  bool currentConversationProcessing = false;
  TurnReplayResult replayResult = const TurnReplayResult(
    outcome: 'accepted',
    safety: TurnReplaySafety.safe,
    requiresConfirmation: false,
  );
  final List<TurnReplayResult> replayResults = [];
  final List<Map<String, Object?>> replayRequests = [];
  Object? replayWithAttachmentsException;
  SessionForkResult forkResult = const SessionForkResult(outcome: 'accepted');
  final List<Map<String, String>> forkRequests = [];

  void seedSessions(DeviceConfig agent, List<Session> sessions) {
    _sessionsByAgentId[agent.id] = List<Session>.from(sessions);
  }

  void setMessages(DeviceConfig agent, List<CanonicalEvent> messages) {
    _messagesByAgentId[agent.id] = List<CanonicalEvent>.from(messages);
    _messagesController(agent.id).add(currentMessages(agent));
  }

  void setProcessing(DeviceConfig agent, DeviceProcessingSnapshot snapshot) {
    _processingByAgentId[agent.id] = snapshot;
    _processingController(agent.id).add(snapshot);
  }

  @override
  Stream<List<Session>> watchSessions(DeviceConfig agent) async* {
    if (agent.isOnline && transportReady) {
      yield (await getSessions(agent)).sessions;
    }
    yield* _sessionsController(agent.id).stream;
  }

  @override
  Stream<Session> watchSessionCreated(DeviceConfig agent) => _sessionCreatedController(agent.id).stream;

  @override
  Stream<DeviceProcessingSnapshot> watchProcessing(DeviceConfig agent) => _processingController(agent.id).stream;

  @override
  Stream<List<CanonicalEvent>> watchMessages(DeviceConfig agent) => _messagesController(agent.id).stream;

  @override
  Stream<List<CanonicalEvent>> watchQueuedMessages(DeviceConfig agent) => _queuedMessagesController(agent.id).stream;

  @override
  Stream<DeviceSuspendedRequest?> watchPendingSuspension(DeviceConfig agent) =>
      _pendingSuspensionController(agent.id).stream;

  @override
  Stream<RuntimeNotice?> watchRuntimeNotice(DeviceConfig agent) => _runtimeNoticeController(agent.id).stream;

  @override
  Stream<StopDraftRecovery> watchStopRecoveries(DeviceConfig agent) => _stopRecoveriesController.stream;

  @override
  Stream<StopRecoveryHistorySnapshot> watchStopRecoveryHistory(DeviceConfig agent) =>
      _stopRecoveryHistoryController.stream;

  @override
  Stream<PendingSteerSendNowResult> watchPendingSteerSendNowResults(DeviceConfig agent) =>
      _pendingSteerSendNowResultsController.stream;

  @override
  Stream<Map<String, SessionAttentionState>> watchAttentionStates(
    DeviceConfig agent,
  ) async* {
    yield currentAttentionStates(agent);
    yield* _attentionController(agent.id).stream;
  }

  @override
  Stream<Map<String, SessionRouteSnapshot>> watchRouteSnapshots(
    DeviceConfig agent,
  ) async* {
    yield currentRouteSnapshots(agent);
    yield* _routeController(agent.id).stream;
  }

  @override
  List<CanonicalEvent> currentMessages(DeviceConfig agent) =>
      List.unmodifiable(_messagesByAgentId[agent.id] ?? const []);

  @override
  bool isProcessing(DeviceConfig agent) =>
      (_processingByAgentId[agent.id] ?? const DeviceProcessingSnapshot()).isProcessing;

  @override
  bool isCurrentConversationProcessing(DeviceConfig agent) => currentConversationProcessing;

  @override
  bool isSessionProcessing(DeviceConfig agent, String? sessionId) {
    return (_processingByAgentId[agent.id] ?? const DeviceProcessingSnapshot()).isSessionProcessing(sessionId);
  }

  @override
  DeviceSuspendedRequest? currentPendingSuspendedRequest(DeviceConfig agent) => _pendingSuspendedByAgentId[agent.id];

  @override
  RuntimeNotice? currentRuntimeNotice(DeviceConfig agent) => _runtimeNoticeByAgentId[agent.id];

  @override
  Map<String, SessionAttentionState> currentAttentionStates(
    DeviceConfig agent,
  ) => Map.unmodifiable(_attentionByAgentId[agent.id] ?? const {});

  @override
  void invalidatePendingSnapshots(DeviceConfig agent) {}

  void setAttentionStates(
    DeviceConfig agent,
    Map<String, SessionAttentionState> attention,
  ) {
    _attentionByAgentId[agent.id] = Map.of(attention);
    _attentionController(agent.id).add(currentAttentionStates(agent));
  }

  @override
  Map<String, SessionRouteSnapshot> currentRouteSnapshots(
    DeviceConfig agent,
  ) => Map.unmodifiable(_routesByAgentId[agent.id] ?? const {});

  void setRouteSnapshots(
    DeviceConfig agent,
    Map<String, SessionRouteSnapshot> routes,
  ) {
    _routesByAgentId[agent.id] = Map.of(routes);
    _routeController(agent.id).add(currentRouteSnapshots(agent));
  }

  @override
  void activateSession(DeviceConfig agent, String sessionId) {
    activatedSessionIds.add(sessionId);
  }

  @override
  void beginNewSession(DeviceConfig agent) {
    beginNewSessionCalls += 1;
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
  }) async {
    await beforeCreateSession?.call();
    createdSessionRequests.add({
      'device_id': agent.id,
      'title': title,
      if (isTitlePlaceholder) 'title_is_placeholder': true,
      'workspace_id': workspaceId,
      if (providerId != null) 'provider_id': providerId,
      if (model != null) 'model': model,
      if (thinkingMode != null) 'thinking_mode': thinkingMode,
    });
    final session = Session(
      id: 'session-${createdSessionRequests.length}',
      title: title ?? 'New Session',
      deviceId: agent.id,
      model: model,
      modelProvider: providerId,
      thinkingMode: thinkingMode,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      workspaceId: workspaceId,
    );
    if (_sessionsByAgentId[agent.id] == null) {
      _sessionsByAgentId[agent.id] = [];
    }
    _sessionsByAgentId[agent.id]!.add(session);
    _sessionsController(agent.id).add(_sessionsByAgentId[agent.id]!);
    _sessionCreatedController(agent.id).add(session);
    return session;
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
  }) async {
    sentMessages.add(message);
    sentMessageRequests.add({
      'device_id': agent.id,
      'session_id': sessionId,
      'workspace_id': workspaceId,
      'message': message,
      'context': context,
      'provider_id': providerId,
      'model': model,
      'thinking_mode': thinkingMode,
      'intent': intent.name,
    });
    return 'fake-request-${sentMessageRequests.length}';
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
  }) async {
    sentAttachmentRequests.add(attachments);
    lastAttachmentUploadProgress = onAttachmentUploadProgress;
    await beforeAttachmentAdmission?.call();
    if (failAttachmentAdmission) {
      throw StateError('Attachment admission failed.');
    }
    return sendMessage(
      agent,
      message,
      sessionId: sessionId,
      workspaceId: workspaceId,
      context: context,
      providerId: providerId,
      model: model,
      thinkingMode: thinkingMode,
      intent: intent,
    );
  }

  @override
  Future<void> steerMessage(
    DeviceConfig agent,
    String message, {
    required String requestId,
    required String sessionId,
  }) async {
    steerMessageRequests.add({
      'device_id': agent.id,
      'message': message,
      'request_id': requestId,
      'session_id': sessionId,
    });
  }

  @override
  Future<String?> deleteQueuedMessage(
    DeviceConfig agent, {
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  }) async {
    final request = <String, String?>{
      'device_id': agent.id,
      'request_id': requestId,
      'session_id': sessionId,
      'command_request_id': commandRequestId,
      'recovery_owner_token': recoveryOwnerToken,
    };
    deleteQueuedMessageRequests.add(request);
    await beforeDeleteQueuedMessage?.call(request);
    if (deleteQueuedMessageDisconnected) return null;
    return commandRequestId ?? 'delete-$requestId';
  }

  @override
  Future<String?> cancelPendingSteer(
    DeviceConfig agent, {
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  }) async {
    final request = <String, String?>{
      'device_id': agent.id,
      'request_id': requestId,
      'session_id': sessionId,
      'command_request_id': commandRequestId,
      'recovery_owner_token': recoveryOwnerToken,
    };
    cancelPendingSteerRequests.add(request);
    await beforeCancelPendingSteer?.call(request);
    if (cancelPendingSteerDisconnected) return null;
    return commandRequestId ?? 'cancel-$requestId';
  }

  @override
  Future<String?> sendPendingSteerNow(
    DeviceConfig agent, {
    required String sessionId,
    required String messageId,
    required String requestId,
  }) async {
    sendPendingSteerNowRequests.add({
      'device_id': agent.id,
      'session_id': sessionId,
      'message_id': messageId,
      'request_id': requestId,
    });
    if (sendPendingSteerNowDisconnected) return null;
    return requestId;
  }

  @override
  Future<String?> requestToolBackground(
    DeviceConfig agent, {
    required String sessionId,
    required String toolCallId,
  }) async {
    requestToolBackgroundRequests.add({
      'device_id': agent.id,
      'session_id': sessionId,
      'tool_call_id': toolCallId,
    });
    return toolCallId;
  }

  @override
  Future<String?> cancelToolCall(
    DeviceConfig agent, {
    required String sessionId,
    required String toolCallId,
  }) async {
    cancelToolCallRequests.add({
      'device_id': agent.id,
      'session_id': sessionId,
      'tool_call_id': toolCallId,
    });
    return toolCallId;
  }

  @override
  List<CanonicalEvent> currentQueuedMessages(DeviceConfig agent) =>
      List.unmodifiable(_queuedMessagesByAgentId[agent.id] ?? const []);

  void setQueuedMessages(DeviceConfig agent, List<CanonicalEvent> queuedMessages) {
    _queuedMessagesByAgentId[agent.id] = List<CanonicalEvent>.from(queuedMessages);
    _queuedMessagesController(agent.id).add(currentQueuedMessages(agent));
  }

  @override
  Future<String?> stop(
    DeviceConfig agent, {
    String? sessionId,
    String? requestId,
    String? recoveryOwnerToken,
  }) async {
    stopCalls += 1;
    stoppedSessionIds.add(sessionId);
    return requestId ?? 'stop-$stopCalls';
  }

  @override
  Future<String?> claimStopRecovery(
    DeviceConfig agent, {
    required String sessionId,
    required String stopRequestId,
    String? commandRequestId,
  }) async => commandRequestId ?? 'claim-$stopRequestId';

  @override
  Future<bool> acknowledgeStopRecovery(
    DeviceConfig agent, {
    required String sessionId,
    required String stopRequestId,
    String? claimantId,
    String? recoveryOwnerToken,
  }) async {
    acknowledgeStopRecoveryCalls++;
    final gate = acknowledgeStopRecoveryGate;
    if (gate != null) await gate.future;
    if (!acknowledgeStopRecoverySucceeds) return false;
    acknowledgedStopRecoveries.add({
      'sessionId': sessionId,
      'stopRequestId': stopRequestId,
      'claimantId': claimantId,
      'recoveryOwnerToken': recoveryOwnerToken,
    });
    return true;
  }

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
  }) async {
    replayRequests.add({
      'session_id': sessionId,
      'target_request_id': targetRequestId,
      'target_message_id': targetMessageId,
      'target_turn_id': targetTurnId,
      'expected_history_revision': expectedHistoryRevision,
      'action': action,
      'message': message,
      'provider_instance_id': providerInstanceId,
      'model_id': modelId,
      'thinking_mode': thinkingMode,
      'confirmed_replay_unsafe': confirmedReplayUnsafe,
      'confirmed_drop_steers': confirmedDropSteers,
      'require_latest_root': requireLatestRoot,
    });
    return replayResults.isEmpty ? replayResult : replayResults.removeAt(0);
  }

  final List<Map<String, dynamic>> replayWithAttachmentRequests = [];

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
  }) async {
    replayWithAttachmentRequests.add({
      'session_id': sessionId,
      'target_request_id': targetRequestId,
      'target_message_id': targetMessageId,
      'target_turn_id': targetTurnId,
      'expected_history_revision': expectedHistoryRevision,
      'action': action,
      'message': message,
      'attachment_edits': attachmentEdits,
      'provider_instance_id': providerInstanceId,
      'model_id': modelId,
      'thinking_mode': thinkingMode,
      'confirmed_replay_unsafe': confirmedReplayUnsafe,
      'confirmed_drop_steers': confirmedDropSteers,
      'require_latest_root': requireLatestRoot,
    });
    if (replayWithAttachmentsException != null) {
      final error = replayWithAttachmentsException!;
      replayWithAttachmentsException = null;
      throw error;
    }
    return replayResults.isEmpty ? replayResult : replayResults.removeAt(0);
  }

  @override
  Future<SessionForkResult> forkSession(
    DeviceConfig agent, {
    required String sessionId,
    required String targetMessageId,
    required String targetTurnId,
  }) async {
    forkRequests.add({
      'session_id': sessionId,
      'target_message_id': targetMessageId,
      'target_turn_id': targetTurnId,
    });
    return forkResult;
  }

  @override
  Future<void> compactSession(
    DeviceConfig agent, {
    required String sessionId,
  }) async {
    compactSessionCalls += 1;
    final handler = compactSessionHandler;
    if (handler != null) return handler();
  }

  @override
  Future<void> retryRuntimeNotice(
    DeviceConfig agent, {
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
    String? modelId,
  }) async {
    retriedRuntimeNotices.add({
      'device_id': agent.id,
      'session_id': sessionId,
      'request_id': requestId,
      'provider_instance_id': providerInstanceId,
      'model_id': modelId,
    });
  }

  @override
  Future<void> continueWithProvider(
    DeviceConfig agent, {
    required String sessionId,
    required String providerInstanceId,
    String? requestId,
    String? modelId,
  }) async {
    continuedRuntimeNotices.add({
      'device_id': agent.id,
      'session_id': sessionId,
      'provider_instance_id': providerInstanceId,
      'request_id': requestId,
      'model_id': modelId,
    });
  }

  @override
  Future<void> updateSessionPreferences(
    DeviceConfig agent, {
    required String sessionId,
    String? providerId,
    String? model,
    String? thinkingMode,
    bool? notificationsEnabled,
  }) async {
    updatedSessionPreferences.add({
      'device_id': agent.id,
      'session_id': sessionId,
      'provider_id': providerId,
      'model': model,
      'thinking_mode': thinkingMode,
      if (notificationsEnabled != null) 'notifications_enabled': notificationsEnabled,
    });
    await updateSessionPreferencesGate?.future;
    if (updateSessionPreferencesError case final error?) throw error;
  }

  @override
  Future<SessionSearchPage> searchSessions(
    DeviceConfig agent, {
    required String query,
    int limit = 20,
    String? cursor,
  }) async {
    final handler = searchSessionsHandler;
    if (handler == null) {
      return const SessionSearchPage(hits: [], hasMore: false);
    }
    return handler(agent, query, cursor);
  }

  @override
  Future<SessionQueryResult> getSessions(DeviceConfig agent, {SessionQueryRequest? query}) async {
    getSessionQueries.add(query);
    if (!transportReady) {
      return SessionQueryResult(sessions: const [], hasMore: false);
    }
    final allSessions = _sessionsByAgentId[agent.id] ?? const <Session>[];
    final filtered = _applySessionQuery(allSessions, query);
    if (query == null || query.isDefault) {
      _sessionsController(agent.id).add(List<Session>.from(filtered.sessions));
    }
    return filtered;
  }

  @override
  Future<SessionQueryResult> refreshSessions(DeviceConfig agent, {SessionQueryRequest? query}) async {
    refreshSessionQueries.add(query);
    final handler = refreshSessionsHandler;
    if (handler != null) return handler(agent, query);
    return getSessions(agent, query: query);
  }

  SessionQueryResult _applySessionQuery(
    List<Session> source,
    SessionQueryRequest? query,
  ) {
    final ordered = List<Session>.from(source)
      ..sort((a, b) {
        final aTime = a.lastMessageAt ?? a.createdAt;
        final bTime = b.lastMessageAt ?? b.createdAt;
        final byTime = bTime.compareTo(aTime);
        if (byTime != 0) {
          return byTime;
        }
        return b.id.compareTo(a.id);
      });
    if (query == null) {
      return SessionQueryResult(sessions: ordered, hasMore: false);
    }

    var filtered = ordered
        .where((session) {
          if (query.unscopedOnly) {
            return session.workspaceId == null ||
                session.workspaceId!.trim().isEmpty ||
                isExecRootWorkspaceId(session.workspaceId);
          }
          if (query.workspaceId != null && query.workspaceId!.trim().isNotEmpty) {
            return session.workspaceId == query.workspaceId!.trim();
          }
          return true;
        })
        .toList(growable: false);

    if (query.cursor != null) {
      final index = filtered.indexWhere((session) => session.id == query.cursor);
      if (index >= 0 && index + 1 < filtered.length) {
        filtered = filtered.sublist(index + 1);
      } else if (index >= 0) {
        filtered = const [];
      }
    }

    final limit = query.limit;
    if (limit == null || filtered.length <= limit) {
      return SessionQueryResult(sessions: filtered, hasMore: false);
    }

    final page = filtered.take(limit).toList(growable: false);
    return SessionQueryResult(
      sessions: page,
      nextCursor: page.last.id,
      hasMore: true,
    );
  }

  @override
  Future<List<DeviceWorkspace>> getWorkspaces(DeviceConfig agent) async {
    final handler = getWorkspacesHandler;
    if (handler != null) return handler(agent);
    return workspaces;
  }

  @override
  Future<List<SlashCommandEntry>> searchSlashCommands(
    DeviceConfig agent, {
    String? query,
    String? workspaceId,
  }) async {
    slashCommandSearchRequests.add({
      'device_id': agent.id,
      'query': query,
      'workspace_id': workspaceId,
    });
    return slashCommandResults;
  }

  @override
  Future<WorkspaceTreeSnapshot> browseWorkspaceTree(
    DeviceConfig agent, {
    String? workspaceId,
    String? path,
  }) async {
    browseWorkspaceTreeRequests.add({
      'device_id': agent.id,
      'workspace_id': workspaceId,
      'path': path,
    });
    final handler = browseWorkspaceTreeHandler;
    if (handler != null) {
      return handler(agent: agent, workspaceId: workspaceId, path: path);
    }
    return workspaceTreeSnapshot ??
        const WorkspaceTreeSnapshot(
          workspaceId: '',
          rootPath: '',
          path: '',
          parentPath: null,
          entries: [],
          truncated: false,
        );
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
  }) async {
    workspaceFileReadRequests.add({
      'device_id': agent.id,
      'session_id': sessionId,
      'workspace_id': workspaceId,
      'path': path,
      'offset': '$offset',
      'limit': limit?.toString(),
      'expected_revision': expectedRevision,
    });
    return workspaceFileReadResult ?? WorkspaceFileContent.unsupported(path);
  }

  @override
  Future<DeviceWorkspace> createWorkspace(
    DeviceConfig agent, {
    String? path,
    String? name,
    String? description,
  }) async {
    createdWorkspaces.add({
      'device_id': agent.id,
      'path': path,
      'name': name,
      'description': description,
    });
    return DeviceWorkspace(
      id: path ?? name ?? 'workspace',
      path: path ?? name ?? 'workspace',
      name: name ?? path ?? 'workspace',
    );
  }

  @override
  Future<DeviceWorkspace> renameWorkspace(
    DeviceConfig agent, {
    required String workspaceId,
    required String displayName,
  }) async {
    return DeviceWorkspace(id: workspaceId, name: displayName, path: workspaceId);
  }

  @override
  Future<void> removeWorkspace(
    DeviceConfig agent, {
    required String workspaceId,
  }) async {
    removedWorkspaceIds.add(workspaceId);
    workspaces.removeWhere((workspace) => workspace.id == workspaceId);
  }

  @override
  Future<DeviceWorkspace> relocateWorkspace(
    DeviceConfig agent, {
    required String workspaceId,
    required String newPath,
  }) async {
    relocateRequests.add({
      'device_id': agent.id,
      'workspace_id': workspaceId,
      'new_path': newPath,
    });
    final handler = relocateWorkspaceHandler;
    if (handler != null) return handler(agent, workspaceId, newPath);
    return DeviceWorkspace(id: workspaceId, name: workspaceId, path: newPath);
  }

  @override
  Future<void> createFolder(
    DeviceConfig agent, {
    required String parentPath,
    required String name,
  }) async {
    folderMutations.add({
      'op': 'create',
      'device_id': agent.id,
      'path': parentPath,
      'name': name,
    });
  }

  @override
  Future<void> renameFolder(
    DeviceConfig agent, {
    required String path,
    required String newName,
  }) async {
    folderMutations.add({
      'op': 'rename',
      'device_id': agent.id,
      'path': path,
      'name': newName,
    });
  }

  @override
  Future<void> deleteFolder(
    DeviceConfig agent, {
    required String path,
  }) async {
    folderMutations.add({'op': 'delete', 'device_id': agent.id, 'path': path});
  }

  @override
  Stream<String> watchBackgroundTasksChanged(DeviceConfig agent) => _backgroundTasksChangedController.stream;

  @override
  Future<AgentBackgroundTaskList?> loadBackgroundTasks(
    DeviceConfig agent,
    String sessionId, {
    int limit = 10,
    String? cursor,
  }) async {
    backgroundTaskListRequests.add((sessionId, cursor));
    if (cursor != null) return backgroundTaskListResponseByCursor[cursor];
    return backgroundTaskListResponse;
  }

  @override
  Future<AgentBackgroundTaskOutput?> loadBackgroundTaskOutput(
    DeviceConfig agent, {
    required String sessionId,
    required String taskId,
  }) async => backgroundTaskOutputs[taskId];

  @override
  Future<List<CanonicalEvent>> loadSessionHistory(DeviceConfig agent, String sessionId) async {
    loadedHistorySessionIds.add(sessionId);
    await onLoadSessionHistory?.call(agent, sessionId);
    return const [];
  }

  @override
  Future<List<CanonicalEvent>> openSessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) {
    openedHistorySessionIds.add(sessionId);
    // An opening read is still a history load: delegate so subclass load
    // overrides (gates, failure switches) and the loaded-history record
    // observe it exactly once, as the real repository's read does.
    return loadSessionHistory(agent, sessionId);
  }

  @override
  Future<List<CanonicalEvent>> openAnchoredSessionHistory(
    DeviceConfig agent,
    String sessionId,
    String anchorEventId,
  ) {
    openedHistorySessionIds.add(sessionId);
    return loadAnchoredSessionHistory(agent, sessionId, anchorEventId);
  }

  @override
  Future<void> reportConversationOpened(
    DeviceConfig agent,
    String sessionId,
  ) async {
    reportedOpenedSessionIds.add(sessionId);
  }

  @override
  Future<void> reportNotificationDeviceUsed(
    DeviceConfig agent, {
    bool announceOnly = false,
  }) async {
    reportedDeviceUsedAgentIds.add(agent.id);
    reportedDeviceUsedAnnounceOnly.add(announceOnly);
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
  }) async {}

  @override
  Future<void> reportNotificationItemSeen(
    DeviceConfig agent, {
    required String sessionId,
    required String requestId,
    required String kind,
    required String eventId,
    required bool seen,
  }) async {
    reportedSeenItems.add((
      agentId: agent.id,
      sessionId: sessionId,
      requestId: requestId,
      kind: kind,
      eventId: eventId,
      seen: seen,
    ));
  }

  @override
  Future<void> querySessionHistory(DeviceConfig agent, String sessionId) async {}

  @override
  Future<List<CanonicalEvent>> loadOlderSessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) async {
    loadedOlderHistorySessionIds.add(sessionId);
    final handler = loadOlderHistoryHandler;
    if (handler != null) return handler(agent, sessionId);
    return currentMessages(agent);
  }

  @override
  Future<List<CanonicalEvent>> loadAnchoredSessionHistory(
    DeviceConfig agent,
    String sessionId,
    String anchorEventId,
  ) async {
    loadedAnchorRequests.add((sessionId, anchorEventId));
    final handler = loadAnchoredHistoryHandler;
    if (handler != null) return handler(agent, sessionId, anchorEventId);
    return currentMessages(agent);
  }

  @override
  Future<List<CanonicalEvent>> loadNewerSessionHistory(
    DeviceConfig agent,
    String sessionId,
  ) async {
    loadedNewerHistorySessionIds.add(sessionId);
    return currentMessages(agent);
  }

  @override
  bool historyHasMore(DeviceConfig agent) => historyHasMoreValue;

  @override
  bool historyHasNewer(DeviceConfig agent) => historyHasNewerValue;

  @override
  Future<void> updateSessionTitle(DeviceConfig agent, String sessionId, String title) async {
    final sessions = _sessionsByAgentId[agent.id] ?? const <Session>[];
    _sessionsByAgentId[agent.id] = sessions.map((session) {
      if (session.id == sessionId) {
        return session.copyWith(title: title, updatedAt: DateTime.now());
      }
      return session;
    }).toList();
  }

  @override
  Future<void> deleteSession(DeviceConfig agent, String sessionId) async {
    final handler = deleteSessionHandler;
    if (handler != null) {
      await handler(agent, sessionId);
    }
    final sessions = _sessionsByAgentId[agent.id] ?? const <Session>[];
    _sessionsByAgentId[agent.id] = sessions.where((session) => session.id != sessionId).toList();
  }

  @override
  Future<void> respondToSuspendedRequest(
    DeviceConfig agent,
    DeviceSuspendedRequest request,
    SuspendedRequestResponse response,
  ) async {
    final error = respondToSuspendedRequestError;
    if (error != null) throw error;
    permissionResponses.add({
      'device_id': agent.id,
      'request_id': request.requestId,
      'allow': response.allow.toString(),
      'scope': response.scope,
      'comment': response.comment,
      'answer': response.answer,
      if (response.secretValues != null) 'secret_names': response.secretValues!.keys.join(','),
      if (response.elicitationAction != null) 'elicitation_action': response.elicitationAction,
      if (response.elicitationContent != null) 'elicitation_content': response.elicitationContent,
    });
    _pendingSuspendedByAgentId[agent.id] = null;
    _pendingSuspensionController(agent.id).add(null);
  }

  /// When set, answering a suspended request fails before consuming it.
  Object? respondToSuspendedRequestError;

  final Map<String, WorkspacePolicy> seededWorkspacePolicies = {};
  final List<Map<String, dynamic>> setPermissionModeRequests = [];
  final Map<String, StreamController<WorkspacePolicy>> _policyControllers = {};

  @override
  Future<WorkspacePolicy> getWorkspacePolicy(DeviceConfig agent, String workspacePath) async {
    return seededWorkspacePolicies[workspacePath] ?? const WorkspacePolicy();
  }

  @override
  Future<WorkspacePolicy> setWorkspacePermissionMode(
    DeviceConfig agent, {
    required String workspaceId,
    required String workspacePath,
    required WorkspacePermissionMode mode,
    String? sessionId,
  }) async {
    setPermissionModeRequests.add({
      'device_id': agent.id,
      'workspace_id': workspaceId,
      'workspace_path': workspacePath,
      'mode': mode,
    });
    final updated = (seededWorkspacePolicies[workspacePath] ?? const WorkspacePolicy()).copyWith(permissionMode: mode);
    seededWorkspacePolicies[workspacePath] = updated;
    _policyController(workspaceId).add(updated);
    return updated;
  }

  /// Simulates a `workspace.policy_changed` broadcast from another client.
  void emitWorkspacePolicyChange(String workspaceId, WorkspacePolicy policy) =>
      _policyController(workspaceId).add(policy);

  /// When set, each policy watch gets its own stream whose cancel runs this
  /// hook, so a test can hold the subscription cancel open.
  Future<void> Function()? onWorkspacePolicyCancel;

  @override
  Stream<WorkspacePolicy> watchWorkspacePolicy(DeviceConfig agent, String workspaceId) {
    final onCancel = onWorkspacePolicyCancel;
    if (onCancel != null) {
      return StreamController<WorkspacePolicy>(onCancel: onCancel).stream;
    }
    return _policyController(workspaceId).stream;
  }

  StreamController<WorkspacePolicy> _policyController(String workspaceId) {
    return _policyControllers.putIfAbsent(
      workspaceId,
      () => StreamController<WorkspacePolicy>.broadcast(),
    );
  }

  void setPendingSuspendedRequest(DeviceConfig agent, DeviceSuspendedRequest? request) {
    final previous = _pendingSuspendedByAgentId[agent.id];
    _pendingSuspendedByAgentId[agent.id] = request;
    _pendingSuspensionController(agent.id).add(request);
    final sessionId = request?.sessionId ?? previous?.sessionId;
    if (sessionId != null) {
      final current = _attentionByAgentId[agent.id]?[sessionId];
      final attention = SessionAttentionState(
        sessionId: sessionId,
        executionSnapshot: current?.executionSnapshot ?? SessionExecutionSnapshot.virtualIdle(sessionId),
        runtimeNotice: current?.runtimeNotice,
        pendingSuspendedRequest: request,
      );
      setAttentionStates(agent, {
        ..._attentionByAgentId[agent.id] ?? const {},
        sessionId: attention,
      });
    }
  }

  void setRuntimeNotice(DeviceConfig agent, RuntimeNotice? notice) {
    final previous = _runtimeNoticeByAgentId[agent.id];
    _runtimeNoticeByAgentId[agent.id] = notice;
    _runtimeNoticeController(agent.id).add(notice);
    final sessionId = notice?.sessionId ?? previous?.sessionId;
    if (sessionId != null) {
      final current = _attentionByAgentId[agent.id]?[sessionId];
      final attention = SessionAttentionState(
        sessionId: sessionId,
        executionSnapshot: current?.executionSnapshot ?? SessionExecutionSnapshot.virtualIdle(sessionId),
        runtimeNotice: notice,
        pendingSuspendedRequest: current?.pendingSuspendedRequest,
      );
      setAttentionStates(agent, {
        ..._attentionByAgentId[agent.id] ?? const {},
        sessionId: attention,
      });
    }
  }

  Future<void> dispose() async {
    for (final controller in [
      ..._sessionsControllers.values,
      ..._sessionCreatedControllers.values,
      ..._processingControllers.values,
      ..._messagesControllers.values,
      ..._queuedMessagesControllers.values,
      ..._pendingSuspensionControllers.values,
      ..._runtimeNoticeControllers.values,
      ..._attentionControllers.values,
      ..._routeControllers.values,
      ..._policyControllers.values,
      _stopRecoveriesController,
    ]) {
      await controller.close();
    }
  }

  StreamController<Map<String, SessionRouteSnapshot>> _routeController(
    String agentId,
  ) => _routeControllers.putIfAbsent(
    agentId,
    () => StreamController<Map<String, SessionRouteSnapshot>>.broadcast(),
  );

  StreamController<List<Session>> _sessionsController(String deviceId) {
    return _sessionsControllers.putIfAbsent(deviceId, () => StreamController<List<Session>>.broadcast());
  }

  StreamController<Session> _sessionCreatedController(String deviceId) {
    return _sessionCreatedControllers.putIfAbsent(deviceId, () => StreamController<Session>.broadcast());
  }

  StreamController<DeviceProcessingSnapshot> _processingController(String deviceId) {
    return _processingControllers.putIfAbsent(deviceId, () => StreamController<DeviceProcessingSnapshot>.broadcast());
  }

  StreamController<List<CanonicalEvent>> _messagesController(String deviceId) {
    return _messagesControllers.putIfAbsent(deviceId, () => StreamController<List<CanonicalEvent>>.broadcast());
  }

  StreamController<List<CanonicalEvent>> _queuedMessagesController(String deviceId) {
    return _queuedMessagesControllers.putIfAbsent(deviceId, () => StreamController<List<CanonicalEvent>>.broadcast());
  }

  StreamController<DeviceSuspendedRequest?> _pendingSuspensionController(String deviceId) {
    return _pendingSuspensionControllers.putIfAbsent(
      deviceId,
      () => StreamController<DeviceSuspendedRequest?>.broadcast(),
    );
  }

  StreamController<RuntimeNotice?> _runtimeNoticeController(String deviceId) {
    return _runtimeNoticeControllers.putIfAbsent(
      deviceId,
      () => StreamController<RuntimeNotice?>.broadcast(),
    );
  }

  StreamController<Map<String, SessionAttentionState>> _attentionController(
    String deviceId,
  ) {
    return _attentionControllers.putIfAbsent(
      deviceId,
      () => StreamController<Map<String, SessionAttentionState>>.broadcast(),
    );
  }
}
