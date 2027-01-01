import 'dart:async';

import 'package:sanad_client/features/conversations/data/mappers/device_event_mapper.dart';
import 'package:sanad_client/features/conversations/data/mappers/tool_execution_started_mapper.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_record.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_send_now_result.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/stores/device_conversation_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

class ConversationEventHandler {
  static const Set<String> _streamingEvents = {
    'thought_stream',
    'thought',
    'reasoning_stream',
    'reasoning',
    'tool_use',
    'tool_execution_started',
    'tool_result',
    'user_message',
    'background_result',
    'hook_output',
    'step_start',
    'final_answer',
    'stopped',
    'error',
    'thinking',
    'tool_call',
  };
  static const Set<String> _sessionTimelineEvents = {
    'context_compaction.started',
    'context_compaction.completed',
    'context_compaction.failed',
  };
  static const Set<String> _streamChunkEvents = {
    'thought_stream',
    'reasoning_stream',
    'thought',
    'reasoning',
    'thinking',
  };

  final DeviceConfig _device;
  final ConversationCommandGateway _gateway;
  final DeviceConversationStore _conversationStore;
  final DeviceEventMapper _mapper;
  final ConversationLatencyTrace _latencyTrace;
  final Future<void> Function(String sessionId)? _onReplayTailHydrationRequired;
  final Future<void> Function(String sessionId)? _onPendingPermissionsRefreshRequired;
  final Set<String> _pendingPermissionRefreshesInFlight = {};
  final Set<String> _pendingPermissionRefreshRetryPending = {};
  bool _sawToolPermissionResolved = false;
  late final StreamSubscription<Map<String, dynamic>> _eventSubscription;

  ConversationEventHandler({
    required DeviceConfig device,
    required ConversationCommandGateway gateway,
    required DeviceConversationStore conversationStore,
    required DeviceEventMapper mapper,
    Future<void> Function(String sessionId)? onReplayTailHydrationRequired,
    Future<void> Function(String sessionId)? onPendingPermissionsRefreshRequired,
    ConversationLatencyTrace? latencyTrace,
  }) : _device = device,
       _gateway = gateway,
       _conversationStore = conversationStore,
       _mapper = mapper,
       _latencyTrace = latencyTrace ?? ConversationLatencyTrace.instance,
       _onReplayTailHydrationRequired = onReplayTailHydrationRequired,
       _onPendingPermissionsRefreshRequired = onPendingPermissionsRefreshRequired {
    _eventSubscription = _gateway.events.listen(handleIncomingEvent);
  }

  void handleIncomingEvent(Map<String, dynamic> event) {
    final payload = event['payload'] as Map<String, dynamic>? ?? {};
    final explicitRequestId = event['request_id'] as String? ?? payload['request_id'] as String?;
    final requestId = explicitRequestId ?? payload['id'] as String?;
    final runId = payload['run_id'] as String?;

    final deviceId = event['device_id'];
    if (deviceId != null && (deviceId is! String || !_device.representsDeviceId(deviceId))) {
      return;
    }

    final eventType = event['event'] as String? ?? payload['type'] as String?;
    final eventSessionId = event['session_id'] as String? ?? payload['session_id'] as String?;
    final runtimeStatus = payload['status'] as String?;

    if (_latencyTrace.enabled) {
      if (eventType == 'user_message') {
        _latencyTrace.recordUserMessageEcho(
          requestId: requestId,
          sessionId: eventSessionId,
        );
      } else if (eventType != null && _streamChunkEvents.contains(eventType)) {
        _latencyTrace.recordStreamChunk(eventSessionId, runId: runId);
      }
    }

    if (eventType == 'session.stream_state_result') {
      // Reply to the ordering owner's narrow repair query. It is consumed by
      // that owner alone and must never become a timeline row.
      return;
    }

    if (eventType == 'session.execution_state_changed') {
      _conversationStore.applyExecutionPayload(
        payload,
        expectedSessionId: eventSessionId,
      );
      return;
    }

    if (eventType == 'session.pending_steer_send_now_result') {
      try {
        _conversationStore.applyPendingSteerSendNowResult(
          PendingSteerSendNowResult.fromJson({
            ...payload,
            if (eventSessionId != null) 'session_id': eventSessionId,
            if (payload['request_id'] == null && requestId != null)
              'request_id': requestId,
          }),
        );
      } on FormatException {
        // Additive result events from a newer daemon must not corrupt state on
        // an older or partially updated client.
      }
      return;
    }

    if (eventType == 'session.pending_steer_changed') {
      try {
        _conversationStore.applyPendingSteer(
          PendingSteerRecord.fromJson({
            ...payload,
            if (eventSessionId != null) 'session_id': eventSessionId,
          }),
        );
      } on FormatException {
        // A malformed lifecycle event must not corrupt the current projection.
      }
      return;
    }

    if (eventType == 'session.stop_draft_recovery') {
      try {
        _conversationStore.applyStopRecovery(
          StopDraftRecovery.fromJson({
            ...payload,
            if (eventSessionId != null) 'session_id': eventSessionId,
          }),
        );
      } on FormatException {
        // Recovery remains durable on the daemon and can be requested again.
      }
      return;
    }

    if (eventType == 'session.pending_steer_cancel_result') {
      final targetRequestId = payload['target_request_id']?.toString();
      final outcome = payload['outcome']?.toString() ?? '';
      if (targetRequestId != null) {
        _conversationStore.applyPendingSteerCancelOutcome(
          targetRequestId,
          outcome,
        );
      }
      return;
    }

    if (eventType == 'session.queued_message_changed' ||
        eventType == 'session.queued_message_delete_result' ||
        eventType == 'session.queued_message_steer_result') {
      final targetRequestId = payload['target_request_id']?.toString();
      final outcome = eventType == 'session.queued_message_changed'
          ? payload['state']?.toString()
          : payload['outcome']?.toString();
      if (targetRequestId != null &&
          {
            'deleted',
            'cancelled',
            'already_removed',
            'already_processed',
            'promoted',
          }.contains(outcome)) {
        _conversationStore.removeQueuedMessage(targetRequestId);
      } else if (targetRequestId != null) {
        _conversationStore.applyQueueMutationOutcome(
          targetRequestId,
          outcome ?? 'unknown',
        );
      }
      return;
    }

    if (eventType == 'session.turn_replay_result') {
      final targetRequestId = payload['target_request_id']?.toString();
      if (payload['outcome'] == 'accepted' &&
          eventSessionId != null &&
          targetRequestId != null &&
          targetRequestId.isNotEmpty) {
        final targetTurnId = payload['target_turn_id']?.toString();
        final targetMessageId = payload['target_message_id']?.toString();
        final applied = _conversationStore.applyTurnReplayAccepted(
          sessionId: eventSessionId,
          targetRequestId: targetRequestId,
          targetTurnId: targetTurnId,
          targetRunId: payload['target_run_id']?.toString(),
          targetMessageId: targetMessageId,
        );
        final reconcileTail = _onReplayTailHydrationRequired;
        if (!applied && reconcileTail != null) {
          unawaited(reconcileTail(eventSessionId));
        }
      }
      return;
    }

    if (eventType == 'session.compact_result') {
      // Command acknowledgement only; lifecycle tiles come from
      // context_compaction.started/completed/failed events.
      return;
    }

    if (eventType == 'session_preferences_updated') {
      final routePayload = <String, dynamic>{
        ...payload,
        if (eventSessionId != null) 'session_id': eventSessionId,
      };
      final result = _conversationStore.applyRoutePayload(
        routePayload,
        expectedSessionId: eventSessionId,
      );
      if (result.changed &&
          result.current.source == SessionRouteSource.autoFailover &&
          _conversationStore.shouldAcceptStreamingEvent(eventSessionId)) {
        final canonical = _mapper.mapLiveEvent({
          'event': 'session_route_transition',
          'payload': routePayload,
        });
        if (canonical != null) _conversationStore.apply(canonical);
      }
      return;
    }

    if (eventType == 'session_route_transition') {
      final routePayload = <String, dynamic>{
        ...payload,
        if (eventSessionId != null) 'session_id': eventSessionId,
      };
      final result = _conversationStore.applyRoutePayload(
        routePayload,
        expectedSessionId: eventSessionId,
      );
      if (result.accepted && _conversationStore.shouldAcceptStreamingEvent(eventSessionId)) {
        final canonical = _mapper.mapLiveEvent({
          'event': 'session_route_transition',
          'payload': routePayload,
        });
        if (canonical != null) _conversationStore.apply(canonical);
      }
      return;
    }

    if (eventType == 'tool_execution_started') {
      if (eventSessionId != null &&
          !_conversationStore.shouldAcceptStreamingEvent(eventSessionId)) {
        return;
      }
      final canonical = toolExecutionStartedEvent(
        payload,
        sessionId: eventSessionId,
        runId: runId,
      );
      if (canonical != null) _conversationStore.apply(canonical);
      return;
    }

    if (eventType == 'tool_permission_request') {
      if (eventSessionId != null) {
        _conversationStore.setPendingSuspendedRequest(
          DeviceSuspendedRequest.fromJson({
            ...payload,
            'session_id': eventSessionId,
            if (payload['created_at'] == null && event['created_at'] != null)
              'created_at': event['created_at'],
          }),
        );
      }
      return;
    }

    if (eventType == 'tool_permission_resolved') {
      _sawToolPermissionResolved = true;
      if (eventSessionId != null) {
        _conversationStore.clearPendingSuspendedRequestForSession(
          eventSessionId,
          requestId: requestId,
          resumeAwaitingTask: true,
        );
      }
      return;
    }

    final createdSessionId = payload['session_id'] as String? ?? payload['id'] as String?;
    if (eventType == 'session_created' && createdSessionId != null) {
      if (!_conversationStore.adoptCreatedSession(
        createdSessionId: createdSessionId,
        requestId: requestId,
      )) {
        return;
      }
    }

    if (_streamingEvents.contains(eventType) || _sessionTimelineEvents.contains(eventType)) {
      if (!_conversationStore.shouldAcceptStreamingEvent(eventSessionId)) {
        return;
      }
    }

    if (eventType == 'error') {
      _conversationStore.removeThinkingByRunId(runId);
      _conversationStore.removeQueuedMessagesForSession(eventSessionId);
    }

    if (eventType == 'stopped') {
      _conversationStore.noteStreamTerminal(
        sessionId: eventSessionId,
        modelStepId: payload['model_step_id']?.toString(),
        runId: runId,
        turnTerminal: true,
      );
      _conversationStore.removeRunningThinkingStep(
        modelStepId: payload['model_step_id']?.toString(),
        runId: runId,
        sessionId: eventSessionId,
      );
      if (runId != null && runId.isNotEmpty) {
        _conversationStore.cancelRunningToolsForRun(
          runId: runId,
          sessionId: eventSessionId,
        );
      }
      if (eventSessionId != null) {
        final keptRequestIds = payload['kept_request_ids'];
        if (keptRequestIds is List) {
          // A stop that keeps background-owned cards names them; everything
          // else in the session is terminal.
          _conversationStore.retainPendingSuspendedRequestsForSession(
            eventSessionId,
            {for (final id in keptRequestIds) id.toString()},
          );
        } else {
          _conversationStore.clearPendingSuspendedRequestForSession(
            eventSessionId,
            requestId: requestId,
          );
        }
      }
      _conversationStore.clearRuntimeNotice(
        sessionId: eventSessionId,
        requestId: requestId,
        executionRevision: (payload['execution_revision'] as num?)?.toInt(),
      );
      _applyStoppedReply(payload, eventSessionId);
      return;
    }

    if (eventType == 'session.runtime_notice') {
      _conversationStore.removeRunningThinkingForSession(eventSessionId);
      if (eventSessionId != null && runtimeStatus != 'cleared') {
        _conversationStore.setRuntimeNotice(
          RuntimeNotice.fromJson({
            ...payload,
            if (!payload.containsKey('session_id')) 'session_id': eventSessionId,
          }),
        );
      } else if (eventSessionId != null) {
        _conversationStore.clearRuntimeNotice(
          sessionId: eventSessionId,
          requestId: requestId,
          executionRevision: (payload['execution_revision'] as num?)?.toInt(),
        );
      }
      return;
    }

    if (eventType == 'session.runtime_notice_cleared') {
      _conversationStore.removeRunningThinkingForSession(eventSessionId);
      _conversationStore.clearRuntimeNotice(
        sessionId: eventSessionId,
        requestId: requestId,
        executionRevision: (payload['execution_revision'] as num?)?.toInt(),
      );
      return;
    }

    final canonical = _mapper.mapLiveEvent(event);
    if (canonical != null) {
      _conversationStore.apply(canonical);
      if (eventType == 'final_answer' || eventType == 'error') {
        if (eventSessionId != null) {
          _conversationStore.clearPendingSuspendedRequestForSession(
            eventSessionId,
            // A final answer's payload id identifies the message, not a request.
            requestId: eventType == 'final_answer' ? explicitRequestId : requestId,
          );
        }
      } else if (eventType == 'tool_result' &&
          !_sawToolPermissionResolved &&
          eventSessionId != null &&
          _conversationStore.attentionStateFor(eventSessionId).pendingSuspendedRequests.isNotEmpty) {
        _requestPendingPermissionsRefresh(eventSessionId);
      }
    } else if (eventType == 'stopped' || eventType == 'error') {
      if (eventType == 'error') {
        // An error the mapper cannot express still ends the turn's streams.
        _conversationStore.noteStreamTerminal(
          sessionId: eventSessionId,
          runId: runId,
          turnTerminal: true,
        );
      }
      if (runId != null && runId.isNotEmpty) {
        _conversationStore.removeThinkingByRunId(runId);
      } else if (eventType == 'stopped') {
        _conversationStore.removeRunningThinkingForSession(eventSessionId);
      }
      if (eventType == 'error') {
        if (eventSessionId != null) {
          _conversationStore.clearPendingSuspendedRequestForSession(
            eventSessionId,
            requestId: requestId,
          );
        }
      }
    }
  }

  /// Renders the answer a user's Stop kept, carried by the same stop
  /// acknowledgement, so every device shows the text that was already on
  /// screen as a stopped reply without another request. An older Agent sends
  /// no `stopped_reply` and nothing changes.
  void _applyStoppedReply(
    Map<String, dynamic> payload,
    String? eventSessionId,
  ) {
    final raw = payload['stopped_reply'];
    if (raw is! Map) return;
    final reply = raw.cast<String, dynamic>();
    final content = reply['content']?.toString() ?? '';
    if (content.isEmpty) return;
    final canonical = _mapper.mapLiveEvent({
      'type': 'final_answer',
      'content': content,
      'status': 'done',
      if (eventSessionId != null) 'session_id': eventSessionId,
      if (reply['message_id'] != null) 'message_id': reply['message_id'],
      if (reply['turn_id'] != null) 'turn_id': reply['turn_id'],
      if (reply['run_id'] != null) 'run_id': reply['run_id'],
      if (reply['model_step_id'] != null)
        'model_step_id': reply['model_step_id'],
      'timestamp': reply['timestamp'] ?? reply['created_at'],
      'metadata': {...reply, 'stopped': true},
    });
    if (canonical != null) _conversationStore.apply(canonical);
  }

  void _requestPendingPermissionsRefresh(String sessionId) {
    final refresh = _onPendingPermissionsRefreshRequired;
    if (refresh == null) return;
    if (!_pendingPermissionRefreshesInFlight.add(sessionId)) {
      _pendingPermissionRefreshRetryPending.add(sessionId);
      return;
    }
    unawaited(_runPendingPermissionsRefresh(sessionId, refresh, isRetry: false));
  }

  Future<void> _runPendingPermissionsRefresh(
    String sessionId,
    Future<void> Function(String sessionId) refresh, {
    required bool isRetry,
  }) async {
    try {
      await refresh(sessionId);
    } catch (_) {
      // Best-effort refresh: never clear pending cards on failure.
    } finally {
      _pendingPermissionRefreshesInFlight.remove(sessionId);
      final retryPending = _pendingPermissionRefreshRetryPending.remove(sessionId);
      if (retryPending &&
          !isRetry &&
          !_sawToolPermissionResolved &&
          _conversationStore.attentionStateFor(sessionId).pendingSuspendedRequests.isNotEmpty) {
        _pendingPermissionRefreshesInFlight.add(sessionId);
        unawaited(_runPendingPermissionsRefresh(sessionId, refresh, isRetry: true));
      }
    }
  }

  void resetPermissionResolutionObservation() {
    _sawToolPermissionResolved = false;
    _pendingPermissionRefreshRetryPending.clear();
  }

  void dispose() {
    _pendingPermissionRefreshRetryPending.clear();
    unawaited(_eventSubscription.cancel());
  }
}
