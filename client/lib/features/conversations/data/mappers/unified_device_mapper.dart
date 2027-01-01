import 'package:sanad_client/features/conversations/data/mappers/device_event_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/llm_usage_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/compaction_event_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';
import 'package:sanad_client/utils/wire_instant.dart';

/// Maps standardized agent events (live Redis stream + persisted history rows) into
/// `CanonicalEvent`s.
///
/// The server never merges tool_use + tool_result — that happens in
/// `ConversationState` via upsert-by-id. Both events therefore map to the same
/// canonical id (`tool_<tool_call_id>`) so state can fold them together.
class UnifiedDeviceMapper implements DeviceEventMapper {
  @override
  CanonicalEvent? mapLiveEvent(Map<String, dynamic> event) {
    final payload = event['payload'];
    // Support both the raw Redis shape (`{type, ...}`) and the Socket.IO
    // envelope shape (`{event, payload: {...}}`) so clients can feed us either.
    final type = event['event'] as String?;
    final data = <String, dynamic>{
      if (payload is Map) ...payload.cast<String, dynamic>(),
      ...event.cast<String, dynamic>(),
    };
    if (type != null) data['type'] = type;
    return _toCanonical(data);
  }

  @override
  List<CanonicalEvent> mapHistory(List<dynamic> history) {
    final List<CanonicalEvent> events = [];
    for (final raw in history) {
      if (raw is! Map) continue;
      final row = raw.cast<String, dynamic>();
      final canonical = _historyRowToCanonical(row);
      if (canonical != null) events.add(canonical);
    }
    return events;
  }

  /// History rows come from the agent-owned conversation store via the gateway as
  /// `{id, sender, type, content, metadata, created_at}`.
  CanonicalEvent? _historyRowToCanonical(Map<String, dynamic> row) {
    final type = row['type'] as String?;
    final metadata = (row['metadata'] as Map?)?.cast<String, dynamic>() ?? {};
    final startedAtTimestamp = _extractTimestamp(row['started_at'] ?? metadata['started_at']);
    final terminalAtTimestamp = _extractTimestamp(row['terminal_at'] ?? metadata['terminal_at']);
    final createdAtTimestamp = _extractTimestamp(row['created_at']);
    final timestamp = switch (type) {
      'tool_use' => startedAtTimestamp ?? createdAtTimestamp ?? DateTime.now(),
      'tool_result' => terminalAtTimestamp ?? createdAtTimestamp ?? DateTime.now(),
      _ => createdAtTimestamp ?? startedAtTimestamp ?? DateTime.now(),
    };
    final toolMetadata = (metadata['tool'] is Map) ? (metadata['tool'] as Map).cast<String, dynamic>() : null;
    final canonicalFields = <String, dynamic>{
      'request_id': row['request_id'] ?? metadata['request_id'],
      'message_id': row['message_id'] ?? metadata['message_id'],
      'turn_id': row['turn_id'] ?? metadata['turn_id'],
      'input_kind': row['input_kind'] ?? metadata['input_kind'],
      'history_status': row['history_status'] ?? metadata['history_status'],
      'replay_eligible': row['replay_eligible'] ?? metadata['replay_eligible'],
      'history_revision': row['history_revision'] ?? metadata['history_revision'],
      'session_id': row['session_id'] ?? metadata['session_id'],
      'run_id': row['run_id'] ?? metadata['run_id'],
      'model_step_id': row['model_step_id'] ?? metadata['model_step_id'],
      'tool_call_id': row['tool_call_id'] ?? metadata['tool_call_id'],
      'model': row['model'] ?? metadata['model'],
      'model_display': row['model_display'] ?? metadata['model_display'],
      'provider': row['provider'] ?? metadata['provider'],
      'usage': row['usage'] ?? metadata['usage'],
      'context_usage': row['context_usage'] ?? metadata['context_usage'],
      'runtime_ms': row['runtime_ms'] ?? metadata['runtime_ms'],
      'context_tokens': row['context_tokens'] ?? metadata['context_tokens'],
      'thinking_mode': row['thinking_mode'] ?? metadata['thinking_mode'],
      'reasoning_level': row['reasoning_level'] ?? metadata['reasoning_level'],
      'event_id': row['event_id'] ?? metadata['event_id'] ?? row['id'],
      'source': row['source'] ?? metadata['source'],
      'previous_provider_instance_id':
          row['previous_provider_instance_id'] ?? metadata['previous_provider_instance_id'],
      'provider_instance_id': row['provider_instance_id'] ?? metadata['provider_instance_id'],
      'model_id': row['model_id'] ?? metadata['model_id'],
      'route_revision': row['route_revision'] ?? metadata['route_revision'],
      'reason': row['reason'] ?? metadata['reason'],
      'generation': row['generation'] ?? metadata['generation'],
      'revision': row['revision'] ?? metadata['revision'],
      'started_at': row['started_at'] ?? metadata['started_at'],
      'terminal_at': row['terminal_at'] ?? metadata['terminal_at'],
      'cleanup_outcome': row['cleanup_outcome'] ?? metadata['cleanup_outcome'],
      // The durable background task block of a moved call (Plan 252): the
      // Agent attaches it to the first history row, and it must survive the
      // history decode exactly like it does the live one.
      'background': row['background'] ?? metadata['background'],
      'background_move': row['background_move'] ?? metadata['background_move'],
      'previous_provider_display_name':
          row['previous_provider_display_name'] ?? metadata['previous_provider_display_name'],
      'provider_display_name': row['provider_display_name'] ?? metadata['provider_display_name'],
      'attachments': row['attachments'] ?? metadata['attachments'],
      'replies_to_message_id': row['replies_to_message_id'] ?? metadata['replies_to_message_id'],
      'title': row['title'] ?? metadata['title'],
      'message': row['message'] ?? metadata['message'],
      'provider_message': row['provider_message'] ?? metadata['provider_message'],
      'retryable': row['retryable'] ?? metadata['retryable'],
      'actions': row['actions'] ?? metadata['actions'],
    };
    final historyStructuredFields = switch (type) {
      'tool_use' => <String, dynamic>{
        'tool': row['tool'] ?? _historyToolName(metadata['tool']) ?? toolMetadata,
        'input': row['input'] ?? metadata['input'] ?? toolMetadata?['input'],
        'workspace_relative_path': row['workspace_relative_path'],
        'status': row['status'] ?? metadata['status'],
        if (row['execution_started'] != null)
          'execution_started': row['execution_started'],
      },
      'tool_result' => <String, dynamic>{
        'tool': row['tool'] ?? _historyToolName(metadata['tool']) ?? toolMetadata,
        'input': row['input'] ?? metadata['input'] ?? toolMetadata?['input'],
        'output': row['output'] ?? metadata['output'] ?? toolMetadata?['output'] ?? row['content'],
        if (row['isError'] != null || metadata['isError'] != null) 'isError': row['isError'] ?? metadata['isError'],
        'status': row['status'] ?? metadata['status'],
        'provider_instance_id': row['provider_instance_id'] ?? metadata['provider_instance_id'],
        'model_id': row['model_id'] ?? metadata['model_id'],
        'media': row['media'] ?? metadata['media'],
        if (row['toolResult'] != null || metadata['toolResult'] != null)
          'toolResult': row['toolResult'] ?? metadata['toolResult'],
        if (row['tool_result'] != null || metadata['tool_result'] != null)
          'tool_result': row['tool_result'] ?? metadata['tool_result'],
        if (row['errorCode'] != null || metadata['errorCode'] != null)
          'errorCode': row['errorCode'] ?? metadata['errorCode'],
        if (row['displayError'] != null || metadata['displayError'] != null)
          'displayError': row['displayError'] ?? metadata['displayError'],
        if (row['background'] is Map) 'background': row['background'],
      },
      'tool_call' => <String, dynamic>{
        'tool': row['tool'] ?? toolMetadata ?? _historyToolName(metadata['tool']),
        'input': row['input'] ?? metadata['input'] ?? toolMetadata?['input'],
        'output': row['output'] ?? metadata['output'] ?? toolMetadata?['output'],
        'status': row['status'] ?? metadata['status'],
      },
      'plan' => <String, dynamic>{'plan': row['plan'] ?? metadata['plan']},
      'context_compaction.started' ||
      'context_compaction.completed' ||
      'context_compaction.failed' => <String, dynamic>{
        'compaction_id': row['compaction_id'] ?? metadata['compaction_id'],
        'trigger': row['trigger'] ?? metadata['trigger'],
        'status': row['status'] ?? metadata['status'],
        'operation_status': row['operation_status'] ?? metadata['operation_status'],
        'started_at': row['started_at'] ?? metadata['started_at'],
        'completed_at': row['completed_at'] ?? metadata['completed_at'],
        'failure_reason':
            row['failure_reason'] ?? row['failureReason'] ?? metadata['failure_reason'] ?? metadata['failureReason'],
        'failure_stage':
            row['failure_stage'] ?? row['failureStage'] ?? metadata['failure_stage'] ?? metadata['failureStage'],
        'failure_cause':
            row['failure_cause'] ?? row['failureCause'] ?? metadata['failure_cause'] ?? metadata['failureCause'],
        'context_window_tokens': row['context_window_tokens'] ?? metadata['context_window_tokens'],
        'auto_threshold_tokens': row['auto_threshold_tokens'] ?? metadata['auto_threshold_tokens'],
        'estimated_request_tokens_before':
            row['estimated_request_tokens_before'] ?? metadata['estimated_request_tokens_before'],
        'estimated_request_tokens_after':
            row['estimated_request_tokens_after'] ?? metadata['estimated_request_tokens_after'],
        'before_measurement_kind': row['before_measurement_kind'] ?? metadata['before_measurement_kind'],
        'provider_confirmed_request_tokens_after':
            row['provider_confirmed_request_tokens_after'] ?? metadata['provider_confirmed_request_tokens_after'],
        'retained_tail_tokens': row['retained_tail_tokens'] ?? metadata['retained_tail_tokens'],
        'duration_ms': row['duration_ms'] ?? metadata['duration_ms'],
      },
      _ => const <String, dynamic>{},
    };

    final flattened = <String, dynamic>{
      'type': type,
      'content': row['content'],
      'timestamp': WireInstant.encode(timestamp),
      ...canonicalFields,
      ...historyStructuredFields,
      'metadata': metadata,
    };
    return _toCanonical(flattened);
  }

  CanonicalEvent? _toCanonical(Map<String, dynamic> event) {
    final type = event['type'] as String?;
    final timestamp = _extractTimestamp(event['timestamp']) ??
        _extractTimestamp(event['created_at']) ??
        DateTime.now();
    final runId = event['run_id'] as String?;
    final modelStepId = _stringId(event['model_step_id']);
    final toolCallId = _stringId(event['tool_call_id']);
    final eventId = _stringId(event['event_id']);
    final requestId = event['request_id']?.toString();
    final sessionId = event['session_id'] as String?;
    final status = _extractStatus(event['status']);
    final text = _extractText(event);
    final metadata = _extractMetadata(event);
    final model = event['model']?.toString();
    final modelDisplay = event['model_display']?.toString();
    final provider = event['provider']?.toString();
    final usage = event['usage'];
    final rawContextUsage = event['context_usage'];
    final contextUsage = rawContextUsage is Map
        ? LlmUsageSnapshot.fromJson(Map<String, dynamic>.from(rawContextUsage))
        : null;
    final rawRuntimeMs = event['runtime_ms'] is num ? (event['runtime_ms'] as num).toInt() : null;
    final derivedRuntimeMs =
        rawRuntimeMs ??
        (() {
          final startedAt = WireInstant.tryParse(event['started_at']);
          final terminalAt = WireInstant.tryParse(event['terminal_at']);
          if (startedAt != null && terminalAt != null) {
            final diff = terminalAt.difference(startedAt).inMilliseconds;
            return diff >= 0 ? diff : null;
          }
          return null;
        })();
    final runtimeMs = derivedRuntimeMs;
    final contextTokens = event['context_tokens'] is num ? (event['context_tokens'] as num).toInt() : null;
    final thinkingMode = event['thinking_mode']?.toString();
    final reasoningLevel = event['reasoning_level']?.toString();
    final streamSeq = _intOrNull(event['stream_seq']);
    final isSnapshot = event['snapshot'] == true;

    switch (type) {
      case 'background_result':
        return _backgroundResultEvent(
          metadata: metadata,
          text: text,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          eventId: eventId,
        );

      case 'hook_output':
        return _hookOutputEvent(
          metadata: metadata,
          text: text,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          eventId: eventId,
        );

      case 'user_message':
      // Legacy rows persisted as 'text' before the refactor.
      case 'text':
        if (metadata?['origin_kind']?.toString().trim() == 'background_result') {
          return _backgroundResultEvent(
            metadata: metadata,
            text: text,
            timestamp: timestamp,
            sessionId: sessionId,
            runId: runId,
            eventId: eventId,
          );
        }
        if (metadata?['origin_kind']?.toString().trim() == 'hook') {
          return _hookOutputEvent(
            metadata: metadata,
            text: text,
            timestamp: timestamp,
            sessionId: sessionId,
            runId: runId,
            eventId: eventId,
          );
        }
        return CanonicalEvent(
          id:
              eventId ??
              (requestId != null && requestId.isNotEmpty
                  ? 'user_$requestId'
                  : 'user_${timestamp.millisecondsSinceEpoch}_${text.hashCode}'),
          kind: EventKind.userMessage,
          status: EventStatus.done,
          text: text,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          eventId: eventId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
        );

      case 'thinking':
      case 'thought_stream':
        if (text.isEmpty) return null;
        return CanonicalEvent(
          id: _thinkingId(modelStepId, runId, eventId, timestamp),
          kind: EventKind.thinking,
          status: status ?? EventStatus.running,
          text: text,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          modelStepId: modelStepId,
          eventId: eventId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
          streamSeq: streamSeq,
          isSnapshot: isSnapshot,
        );

      case 'reasoning_stream':
        // A numbered whitespace-only reasoning chunk is a real step of its
        // stream: the producer already allocated its ordinal, so dropping it
        // would turn a contiguous stream into a permanent gap. An unnumbered
        // one keeps the previous behavior and never creates a bubble.
        if (text.isEmpty || (streamSeq == null && text.trim().isEmpty)) {
          return null;
        }
        return CanonicalEvent(
          id: _reasoningId(modelStepId, runId, eventId, timestamp),
          kind: EventKind.reasoning,
          status: status ?? EventStatus.running,
          text: text,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          modelStepId: modelStepId,
          eventId: eventId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
          streamSeq: streamSeq,
          isSnapshot: isSnapshot,
        );

      case 'thought':
        return CanonicalEvent(
          id: _thinkingId(modelStepId, runId, eventId, timestamp),
          kind: EventKind.thinking,
          status: EventStatus.done,
          text: text,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          modelStepId: modelStepId,
          eventId: eventId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
        );

      case 'reasoning':
        if (text.trim().isEmpty) return null;
        return CanonicalEvent(
          id: _reasoningId(modelStepId, runId, eventId, timestamp),
          kind: EventKind.reasoning,
          status: EventStatus.done,
          text: text,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          modelStepId: modelStepId,
          eventId: eventId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
        );

      case 'stopped':
        return null;

      case 'step_start':
        // Purely a "Thinking..." placeholder — ignored so it never creates a
        // separate bubble; the first thought_stream chunk will create one.
        return null;

      case 'tool_use':
        return CanonicalEvent(
          id: _toolId(toolCallId, eventId, timestamp),
          kind: EventKind.toolCall,
          status: status ?? EventStatus.running,
          text: text,
          tool: {
            'name': event['tool'] ?? 'Unknown Tool',
            'input': event['input'],
            if (event['workspace_relative_path'] is String)
              'workspace_relative_path': event['workspace_relative_path'],
            if (event['execution_started'] == true) 'execution_started': true,
          },
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          modelStepId: modelStepId,
          toolCallId: toolCallId,
          eventId: eventId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
        );

      case 'tool_result':
        final rawToolResult =
            event['toolResult'] ?? event['tool_result'] ?? metadata?['toolResult'] ?? metadata?['tool_result'];
        final toolResult = rawToolResult is Map ? Map<String, dynamic>.from(rawToolResult) : null;
        String? typedResultText;
        if (toolResult != null && toolResult['blocks'] is List) {
          final blocks = toolResult['blocks'] as List;
          final textParts = <String>[];
          for (final b in blocks) {
            if (b is Map && b['type'] == 'text' && b['text'] != null) {
              final t = b['text'].toString();
              if (t.isNotEmpty) textParts.add(t);
            }
          }
          if (textParts.isNotEmpty) {
            typedResultText = textParts.join('\n');
          }
        }
        final rawOutput = event['output'];
        final rawInput = event['input'] ?? metadata?['input'];
        final explicitStatus = _extractStatus(event['status']);
        final isCancelled = explicitStatus == EventStatus.cancelled || event['status']?.toString() == 'cancelled';
        final toolResultIsError = toolResult?['isError'] == true || toolResult?['errorCode'] != null;
        final isError =
            !isCancelled &&
            (event['isError'] == true ||
                explicitStatus == EventStatus.error ||
                event['status']?.toString() == 'error' ||
                event['status']?.toString() == 'failed' ||
                toolResultIsError ||
                event['errorCode'] != null);

        final resolvedOutput = (rawOutput != null && rawOutput is String && rawOutput.isNotEmpty)
            ? rawOutput
            : (typedResultText != null && typedResultText.isNotEmpty
                  ? typedResultText
                  : (text.isNotEmpty ? text : rawOutput));
        final resolvedText = (typedResultText != null && typedResultText.isNotEmpty)
            ? typedResultText
            : (isError ? text : '');

        return CanonicalEvent(
          id: _toolId(toolCallId, eventId, timestamp),
          kind: EventKind.toolCall,
          status: isCancelled ? EventStatus.cancelled : (isError ? EventStatus.error : EventStatus.done),
          text: resolvedText,
          tool: {
            'name': event['tool'] ?? '',
            if (rawInput != null) 'input': rawInput,
            if (resolvedOutput != null) 'output': resolvedOutput,
            'isError': isError,
            if (event['media'] is Map) 'media': Map<String, dynamic>.from(event['media'] as Map),
            if (toolResult != null) 'toolResult': toolResult,
            if (toolResult?['errorCode'] != null || event['errorCode'] != null)
              'errorCode': toolResult?['errorCode'] ?? event['errorCode'],
            if (event['displayError'] is String)
              'displayError': event['displayError'],
          },
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          modelStepId: modelStepId,
          toolCallId: toolCallId,
          eventId: eventId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
        );

      case 'tool_call':
        final tool = (event['tool'] as Map?)?.cast<String, dynamic>();
        return CanonicalEvent(
          id: _toolId(toolCallId, eventId, timestamp),
          kind: EventKind.toolCall,
          status: status ?? EventStatus.running,
          text: text,
          tool: {
            'name': tool?['name'] ?? event['tool'] ?? 'Unknown Tool',
            'input': tool?['input'] ?? event['input'],
            'output': tool?['output'] ?? event['output'],
          },
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          toolCallId: toolCallId,
          eventId: eventId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
        );

      case 'final_answer':
        return CanonicalEvent(
          id: 'answer_${modelStepId ?? runId ?? eventId ?? timestamp.millisecondsSinceEpoch}',
          kind: EventKind.finalAnswer,
          status: EventStatus.done,
          text: text,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          modelStepId: modelStepId,
          eventId: eventId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
        );

      case 'plan':
        final planData = event['plan'];
        return CanonicalEvent(
          id: 'plan_${runId ?? timestamp.millisecondsSinceEpoch}',
          kind: EventKind.plan,
          status: EventStatus.done,
          text: text,
          plan: planData is Map ? planData.cast<String, dynamic>() : null,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
        );

      case 'failed_turn':
        final failedMetadata = _failedTurnMetadata(event, metadata);
        final failedMessageId = _stringId(
          event['message_id'] ?? failedMetadata['message_id'],
        );
        final failedMessage = failedMetadata['message']?.toString().trim() ?? '';
        return CanonicalEvent(
          id: failedMessageId ?? eventId ?? 'failed_turn_${timestamp.millisecondsSinceEpoch}',
          kind: EventKind.error,
          status: EventStatus.error,
          text: failedMessage.isNotEmpty ? failedMessage : text,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          eventId: eventId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: failedMetadata,
        );

      case 'error':
        return CanonicalEvent(
          id: 'error_${runId ?? timestamp.millisecondsSinceEpoch}',
          kind: EventKind.error,
          status: EventStatus.error,
          text: text,
          timestamp: timestamp,
          sessionId: sessionId,
          runId: runId,
          model: model,
          modelDisplay: modelDisplay,
          provider: provider,
          usage: usage,
          contextUsage: contextUsage,
          runtimeMs: runtimeMs,
          contextTokens: contextTokens,
          thinkingMode: thinkingMode,
          reasoningLevel: reasoningLevel,
          metadata: metadata,
        );

      case 'context_compaction.started':
      case 'context_compaction.completed':
      case 'context_compaction.failed':
        return _mapCompactionEvent(event, timestamp);

      case 'session.forked':
        return CanonicalEvent(
          id: eventId ?? 'fork_${sessionId ?? timestamp.microsecondsSinceEpoch}',
          kind: EventKind.informational,
          status: EventStatus.done,
          text: text.isNotEmpty ? text : 'Conversation forked',
          timestamp: timestamp,
          sessionId: sessionId,
          eventId: eventId,
          metadata: {
            ...?metadata,
            'informational': true,
            'informational_kind': 'session_fork',
          },
        );

      case 'session_route_transition':
        final snapshot = SessionRouteSnapshot.fromJson(event);
        return CanonicalEvent(
          id: snapshot.logicalEventId,
          kind: EventKind.informational,
          status: EventStatus.done,
          text: text.isNotEmpty ? text : snapshot.informationalText,
          timestamp: snapshot.updatedAt ?? timestamp,
          sessionId: snapshot.sessionId,
          model: snapshot.model,
          provider: snapshot.providerInstanceId,
          metadata: {
            ...?metadata,
            'informational': true,
            'event_id': snapshot.eventId,
            'route_revision': snapshot.routeRevision,
            'source': 'auto_failover',
          },
        );

      default:
        return null;
    }
  }

  CanonicalEvent? _mapCompactionEvent(
    Map<String, dynamic> event,
    DateTime timestamp,
  ) {
    final snapshot = CompactionEventSnapshot.fromJson(event);
    final tokensAfterCompaction = snapshot.providerConfirmedRequestTokensAfter ?? snapshot.estimatedRequestTokensAfter;
    final contextUsage =
        snapshot.status == EventStatus.done &&
            tokensAfterCompaction != null &&
            snapshot.contextWindowTokens != null
        ? LlmUsageSnapshot(
            inputTokens: tokensAfterCompaction,
            contextWindowTokens: snapshot.contextWindowTokens,
            modelId: event['model_id']?.toString(),
            providerInstanceId: event['provider_instance_id']?.toString(),
            observedAt: snapshot.completedAt ?? timestamp,
          )
        : null;
    return CanonicalEvent(
      id: snapshot.logicalEventId,
      kind: EventKind.informational,
      status: snapshot.status,
      text: snapshot.timelineLabel,
      timestamp: snapshot.completedAt ?? snapshot.startedAt ?? timestamp,
      sessionId: snapshot.sessionId,
      eventId: event['event_id']?.toString() ?? 'context_compaction:${snapshot.compactionId}:${snapshot.status.name}',
      contextUsage: contextUsage,
      metadata: {
        'informational': true,
        'compaction_event': true,
        'compaction_id': snapshot.compactionId,
        'compaction_status': snapshot.status.name,
        'compaction_trigger': snapshot.trigger.name,
        if (event['provider_instance_id'] != null) 'provider_instance_id': event['provider_instance_id'],
        if (event['model_id'] != null) 'model_id': event['model_id'],
        if (snapshot.failureReason != null) 'failure_reason': snapshot.failureReason,
        if (snapshot.failureStage != null) 'failure_stage': snapshot.failureStage,
        if (snapshot.failureCause != null) 'failure_cause': snapshot.failureCause,
        if (snapshot.contextWindowTokens != null) 'context_window_tokens': snapshot.contextWindowTokens,
        if (snapshot.effectiveInputBudgetTokens != null)
          'effective_input_budget_tokens': snapshot.effectiveInputBudgetTokens,
        if (snapshot.autoThresholdTokens != null) 'auto_threshold_tokens': snapshot.autoThresholdTokens,
        if (snapshot.estimatedRequestTokensBefore != null)
          'estimated_request_tokens_before': snapshot.estimatedRequestTokensBefore,
        if (snapshot.estimatedRequestTokensAfter != null)
          'estimated_request_tokens_after': snapshot.estimatedRequestTokensAfter,
        if (snapshot.beforeMeasurementKind != null) 'before_measurement_kind': snapshot.beforeMeasurementKind,
        if (snapshot.providerConfirmedRequestTokensAfter != null)
          'provider_confirmed_request_tokens_after': snapshot.providerConfirmedRequestTokensAfter,
        if (snapshot.retainedTailTokens != null) 'retained_tail_tokens': snapshot.retainedTailTokens,
        if (snapshot.durationMs != null) 'duration_ms': snapshot.durationMs,
      },
    );
  }

  // Same id for every chunk + finalized thought within one cycle so
  // ConversationState folds them into one bubble.
  String _thinkingId(
    String? modelStepId,
    String? runId,
    String? eventId,
    DateTime timestamp,
  ) => 'thinking_${modelStepId ?? runId ?? eventId ?? timestamp.millisecondsSinceEpoch}';

  // Reasoning and ordinary assistant text may share one model step, so they
  // need distinct identities while each stream still folds its own chunks.
  String _reasoningId(
    String? modelStepId,
    String? runId,
    String? eventId,
    DateTime timestamp,
  ) => 'reasoning_${modelStepId ?? runId ?? eventId ?? timestamp.millisecondsSinceEpoch}';

  // Same id for tool_use + matching tool_result so they fold together.
  String _toolId(String? toolCallId, String? eventId, DateTime timestamp) =>
      'tool_${toolCallId ?? eventId ?? timestamp.microsecondsSinceEpoch}';

  String? _stringId(dynamic value) {
    final normalized = value?.toString().trim();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }

  DateTime? _extractTimestamp(dynamic value) => WireInstant.tryParse(value);

  String _extractText(Map<String, dynamic> event) {
    final value = event['content'] ?? event['text'] ?? event['message'];
    if (value != null && value is String && value.isNotEmpty) return value;
    final rawToolResult =
        event['toolResult'] ??
        event['tool_result'] ??
        (event['metadata'] is Map
            ? (event['metadata'] as Map)['toolResult'] ?? (event['metadata'] as Map)['tool_result']
            : null);
    if (rawToolResult is Map) {
      if (rawToolResult['blocks'] is List) {
        final blocks = rawToolResult['blocks'] as List;
        final textParts = <String>[];
        for (final b in blocks) {
          if (b is Map && b['type'] == 'text' && b['text'] != null) {
            final t = b['text'].toString();
            if (t.isNotEmpty) textParts.add(t);
          }
        }
        return textParts.join('\n');
      }
      return '';
    }
    final output = event['output'];
    if (output is String) {
      return output;
    }
    return '';
  }

  /// One machine-origin entry, from a live event or a history row.
  ///
  /// Its id is the durable `message_id` (`background:<taskId>`), the same value
  /// on both paths, so a live arrival and the reloaded row fold into exactly
  /// one entry. The type is dedicated (`background_result`), never
  /// `user_message`: a reader that does not know it ignores it instead of
  /// rendering the result as the user's own bubble.
  CanonicalEvent _backgroundResultEvent({
    required Map<String, dynamic>? metadata,
    required String text,
    required DateTime timestamp,
    required String? sessionId,
    required String? runId,
    required String? eventId,
  }) {
    final backgroundMessageId = _stringId(metadata?['message_id']);
    return CanonicalEvent(
      id: backgroundMessageId ??
          eventId ??
          'background_${timestamp.microsecondsSinceEpoch}',
      kind: EventKind.informational,
      status: _backgroundResultStatus(metadata?['background_task_status']),
      text: text,
      timestamp: timestamp,
      sessionId: sessionId,
      runId: runId,
      eventId: eventId,
      metadata: {
        ...?metadata,
        'origin_kind': 'background_result',
        'informational': true,
        'informational_kind': 'background_result',
      },
    );
  }

  /// One configured hook's output, from a live event or a history row. Its id
  /// is the durable `message_id` on both paths so live and reload fold into
  /// one entry; the dedicated type lets an older Client ignore it.
  CanonicalEvent _hookOutputEvent({
    required Map<String, dynamic>? metadata,
    required String text,
    required DateTime timestamp,
    required String? sessionId,
    required String? runId,
    required String? eventId,
  }) {
    final hookMessageId = _stringId(metadata?['message_id']);
    return CanonicalEvent(
      id: hookMessageId ?? eventId ?? 'hook_${timestamp.microsecondsSinceEpoch}',
      kind: EventKind.informational,
      status: EventStatus.done,
      text: text,
      timestamp: timestamp,
      sessionId: sessionId,
      runId: runId,
      eventId: eventId,
      metadata: {
        ...?metadata,
        'origin_kind': 'hook',
        'informational': true,
        'informational_kind': 'hook',
      },
    );
  }

  EventStatus _backgroundResultStatus(Object? raw) => switch (raw?.toString()) {
    'cancelled' => EventStatus.cancelled,
    'error' || 'failed' || 'timedOut' || 'timed_out' || 'interrupted' =>
      EventStatus.error,
    _ => EventStatus.done,
  };

  EventStatus? _extractStatus(dynamic value) {
    switch (value) {
      case 'running':
        return EventStatus.running;
      case 'done':
      case 'completed':
      case 'complete':
        return EventStatus.done;
      case 'error':
      case 'failed':
        return EventStatus.error;
      case 'cancelled':
        return EventStatus.cancelled;
      default:
        return null;
    }
  }

  Map<String, dynamic> _failedTurnMetadata(
    Map<String, dynamic> event,
    Map<String, dynamic>? metadata,
  ) {
    final failed = <String, dynamic>{
      ...?metadata,
      'display_kind': 'failed_turn',
    };
    for (final key in const [
      'request_id',
      'message_id',
      'turn_id',
      'replies_to_message_id',
      'provider_instance_id',
      'provider_display_name',
      'model',
      'reason',
      'title',
      'message',
      'provider_message',
    ]) {
      final value = event[key];
      if (value != null && value.toString().trim().isNotEmpty) {
        failed[key] = value;
      }
    }
    final retryable = event['retryable'];
    if (retryable is bool) failed['retryable'] = retryable;
    final actionsRaw = event['actions'];
    if (actionsRaw is List) {
      failed['actions'] = actionsRaw
          .map((value) => value.toString().trim())
          .where((value) => value.isNotEmpty)
          .toList(growable: false);
    } else if (failed['actions'] is List) {
      failed['actions'] = (failed['actions'] as List)
          .map((value) => value.toString().trim())
          .where((value) => value.isNotEmpty)
          .toList(growable: false);
    }
    return failed;
  }

  Map<String, dynamic>? _extractMetadata(Map<String, dynamic> event) {
    final metadata = event['metadata'];
    final normalized = <String, dynamic>{
      if (metadata is Map) ...metadata.cast<String, dynamic>(),
      if (event['request_id'] != null) 'request_id': event['request_id'],
      if (event['message_id'] != null) 'message_id': event['message_id'],
      if (event['turn_id'] != null) 'turn_id': event['turn_id'],
      if (event['input_kind'] != null) 'input_kind': event['input_kind'],
      if (event['history_status'] != null) 'history_status': event['history_status'],
      if (event['replay_eligible'] != null) 'replay_eligible': event['replay_eligible'],
      if (event['history_revision'] != null) 'history_revision': event['history_revision'],
      if (event['queued'] != null) 'queued': event['queued'],
      if (event['classification'] != null) 'classification': event['classification'],
      if (event['generation'] != null) 'generation': event['generation'],
      if (event['revision'] != null) 'revision': event['revision'],
      if (event['reason'] != null) 'reason': event['reason'],
      if (event['started_at'] != null) 'started_at': event['started_at'],
      if (event['terminal_at'] != null) 'terminal_at': event['terminal_at'],
      if (event['runtime_ms'] != null) 'runtime_ms': event['runtime_ms'],
      // Additive background state of a moved call (Plan 252). An older Client
      // ignores the key and keeps the event's own status.
      if (event['background'] is Map) 'background': event['background'],
      // Additive start-event move permission; absent means allowed.
      if (event['background_move'] is bool)
        'background_move': event['background_move'],
      if (event['origin_kind'] != null) 'origin_kind': event['origin_kind'],
      if (event['background_task_id'] != null)
        'background_task_id': event['background_task_id'],
      if (event['background_task_status'] != null)
        'background_task_status': event['background_task_status'],
      if (event['cleanup_outcome'] != null) 'cleanup_outcome': event['cleanup_outcome'],
      // A typed refusal (`turn_failed`, a thinking-selection rejection, ...) is
      // the terminal outcome of a turn that never completed. It stays typed so
      // the client can tell a failure apart from an answer.
      if (event['error_code'] != null) 'error_code': event['error_code'],
      if (event['attachments'] is List) 'attachments': event['attachments'],
    };
    for (final key in const ['received_at', 'started_at', 'terminal_at']) {
      final raw = normalized[key];
      if (raw == null) continue;
      normalized[key] = WireInstant.normalize(raw) ?? raw;
    }
    return normalized.isEmpty ? null : normalized;
  }

  String? _historyToolName(dynamic toolValue) {
    if (toolValue is String) {
      final trimmed = toolValue.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (toolValue is Map) {
      final name = toolValue['name'];
      if (name is String) {
        final trimmed = name.trim();
        return trimmed.isEmpty ? null : trimmed;
      }
    }
    return null;
  }

  /// Reads an optional integer ordinal from either a JSON number or its string
  /// form, so a transport that serializes numbers as strings stays valid.
  int? _intOrNull(dynamic value) {
    if (value is int) return value;
    if (value is num && value.toInt() == value) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }
}
