import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';
import 'package:sanad_client/features/conversations/domain/models/session_search.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/compaction_command_rejection.dart';
import 'package:sanad_client/features/conversations/domain/models/history_hydration_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/infrastructure/local_tools/workspace_policy.dart';
import 'package:sanad_client/features/conversations/data/mappers/device_event_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/command_response_errors.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_history_commands.dart';
import 'package:sanad_client/features/conversations/data/transport/notification_report_commands.dart';
import 'package:sanad_client/features/conversations/data/transport/workspace_commands.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_answer_failure.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_request_id.dart';
import 'package:uuid/uuid.dart';

class ConversationCommands {
  static final _logger = Logger('ConversationCommands');

  final ConversationCommandGateway _gateway;
  final DeviceConversationStore _conversationStore;
  final DeviceEventMapper _mapper;
  final WorkspaceCommands _workspace;
  final ConversationHistoryCommands _history;
  final NotificationReportCommands _notificationReports;
  final ConversationLatencyTrace _latencyTrace;

  /// Bounded wait for one stream repair answer; a repair is advisory, so it
  /// never inherits the long command window.
  static const defaultStreamStateTimeout = Duration(seconds: 5);

  ConversationCommands({
    required ConversationCommandGateway gateway,
    required DeviceConversationStore conversationStore,
    required DeviceEventMapper mapper,
    void Function(String sessionId)? onSessionHydrated,
    ConversationLatencyTrace? latencyTrace,
    bool Function()? supportsWorkspaceFileRead,
  }) : _gateway = gateway,
       _conversationStore = conversationStore,
       _mapper = mapper,
       _workspace = WorkspaceCommands(gateway: gateway, supportsWorkspaceFileRead: supportsWorkspaceFileRead),
       _history = ConversationHistoryCommands(
         gateway: gateway,
         conversationStore: conversationStore,
         mapper: mapper,
         onSessionHydrated: onSessionHydrated,
       ),
       _notificationReports = NotificationReportCommands(gateway: gateway),
       _latencyTrace = latencyTrace ?? ConversationLatencyTrace.instance;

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
  }) async {
    if (!_gateway.isConnected) return null;

    final requestId = generateConversationRequestId();
    final isDraftRequest = sessionId == null && _conversationStore.currentSessionId == null;
    final targetSessionId = sessionId ?? _conversationStore.currentSessionId ?? const Uuid().v4();

    _conversationStore.beginOutgoingRequest(
      requestId: requestId,
      sessionId: targetSessionId,
      isDraftRequest: isDraftRequest,
    );

    _latencyTrace.recordDispatch(
      requestId: requestId,
      sessionId: targetSessionId,
      intent: intent.wireValue,
      attachmentCount: 0,
      stamp: sendStamp,
    );
    _gateway.sendCommand(
      command: 'think',
      payload: {
        'request_id': requestId,
        'session_id': targetSessionId,
        'message': message,
        'delivery_intent': intent.wireValue,
        if (workspaceId != null && workspaceId.trim().isNotEmpty) 'workspace_id': workspaceId.trim(),
        if (context != null && context.trim().isNotEmpty) 'context': context.trim(),
        if (providerId != null && providerId.trim().isNotEmpty) 'provider_id': providerId.trim(),
        if (model != null && model.trim().isNotEmpty) 'model': model.trim(),
        if (thinkingMode != null && thinkingMode.trim().isNotEmpty) 'thinking_mode': thinkingMode.trim(),
      },
    );
    return requestId;
  }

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
  }) async {
    if (!_gateway.isConnected) return null;
    if (attachments.isEmpty) {
      return sendMessage(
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
    final requestId = generateConversationRequestId();
    final List<String> attachmentIds;
    if (_gateway.isLocalTransport) {
      final response = await _gateway.request(
        command: 'attachment.admit',
        requestId: requestId,
        timeout: const Duration(seconds: 30),
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          'attachments': attachments,
        },
      );
      final responsePayload = response?['payload'] is Map
          ? Map<String, dynamic>.from(response!['payload'] as Map)
          : const <String, dynamic>{};
      final rawIds = responsePayload['attachment_ids'];
      attachmentIds = rawIds is List
          ? rawIds.whereType<String>().where((id) => id.isNotEmpty).toList(growable: false)
          : const <String>[];
      if (responsePayload['outcome'] != 'accepted') {
        throw StateError('Attachment admission failed.');
      }
    } else {
      attachmentIds = await _gateway.admitHostedAttachments(
        sessionId: sessionId,
        requestId: requestId,
        attachments: attachments,
        onProgress: onAttachmentUploadProgress,
      );
    }
    if (attachmentIds.length != attachments.length) {
      throw StateError('Attachment admission failed.');
    }

    _conversationStore.beginOutgoingRequest(
      requestId: requestId,
      sessionId: sessionId,
      isDraftRequest: false,
    );
    _latencyTrace.recordDispatch(
      requestId: requestId,
      sessionId: sessionId,
      intent: intent.wireValue,
      attachmentCount: attachments.length,
      stamp: sendStamp,
    );
    _gateway.sendCommand(
      command: 'think',
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        'message': message,
        'attachment_ids': attachmentIds,
        'delivery_intent': intent.wireValue,
        if (workspaceId != null && workspaceId.trim().isNotEmpty) 'workspace_id': workspaceId.trim(),
        if (context != null && context.trim().isNotEmpty) 'context': context.trim(),
        if (providerId != null && providerId.trim().isNotEmpty) 'provider_id': providerId.trim(),
        if (model != null && model.trim().isNotEmpty) 'model': model.trim(),
        if (thinkingMode != null && thinkingMode.trim().isNotEmpty) 'thinking_mode': thinkingMode.trim(),
      },
    );
    return requestId;
  }

  Future<void> steerMessage(
    String message, {
    required String requestId,
    required String sessionId,
  }) async {
    if (!_gateway.isConnected) {
      throw StateError('Cannot promote a queued message while disconnected.');
    }
    final commandRequestId = generateConversationRequestId();
    _gateway.sendCommand(
      command: 'steer',
      payload: {
        'request_id': requestId,
        'target_request_id': requestId,
        'command_request_id': commandRequestId,
        'session_id': sessionId,
        'message': message,
      },
    );
  }

  Future<String?> deleteQueuedMessage({
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  }) async {
    if (!_gateway.isConnected) return null;
    final effectiveCommandRequestId = commandRequestId ?? generateConversationRequestId();
    _gateway.sendCommand(
      command: 'session.queued_message_delete',
      payload: {
        'session_id': sessionId,
        'request_id': requestId,
        'command_request_id': effectiveCommandRequestId,
        if (recoveryOwnerToken != null && recoveryOwnerToken.isNotEmpty) 'recovery_owner_token': recoveryOwnerToken,
      },
    );
    return effectiveCommandRequestId;
  }

  Future<String?> cancelPendingSteer({
    required String requestId,
    required String sessionId,
    String? commandRequestId,
    String? recoveryOwnerToken,
  }) async {
    if (!_gateway.isConnected) return null;
    final effectiveCommandRequestId = commandRequestId ?? generateConversationRequestId();
    _gateway.sendCommand(
      command: 'session.pending_steer_cancel',
      payload: {
        'session_id': sessionId,
        'request_id': requestId,
        'command_request_id': effectiveCommandRequestId,
        if (recoveryOwnerToken != null && recoveryOwnerToken.isNotEmpty) 'recovery_owner_token': recoveryOwnerToken,
      },
    );
    return effectiveCommandRequestId;
  }

  /// Sends one explicit atomic send-now intent for a pending steer.
  ///
  /// Only the three wire fields are emitted; the client never composes a stop,
  /// draft-recovery, steer, or resend command to emulate the transition.
  Future<String?> sendPendingSteerNow({
    required String sessionId,
    required String messageId,
    required String requestId,
  }) async {
    if (!_gateway.isConnected) return null;
    _gateway.sendCommand(
      command: 'session.pending_steer_send_now',
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        'message_id': messageId,
      },
    );
    return requestId;
  }

  /// Asks the Agent to move one running call to the background now.
  ///
  /// The row follows the Agent's tool event; no local state is changed here.
  Future<String?> requestToolBackground({
    required String sessionId,
    required String toolCallId,
  }) => _sendToolControl(
    command: 'tool_background_request',
    sessionId: sessionId,
    toolCallId: toolCallId,
  );

  /// Asks the Agent to cancel exactly one live call, foreground or background.
  Future<String?> cancelToolCall({
    required String sessionId,
    required String toolCallId,
  }) => _sendToolControl(
    command: 'tool_cancel_request',
    sessionId: sessionId,
    toolCallId: toolCallId,
  );

  Future<String?> _sendToolControl({
    required String command,
    required String sessionId,
    required String toolCallId,
  }) async {
    if (!_gateway.isConnected) {
      throw StateError('The Agent is not reachable; the request was not sent.');
    }
    if (sessionId.isEmpty || toolCallId.isEmpty) return null;
    final requestId = generateConversationRequestId();
    _gateway.sendCommand(
      command: command,
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        'tool_call_id': toolCallId,
      },
    );
    return requestId;
  }

  Future<Session> createSession({
    String? title,
    bool isTitlePlaceholder = false,
    String? workspaceId,
    String? providerId,
    String? model,
    String? thinkingMode,
  }) async {
    final requestId = generateConversationRequestId();
    final normalizedTitle = title?.trim();
    final result = await _gateway.request(
      command: 'create_session',
      payload: {
        'request_id': requestId,
        if (normalizedTitle != null && normalizedTitle.isNotEmpty) 'title': normalizedTitle,
        if (normalizedTitle != null && normalizedTitle.isNotEmpty && isTitlePlaceholder) 'title_is_placeholder': true,
        if (workspaceId != null && workspaceId.trim().isNotEmpty) 'workspace_id': workspaceId.trim(),
        if (providerId != null && providerId.trim().isNotEmpty) 'provider_id': providerId.trim(),
        if (model != null && model.trim().isNotEmpty) 'model': model.trim(),
        if (thinkingMode != null && thinkingMode.trim().isNotEmpty) 'thinking_mode': thinkingMode.trim(),
      },
      requestId: requestId,
    );

    throwIfErrorResponse(result, 'Failed to create session');
    if (result != null) {
      final payload = Map<String, dynamic>.from(
        result['payload'] as Map? ?? result,
      );
      final deviceId = result['device_id'] as String?;
      if (deviceId != null && payload['device_id'] == null) {
        payload['device_id'] = deviceId;
      }
      return Session.fromJson(payload);
    }

    throw StateError('Failed to create session');
  }

  Future<String?> stop({
    String? sessionId,
    String? requestId,
    String? recoveryOwnerToken,
  }) async {
    if (!_gateway.isConnected) return null;

    final targetSessionId = sessionId ?? _conversationStore.currentSessionId;
    final hasRecoverablePendingWork = _conversationStore.currentRuntimeNotice != null;
    final canStopAuthoritativeWork = _conversationStore.canStopSession(
      targetSessionId,
    );
    if (!canStopAuthoritativeWork &&
        !_conversationStore.isCurrentConversationProcessing &&
        !hasRecoverablePendingWork) {
      return null;
    }

    final effectiveRequestId = requestId ?? generateConversationRequestId();

    _gateway.sendCommand(
      command: 'stop',
      payload: {
        'request_id': effectiveRequestId,
        if (recoveryOwnerToken != null && recoveryOwnerToken.isNotEmpty) 'recovery_owner_token': recoveryOwnerToken,
        if (targetSessionId != null) 'session_id': targetSessionId,
      },
    );
    return effectiveRequestId;
  }

  Future<bool> acknowledgeStopRecovery({
    required String sessionId,
    required String stopRequestId,
    String? claimantId,
    String? recoveryOwnerToken,
  }) async {
    if (!_gateway.isConnected) return false;
    _gateway.sendCommand(
      command: 'session.stop_recovery_ack',
      payload: {
        'session_id': sessionId,
        'stop_request_id': stopRequestId,
        if (claimantId != null && claimantId.isNotEmpty) 'claimant_id': claimantId,
        if (recoveryOwnerToken != null && recoveryOwnerToken.isNotEmpty) 'recovery_owner_token': recoveryOwnerToken,
      },
    );
    return true;
  }

  Future<String?> claimStopRecovery({
    required String sessionId,
    required String stopRequestId,
    String? commandRequestId,
  }) async {
    if (!_gateway.isConnected) return null;
    final effectiveCommandRequestId = commandRequestId ?? generateConversationRequestId();
    _gateway.sendCommand(
      command: 'session.stop_recovery_claim',
      payload: {
        'session_id': sessionId,
        'stop_request_id': stopRequestId,
        'command_request_id': effectiveCommandRequestId,
      },
    );
    return effectiveCommandRequestId;
  }

  Future<TurnReplayResult> replayTurn({
    required String sessionId,
    required String targetRequestId,
    String? targetMessageId,
    String? targetTurnId,
    int? expectedHistoryRevision,
    required TurnReplayAction action,
    String? message,
    List<Map<String, dynamic>>? attachmentEdits,
    String? providerInstanceId,
    String? modelId,
    String? thinkingMode,
    bool confirmedReplayUnsafe = false,
    bool confirmedDropSteers = false,
    bool requireLatestRoot = false,
  }) async {
    if (!_gateway.isConnected) {
      return const TurnReplayResult(
        outcome: 'disconnected',
        safety: TurnReplaySafety.unknown,
        requiresConfirmation: false,
      );
    }
    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'session.turn_replay',
      payload: {
        'session_id': sessionId,
        'request_id': requestId,
        'target_request_id': targetRequestId,
        if (targetMessageId != null && targetMessageId.isNotEmpty) 'target_message_id': targetMessageId,
        if (targetTurnId != null && targetTurnId.isNotEmpty) 'target_turn_id': targetTurnId,
        if (expectedHistoryRevision != null) 'expected_history_revision': expectedHistoryRevision,
        'action': action.name,
        'confirmed_replay_unsafe': confirmedReplayUnsafe,
        'confirmed_drop_steers': confirmedDropSteers,
        if (requireLatestRoot) 'require_latest_root': true,
        if (message != null) 'message': message,
        if (attachmentEdits != null) 'attachment_edits': attachmentEdits,
        if (providerInstanceId != null && providerInstanceId.trim().isNotEmpty)
          'provider_instance_id': providerInstanceId.trim(),
        if (modelId != null && modelId.trim().isNotEmpty) 'model_id': modelId.trim(),
        if (thinkingMode != null && thinkingMode.trim().isNotEmpty) 'thinking_mode': thinkingMode.trim(),
      },
      requestId: requestId,
    );
    final payload = Map<String, dynamic>.from(
      result?['payload'] as Map? ?? result ?? const {},
    );
    return TurnReplayResult.fromJson(payload);
  }

  Future<void> compactSession({
    required String sessionId,
  }) async {
    if (!_gateway.isConnected) return;
    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'session.compact',
      payload: {'session_id': sessionId, 'request_id': requestId},
      requestId: requestId,
    );
    // A null result is an unacknowledged dispatch, never a failure: the
    // compaction lifecycle event carries the real outcome. A legacy Agent
    // reply is not a correlated rejection either, so it stays silent.
    throwIfErrorResponse(result, 'Failed to compact the conversation');
    if (result == null) return;
    // A real admission rejection answers with a typed `outcome` and no `error`
    // object, so the shared check above stays silent: surface it through the
    // panel's generic command feedback. A failed outcome that names a
    // compaction already has its lifecycle tile, and a completed compaction or
    // the plan's no-op are not rejections.
    final payload = responsePayload(result);
    final outcome = payload['outcome']?.toString();
    final hasTile = payload['compaction_id']?.toString().trim().isNotEmpty ?? false;
    if (outcome != null && outcome != 'accepted' && outcome != 'no_op' && !hasTile) {
      throw CompactionCommandRejection(
        reason: payload['failure_reason']?.toString() ?? outcome,
        stage: payload['failure_stage']?.toString(),
        cause: payload['failure_cause']?.toString(),
      );
    }
  }

  Future<SessionForkResult> forkSession({
    required String sessionId,
    required String targetMessageId,
    required String targetTurnId,
  }) async {
    if (!_gateway.isConnected) {
      return const SessionForkResult(outcome: 'disconnected');
    }
    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'session.fork',
      payload: {
        'session_id': sessionId,
        'request_id': requestId,
        'target_message_id': targetMessageId,
        'target_turn_id': targetTurnId,
      },
      requestId: requestId,
      timeout: const Duration(seconds: 30),
    );
    final payload = Map<String, dynamic>.from(
      result?['payload'] as Map? ?? result ?? const {},
    );
    final parsed = SessionForkResult.fromJson(payload);
    final deviceId = result?['device_id']?.toString();
    if (parsed.child == null || deviceId == null || deviceId.isEmpty) {
      return parsed;
    }
    return SessionForkResult(
      outcome: parsed.outcome,
      child: parsed.child!.copyWith(deviceId: deviceId),
      navigationFailed: parsed.navigationFailed,
    );
  }

  Future<void> retryRuntimeNotice({
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
    String? modelId,
  }) async {
    if (!_gateway.isConnected) return;

    _gateway.sendCommand(
      command: 'session.runtime_retry',
      payload: {
        'session_id': sessionId,
        if (requestId != null && requestId.isNotEmpty) 'request_id': requestId,
        if (providerInstanceId != null && providerInstanceId.trim().isNotEmpty)
          'provider_instance_id': providerInstanceId.trim(),
        if (modelId != null && modelId.trim().isNotEmpty) 'model_id': modelId.trim(),
      },
    );
  }

  Future<void> continueWithProvider({
    required String sessionId,
    required String providerInstanceId,
    String? requestId,
    String? modelId,
  }) async {
    if (!_gateway.isConnected) return;

    _gateway.sendCommand(
      command: 'session.runtime_continue_with_provider',
      payload: {
        'session_id': sessionId,
        'provider_instance_id': providerInstanceId,
        if (requestId != null && requestId.isNotEmpty) 'request_id': requestId,
        if (modelId != null && modelId.trim().isNotEmpty) 'model_id': modelId.trim(),
      },
    );
  }

  Future<void> updateSessionPreferences({
    required String sessionId,
    String? providerId,
    String? model,
    String? thinkingMode,
    bool? notificationsEnabled,
  }) async {
    final nextModel = model?.trim();
    final nextThinkingMode = thinkingMode?.trim();
    final nextProviderId = providerId?.trim();
    final hasThinkingModeUpdate = thinkingMode != null;
    if ((nextModel == null || nextModel.isEmpty) &&
        !hasThinkingModeUpdate &&
        notificationsEnabled == null &&
        (nextProviderId == null || nextProviderId.isEmpty)) {
      return;
    }

    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'update_session_preferences',
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        if (nextModel != null && nextModel.isNotEmpty) 'model': nextModel,
        if (nextProviderId != null && nextProviderId.isNotEmpty) 'provider_instance_id': nextProviderId,
        if (hasThinkingModeUpdate) 'thinking_mode': nextThinkingMode ?? '',
        if (notificationsEnabled != null) 'notifications_enabled': notificationsEnabled,
      },
      requestId: requestId,
    );

    if (result == null) {
      throw StateError('Failed to update session preferences');
    }
    throwIfErrorResponse(result, 'Failed to update session preferences');
  }

  Future<SessionQueryResult> getSessions({SessionQueryRequest? query}) async {
    final requestId = generateConversationRequestId();
    final pendingStateSeq = _conversationStore.pendingRequestSeq;
    final backgroundVersion = _conversationStore.backgroundTaskSummaries.version;
    final backgroundEpoch = _conversationStore.backgroundTaskSummaries.epoch;
    final result = await _gateway.request(
      command: 'get_sessions',
      payload: {'request_id': requestId, ...?query?.toJson()},
      requestId: requestId,
    );

    final error = responseError(result);
    if (result != null && error == null) {
      final payload = result['payload'] as Map<String, dynamic>? ?? result;
      final sessions = payload['sessions'] as List? ?? [];
      final deviceId = result['device_id'] as String?;
      final isFullList =
          query == null ||
          (((query.workspaceId?.trim().isEmpty) ?? true) && !query.unscopedOnly && query.cursor == null);
      final openSessionId = _conversationStore.currentSessionId;
      final listedSessionIds = <String>{};
      final mappedSessions = sessions.map((session) {
        final sessionMap = Map<String, dynamic>.from(session as Map);
        if (deviceId != null && sessionMap['device_id'] == null) {
          sessionMap['device_id'] = deviceId;
        }
        final sessionId = (sessionMap['session_id'] ?? sessionMap['id'])?.toString();
        if (sessionId != null && sessionId.isNotEmpty) {
          listedSessionIds.add(sessionId);
          if (_conversationStore.backgroundTaskSummaries.epoch == backgroundEpoch) {
            if (_conversationStore.backgroundTaskSummaries.versionFor(sessionId) <= backgroundVersion) {
              _conversationStore.applyBackgroundTaskSummary(
                sessionId,
                sessionMap['background_tasks'],
                notify: false,
              );
            }
            _conversationStore.hydrateSessionState(
              sessionMap,
              sessionId: sessionId,
              source: ExecutionApplySource.reconciliation,
              pendingStateSeq: pendingStateSeq,
              applyExecution: sessionId != openSessionId,
            );
          }
        }
        return Session.fromJson(sessionMap);
      }).toList();
      if (isFullList && _conversationStore.backgroundTaskSummaries.epoch == backgroundEpoch) {
        _conversationStore.clearStaleSessionStateNotIn(listedSessionIds);
      }

      return SessionQueryResult(
        sessions: mappedSessions,
        nextCursor: payload['next_cursor']?.toString(),
        hasMore: payload['has_more'] == true,
      );
    }

    _logger.severe(
      '❌ [ConversationCommands] Failed to get sessions'
      '${error == null ? '' : ' code=${error.code ?? 'error'}'}',
    );
    throw StateError('Failed to get sessions from gateway');
  }

  Future<SessionSearchPage> searchSessions({
    required String query,
    int limit = 20,
    String? cursor,
  }) async {
    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'search_sessions',
      payload: {
        'request_id': requestId,
        'query': query,
        'limit': limit,
        if (cursor != null) 'cursor': cursor,
      },
      requestId: requestId,
    );
    if (result == null) {
      throw const SessionSearchException(
        'gateway_unavailable',
        'Conversation search is unavailable.',
      );
    }
    final payload = responsePayload(result);
    final error = responseError(result);
    if (error != null) {
      throw SessionSearchException(
        error.code ?? 'session_search_failed',
        error.message ?? 'Conversation search failed.',
      );
    }
    final deviceId = result['device_id']?.toString();
    final hits = (payload['results'] as List? ?? const []).map((raw) {
      final hit = Map<String, dynamic>.from(raw as Map);
      final session = Map<String, dynamic>.from(hit['session'] as Map);
      if (deviceId != null && session['device_id'] == null) {
        session['device_id'] = deviceId;
      }
      hit['session'] = session;
      return SessionSearchHit.fromJson(hit);
    }).toList();
    return SessionSearchPage(
      hits: hits,
      nextCursor: payload['next_cursor']?.toString(),
      hasMore: payload['has_more'] == true,
    );
  }

  Future<List<DeviceWorkspace>> getWorkspaces() => _workspace.getWorkspaces();

  Future<List<SlashCommandEntry>> searchSlashCommands({
    String? query,
    String? workspaceId,
  }) => _workspace.searchSlashCommands(query: query, workspaceId: workspaceId);

  Future<WorkspaceTreeSnapshot> browseWorkspaceTree({
    String? workspaceId,
    String? path,
  }) => _workspace.browseWorkspaceTree(
    workspaceId: workspaceId,
    path: path,
    sessionId: _conversationStore.currentSessionId,
  );

  Future<WorkspaceFileContent> readWorkspaceFile({
    required String sessionId,
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  }) => _workspace.readWorkspaceFile(
    sessionId: sessionId,
    workspaceId: workspaceId,
    path: path,
    offset: offset,
    limit: limit,
    expectedRevision: expectedRevision,
  );

  Future<DeviceWorkspace> createWorkspace({
    String? path,
    String? name,
    String? description,
  }) => _workspace.createWorkspace(
    path: path,
    name: name,
    description: description,
  );

  Future<DeviceWorkspace> renameWorkspace({
    required String workspaceId,
    required String displayName,
  }) => _workspace.renameWorkspace(
    workspaceId: workspaceId,
    displayName: displayName,
  );

  Future<void> removeWorkspace({required String workspaceId}) => _workspace.removeWorkspace(workspaceId: workspaceId);

  Future<DeviceWorkspace> relocateWorkspace({
    required String workspaceId,
    required String newPath,
  }) => _workspace.relocateWorkspace(
    workspaceId: workspaceId,
    newPath: newPath,
  );

  Future<void> createFolder({required String parentPath, required String name}) =>
      _workspace.createFolder(parentPath: parentPath, name: name);

  Future<void> renameFolder({required String path, required String newName}) =>
      _workspace.renameFolder(path: path, newName: newName);

  Future<void> deleteFolder({required String path}) => _workspace.deleteFolder(path: path);

  Future<WorkspacePolicy> getWorkspacePolicy(String workspacePath) => _workspace.getWorkspacePolicy(workspacePath);

  Future<WorkspacePolicy> setWorkspacePermissionMode({
    required String workspaceId,
    required String workspacePath,
    required WorkspacePermissionMode mode,
    String? sessionId,
  }) => _workspace.setWorkspacePermissionMode(
    workspaceId: workspaceId,
    workspacePath: workspacePath,
    mode: mode,
    sessionId: sessionId,
  );

  Stream<WorkspacePolicy> watchWorkspacePolicy(String workspaceId) => _workspace.watchWorkspacePolicy(workspaceId);

  Future<List<CanonicalEvent>> loadSessionHistory(
    String sessionId, {
    String? anchorEventId,
    HistoryHydrationIntent intent = HistoryHydrationIntent.navigate,
    bool markConversationOpened = false,
  }) => _history.loadSessionHistory(
    sessionId,
    anchorEventId: anchorEventId,
    intent: intent,
    markConversationOpened: markConversationOpened,
  );

  Future<void> querySessionHistory(
    String sessionId, {
    bool conversationOpened = false,
  }) => _history.querySessionHistory(
    sessionId,
    conversationOpened: conversationOpened,
  );

  Future<List<CanonicalEvent>> loadAnchoredSessionHistory(
    String sessionId,
    String anchorEventId,
  ) => _history.loadAnchoredSessionHistory(sessionId, anchorEventId);

  Future<List<CanonicalEvent>> loadOlderSessionHistory(String sessionId) => _history.loadOlderSessionHistory(sessionId);

  Future<List<CanonicalEvent>> loadNewerSessionHistory(String sessionId) => _history.loadNewerSessionHistory(sessionId);

  /// Repairs one running assistant stream through the narrow
  /// `session.stream_state` query.
  ///
  /// Returns the authoritative in-flight snapshot as one canonical event, or
  /// `null` when the Agent answers `absent`, rejects the query, or is
  /// unreachable. `null` is not a failure: the ordering owner keeps its last
  /// good text and waits for the terminal event instead of rebuilding history.
  Future<CanonicalEvent?> readStreamState(String sessionId) async {
    if (!_gateway.isConnected) return null;
    final requestId = generateConversationRequestId();
    final Map<String, dynamic>? result;
    try {
      result = await _gateway.request(
        command: 'session.stream_state',
        payload: {'session_id': sessionId, 'request_id': requestId},
        requestId: requestId,
        timeout: defaultStreamStateTimeout,
      );
    } catch (_) {
      return null;
    }
    if (result == null) return null;
    final payload = Map<String, dynamic>.from(
      result['payload'] as Map? ?? const <String, dynamic>{},
    );
    if (payload['error'] != null || payload['state'] != 'streaming') return null;
    final stream = payload['stream'];
    if (stream is! Map) return null;
    return _mapper.mapLiveEvent({
      'event': stream['type']?.toString() ?? 'thought_stream',
      'payload': {
        ...Map<String, dynamic>.from(stream),
        if (payload['session_id'] != null) 'session_id': payload['session_id'],
        'snapshot': true,
        'status': 'running',
      },
    });
  }

  Future<void> updateSessionTitle(String sessionId, String title) async {
    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'update_session_title',
      payload: {
        'request_id': requestId,
        'session_id': sessionId,
        'title': title,
      },
      requestId: requestId,
    );

    if (result != null && responseError(result) == null) {
      _logger.info(
        '✅ [ConversationCommands] Session title updated: $sessionId',
      );
    } else {
      _logger.severe('❌ [ConversationCommands] Failed to update session title');
    }
  }

  Future<void> deleteSession(String sessionId) async {
    final requestId = generateConversationRequestId();
    final result = await _gateway.request(
      command: 'delete_session',
      payload: {'request_id': requestId, 'session_id': sessionId},
      requestId: requestId,
    );

    if (result != null && responseError(result) == null) {
      _logger.info('✅ [ConversationCommands] Session deleted: $sessionId');
    } else {
      _logger.severe('❌ [ConversationCommands] Failed to delete session');
      throw StateError(
        'The daemon did not confirm deletion of session $sessionId',
      );
    }
  }

  /// Reports that this Client is the device on which the user last used Sanad.
  void reportNotificationDeviceUsed() => _notificationReports.reportDeviceUsed();

  /// Reports one notification item becoming seen or no longer seen.
  void reportNotificationItemSeen({
    required String sessionId,
    required String requestId,
    required String kind,
    required String eventId,
    required bool seen,
  }) => _notificationReports.reportItemSeen(
    sessionId: sessionId,
    requestId: requestId,
    kind: kind,
    eventId: eventId,
    seen: seen,
  );

  Future<void> respondToSuspendedRequest(
    DeviceSuspendedRequest request,
    SuspendedRequestResponse response,
  ) async {
    // Nothing may claim this answer later: an unreachable Agent means no
    // command left, so the caller keeps the request pending and says so.
    if (!_gateway.isConnected) {
      throw StateError('The Agent is not reachable; the response was not sent.');
    }

    final result = await _gateway.request(
      command: 'tool_permission_response',
      requestId: generateConversationRequestId(),
      payload: {
        'session_id': request.sessionId,
        'request_id': request.requestId,
        'allowed': response.allow,
        'scope': response.scope ?? request.scope,
        // A skip is an explicit refusal: the Agent words it differently from a
        // plain deny while never running the tool.
        if (response.decision != null) 'decision': response.decision,
        if (response.comment != null && response.comment!.trim().isNotEmpty) 'comment': response.comment!.trim(),
        if (response.answer != null && response.answer!.trim().isNotEmpty) 'answer': response.answer!.trim(),
        // Secret values are sent exactly as typed and only in this field;
        // they are never logged, cached or projected into the timeline.
        if (response.secretValues != null && response.secretValues!.isNotEmpty) 'secret_values': response.secretValues,
        // Elicitation answers travel only with this response command. Submitted
        // values are included only for an explicit accept, never on dismiss.
        if (response.elicitationAction != null && response.elicitationAction!.isNotEmpty)
          'elicitation_action': response.elicitationAction,
        if (response.elicitationAction == 'accept' &&
            response.elicitationContent != null &&
            response.elicitationContent!.isNotEmpty)
          'elicitation_content': response.elicitationContent,
      },
    );
    final error = responseError(result);
    if (error != null) {
      throw SuspendedAnswerFailure(
        error.message ?? 'The request was not answered.',
        code: error.code,
      );
    }
  }
}
