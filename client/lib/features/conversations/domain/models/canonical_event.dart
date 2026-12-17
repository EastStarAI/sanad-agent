import 'dart:collection';
import 'dart:convert';

import 'llm_usage_snapshot.dart';
import 'stream_text_accumulator.dart';

/// Kinds of events that can occur in a conversation
enum EventKind {
  userMessage,
  thinking,
  reasoning,
  toolCall,
  finalAnswer,
  plan,
  error,
  informational,
}

/// Status of an event
enum EventStatus {
  running,
  done,
  error,
  cancelled,
}

/// Read-only map view adopted once at canonical event construction.
///
/// Wraps the incoming map without copying; every mutator throws
/// [UnsupportedError]. Immutable payloads read by cached timeline selectors
/// therefore cannot be mutated through the event reference.
class _FrozenEventMap extends UnmodifiableMapView<String, dynamic> {
  _FrozenEventMap(super.map);
}

Map<String, dynamic>? _freezeEventMap(Map<String, dynamic>? map) {
  if (map == null) return null;
  if (map is _FrozenEventMap) return map;
  final frozen = <String, dynamic>{};
  map.forEach((key, value) {
    frozen[key] = _freezePayloadValue(value);
  });
  return _FrozenEventMap(frozen);
}

Object? _freezePayloadValue(Object? value) {
  if (value is Map) {
    final frozen = <String, dynamic>{};
    value.forEach((key, nested) {
      frozen[key.toString()] = _freezePayloadValue(nested);
    });
    return _FrozenEventMap(frozen);
  }
  if (value is List) {
    return List<dynamic>.unmodifiable(value.map(_freezePayloadValue));
  }
  if (value is Set) {
    return Set<dynamic>.unmodifiable(value.map(_freezePayloadValue));
  }
  return value;
}

/// Canonical representation of a conversation event
/// Device-scoped conversation event used as the source of truth for UI.
class CanonicalEvent {
  final String id;
  final EventKind kind;
  final EventStatus status;
  final String _text;
  final StreamTextView? _textView;
  final Map<String, dynamic>? tool;
  final Map<String, dynamic>? plan;
  final DateTime timestamp;
  final String? sessionId;
  final String? runId;
  final String? modelStepId;
  final String? toolCallId;
  final String? eventId;
  final String? model;
  final String? modelDisplay;
  final String? provider;
  final dynamic usage;
  final LlmUsageSnapshot? contextUsage;
  final int? runtimeMs;
  final int? contextTokens;
  final String? thinkingMode;
  final String? reasoningLevel;
  final Map<String, dynamic>? metadata;

  /// Run-owned ordinal of this assistant delta inside its stream key.
  ///
  /// Additive and optional: an older Agent sends nothing and the stream keeps
  /// arrival order. Present means the producer numbered this delta, so it is
  /// the evidence the order gate uses — never a declared version.
  final int? streamSeq;

  /// Whether [text] is a whole-text projection instead of a delta.
  ///
  /// A snapshot replaces the running stream's text exactly and states, through
  /// [streamSeq], how much of the stream it already contains.
  final bool isSnapshot;

  String? get requestId {
    final value = metadata?['request_id']?.toString().trim();
    return value == null || value.isEmpty ? null : value;
  }

  String? get messageId {
    final value = metadata?['message_id']?.toString().trim();
    return value == null || value.isEmpty ? null : value;
  }

  String? get turnId {
    final value = metadata?['turn_id']?.toString().trim();
    return value == null || value.isEmpty ? null : value;
  }

  String? get inputKind {
    final value = metadata?['input_kind']?.toString().trim();
    return value == null || value.isEmpty ? null : value;
  }

  bool get isSteerInput {
    if (inputKind == 'steer' || metadata?['steer'] == true) return true;
    final pending = metadata?['pending_steer_state']?.toString();
    return pending != null && pending.isNotEmpty;
  }

  /// A steer whose cancellation is still awaited: the published turn still
  /// reports a pending steer and no cancel outcome has settled yet.
  bool get awaitsSteerCancellation {
    return metadata?['pending_steer_state']?.toString() == 'pending' &&
        metadata?['pending_cancel_outcome'] == null;
  }

  bool get isReplayableRootTurn {
    return kind == EventKind.userMessage &&
        requestId != null &&
        messageId != null &&
        turnId != null &&
        inputKind == 'root_turn' &&
        metadata?['replay_eligible'] == true &&
        !isSteerInput &&
        metadata?['history_status']?.toString() != 'superseded';
  }

  bool get isForkableFinalAnswer {
    return kind == EventKind.finalAnswer &&
        status == EventStatus.done &&
        messageId != null &&
        turnId != null &&
        metadata?['history_status']?.toString() != 'superseded' &&
        metadata?['superseded_by_steer'] != true;
  }

  int? get generation => _metadataInt(metadata?['generation']);

  int? get revision => _metadataInt(metadata?['revision']);

  /// Visible text of this event.
  ///
  /// A running streamed row keeps an immutable [StreamTextView] with a fixed
  /// length inside a shared append-only buffer and builds the string only when
  /// a reader asks for it; every other event carries a plain string. Extending
  /// the buffer for a newer revision never changes this event's text.
  String get text => _textView?.materialize() ?? _text;

  /// Immutable text revision backing this event, or `null` for a plain string.
  StreamTextView? get textView => _textView;

  /// Fixed text revision for merge extension without materializing [text].
  StreamTextView get mergeTextView => _textView ?? StreamTextView.plain(_text);

  CanonicalEvent({
    required this.id,
    required this.kind,
    this.status = EventStatus.done,
    String text = '',
    Map<String, dynamic>? tool,
    Map<String, dynamic>? plan,
    required this.timestamp,
    this.sessionId,
    this.runId,
    this.modelStepId,
    this.toolCallId,
    this.eventId,
    this.model,
    this.modelDisplay,
    this.provider,
    this.usage,
    this.contextUsage,
    this.runtimeMs,
    this.contextTokens,
    this.thinkingMode,
    this.reasoningLevel,
    Map<String, dynamic>? metadata,
    this.streamSeq,
    this.isSnapshot = false,
  }) : _text = text,
       _textView = null,
       tool = _freezeEventMap(tool),
       plan = _freezeEventMap(plan),
       metadata = _freezeEventMap(metadata);

  CanonicalEvent._copy({
    required CanonicalEvent source,
    String? id,
    EventKind? kind,
    EventStatus? status,
    String? text,
    StreamTextView? textView,
    Map<String, dynamic>? tool,
    Map<String, dynamic>? plan,
    DateTime? timestamp,
    String? sessionId,
    String? runId,
    String? modelStepId,
    String? toolCallId,
    String? eventId,
    String? model,
    String? modelDisplay,
    String? provider,
    dynamic usage,
    LlmUsageSnapshot? contextUsage,
    int? runtimeMs,
    int? contextTokens,
    String? thinkingMode,
    String? reasoningLevel,
    Map<String, dynamic>? metadata,
    int? streamSeq,
    bool? isSnapshot,
  }) : id = id ?? source.id,
       kind = kind ?? source.kind,
       status = status ?? source.status,
       _text = textView != null ? '' : (text ?? source._text),
       _textView = textView ?? (text == null ? source._textView : null),
       tool = tool != null ? _freezeEventMap(tool) : source.tool,
       plan = plan != null ? _freezeEventMap(plan) : source.plan,
       timestamp = timestamp ?? source.timestamp,
       sessionId = sessionId ?? source.sessionId,
       runId = runId ?? source.runId,
       modelStepId = modelStepId ?? source.modelStepId,
       toolCallId = toolCallId ?? source.toolCallId,
       eventId = eventId ?? source.eventId,
       model = model ?? source.model,
       modelDisplay = modelDisplay ?? source.modelDisplay,
       provider = provider ?? source.provider,
       usage = usage ?? source.usage,
       contextUsage = contextUsage ?? source.contextUsage,
       runtimeMs = runtimeMs ?? source.runtimeMs,
       contextTokens = contextTokens ?? source.contextTokens,
       thinkingMode = thinkingMode ?? source.thinkingMode,
       reasoningLevel = reasoningLevel ?? source.reasoningLevel,
       metadata = metadata != null ? _freezeEventMap(metadata) : source.metadata,
       streamSeq = streamSeq ?? source.streamSeq,
       isSnapshot = isSnapshot ?? source.isSnapshot;

  /// The name of the tool if this is a tool_call event
  String? get toolName => tool?['name'] as String?;

  /// The input parameters of the tool
  dynamic get toolInput => tool?['input'];

  /// The output/result of the tool.
  ///
  /// Non-shell tiles render tool output as text, so a Stop-class result
  /// envelope (`{isError, output, duration_ms, terminal_reason}`) is unwrapped
  /// to its `output` phrase instead of exposing raw JSON. `shell_execute`
  /// keeps the raw envelope because `TerminalToolTile` parses it directly.
  dynamic get toolOutput {
    final raw = tool?['output'];
    if (toolName == 'shell_execute') return raw;
    return unwrapStopClassResultOutput(raw);
  }

  /// Whether this event represents an explicit canonical or typed error
  bool get isError {
    if (status == EventStatus.running || status == EventStatus.cancelled) return false;
    return status == EventStatus.error ||
        kind == EventKind.error ||
        tool?['isError'] == true ||
        tool?['errorCode'] != null ||
        (tool?['toolResult'] is Map && (tool!['toolResult'] as Map)['isError'] == true);
  }

  /// Create a copy of this event with some fields updated.
  ///
  /// When [text] is omitted the copy keeps the same text source, including an
  /// immutable stream view, without materializing it. Passing [textView]
  /// installs a different fixed view (used by streamed-text merging).
  CanonicalEvent copyWith({
    String? id,
    EventKind? kind,
    EventStatus? status,
    String? text,
    StreamTextView? textView,
    Map<String, dynamic>? tool,
    Map<String, dynamic>? plan,
    DateTime? timestamp,
    String? sessionId,
    String? runId,
    String? modelStepId,
    String? toolCallId,
    String? eventId,
    String? model,
    String? modelDisplay,
    String? provider,
    dynamic usage,
    LlmUsageSnapshot? contextUsage,
    int? runtimeMs,
    int? contextTokens,
    String? thinkingMode,
    String? reasoningLevel,
    Map<String, dynamic>? metadata,
    int? streamSeq,
    bool? isSnapshot,
  }) {
    return CanonicalEvent._copy(
      source: this,
      id: id,
      kind: kind,
      status: status,
      text: text,
      textView: textView,
      tool: tool,
      plan: plan,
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
      streamSeq: streamSeq,
      isSnapshot: isSnapshot,
    );
  }

  /// Merges another event into this one (e.g. tool_result into tool_use)
  CanonicalEvent merge(CanonicalEvent other) {
    final derivedRuntimeMs = other.runtimeMs ??
        runtimeMs ??
        (other.timestamp.isAfter(timestamp)
            ? other.timestamp.difference(timestamp).inMilliseconds
            : null);
    final otherText = other.text;
    return copyWith(
      text: otherText.isNotEmpty ? otherText : null,
      status: _terminalStatusPrecedence(status, other.status),
      tool: other.tool != null ? {...?tool, ...other.tool!} : tool,
      plan: other.plan != null ? {...?plan, ...other.plan!} : plan,
      model: other.model ?? model,
      modelDisplay: other.modelDisplay ?? modelDisplay,
      provider: other.provider ?? provider,
      usage: other.usage ?? usage,
      contextUsage: other.contextUsage ?? contextUsage,
      runtimeMs: derivedRuntimeMs,
      contextTokens: other.contextTokens ?? contextTokens,
      thinkingMode: other.thinkingMode ?? thinkingMode,
      reasoningLevel: other.reasoningLevel ?? reasoningLevel,
      modelStepId: other.modelStepId ?? modelStepId,
      toolCallId: other.toolCallId ?? toolCallId,
      eventId: other.eventId ?? eventId,
      metadata: other.metadata != null ? {...?metadata, ...other.metadata!} : metadata,
      streamSeq: other.streamSeq ?? streamSeq,
      isSnapshot: other.isSnapshot || isSnapshot,
    );
  }

  @override
  String toString() {
    return 'CanonicalEvent(id: $id, kind: $kind, status: $status, text: ${text.length > 20 ? text.substring(0, 20) : text})';
  }
}

int terminalStatusRank(EventStatus status) => switch (status) {
  EventStatus.running => 0,
  EventStatus.done => 1,
  EventStatus.error => 2,
  EventStatus.cancelled => 3,
};

int? _metadataInt(dynamic value) {
  if (value is int) return value;
  if (value is num && value.toInt() == value) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

/// Whether [incoming] is a strictly newer terminal observation of [current].
///
/// Tool generation/revision is authoritative when present. Legacy events
/// without version metadata retain cancellation precedence so a late timeout
/// or completion cannot revive a row closed by Stop.
bool isNewerToolTerminalEvent(
  CanonicalEvent current,
  CanonicalEvent incoming,
) {
  if (current.kind != EventKind.toolCall ||
      incoming.kind != EventKind.toolCall ||
      incoming.status == EventStatus.running) {
    return false;
  }
  if (current.status == EventStatus.running) return true;
  if (current.status == EventStatus.cancelled && incoming.status != EventStatus.cancelled) {
    return false;
  }

  final currentGeneration = current.generation;
  final incomingGeneration = incoming.generation;
  if (currentGeneration != null && incomingGeneration != null) {
    if (incomingGeneration != currentGeneration) {
      return incomingGeneration > currentGeneration;
    }
  } else if (incomingGeneration != null) {
    return true;
  } else if (currentGeneration != null) {
    return false;
  }

  final currentRevision = current.revision;
  final incomingRevision = incoming.revision;
  if (currentRevision != null && incomingRevision != null) {
    if (incomingRevision != currentRevision) {
      return incomingRevision > currentRevision;
    }
    return false;
  }
  if (incomingRevision != null) return true;
  if (currentRevision != null) return false;

  return terminalStatusRank(incoming.status) > terminalStatusRank(current.status);
}

/// Whether a versionless terminal tool event only enriches an equally
/// terminal versionless row by contributing its result payload (output, error
/// flag, media) without advancing status.
///
/// A hydrated `tool_result` is the only carrier of a completed tool's output;
/// when the daemon already projected its `tool_use` as done, both rows are
/// equally terminal and versionless. The existing row must not already carry a
/// result payload, so a second terminal result cannot overwrite the first.
bool canEnrichToolTerminal(
  CanonicalEvent existing,
  CanonicalEvent incoming,
) {
  return existing.kind == EventKind.toolCall &&
      incoming.kind == EventKind.toolCall &&
      existing.generation == null &&
      incoming.generation == null &&
      existing.revision == null &&
      incoming.revision == null &&
      incoming.status != EventStatus.running &&
      terminalStatusRank(incoming.status) ==
          terminalStatusRank(existing.status) &&
      incoming.tool?.containsKey('isError') == true &&
      existing.tool?.containsKey('isError') != true;
}

EventStatus _terminalStatusPrecedence(EventStatus current, EventStatus incoming) {
  return terminalStatusRank(incoming) >= terminalStatusRank(current) ? incoming : current;
}

LlmUsageSnapshot? latestContextUsage(List<CanonicalEvent> events) {
  for (var index = events.length - 1; index >= 0; index--) {
    final event = events[index];
    final compactionUsage = _completedCompactionContextUsage(event);
    if (compactionUsage != null) {
      LlmUsageSnapshot? priorUsage;
      for (var priorIndex = index - 1; priorIndex >= 0; priorIndex--) {
        if (events[priorIndex].metadata?['compaction_event'] == true) continue;
        priorUsage = events[priorIndex].contextUsage;
        if (priorUsage != null) break;
      }
      final sameModel =
          priorUsage == null ||
          compactionUsage.modelId == null ||
          priorUsage.modelId == null ||
          compactionUsage.modelId == priorUsage.modelId;
      return LlmUsageSnapshot(
        inputTokens: compactionUsage.inputTokens,
        contextWindowTokens: sameModel
            ? priorUsage?.contextWindowTokens ?? compactionUsage.contextWindowTokens
            : compactionUsage.contextWindowTokens,
        modelId: compactionUsage.modelId ?? priorUsage?.modelId,
        providerInstanceId: compactionUsage.providerInstanceId ?? priorUsage?.providerInstanceId,
        observedAt: compactionUsage.observedAt,
      );
    }
    if (event.contextUsage != null) return event.contextUsage;
  }
  return null;
}

LlmUsageSnapshot? _completedCompactionContextUsage(CanonicalEvent event) {
  final metadata = event.metadata;
  if (metadata?['compaction_event'] != true || metadata?['compaction_status'] != 'completed') {
    return null;
  }
  final inputTokens =
      _metadataInt(metadata?['provider_confirmed_request_tokens_after']) ??
      _metadataInt(metadata?['estimated_request_tokens_after']);
  final contextWindowTokens = _metadataInt(metadata?['context_window_tokens']);
  if (inputTokens == null || contextWindowTokens == null) return null;
  return LlmUsageSnapshot(
    inputTokens: inputTokens,
    contextWindowTokens: contextWindowTokens,
    modelId: metadata?['model_id']?.toString(),
    providerInstanceId: metadata?['provider_instance_id']?.toString(),
    observedAt: event.timestamp,
  );
}

/// Returns the human `output` phrase of a Stop-class tool result envelope, or
/// [raw] unchanged for every other shape.
///
/// The Agent projects Stop-class terminals as one uniform JSON envelope
/// `{isError, output, duration_ms, terminal_reason}`. Non-shell tiles render
/// tool output as text, so this reduces that envelope to its `output` string
/// instead of displaying raw JSON.
dynamic unwrapStopClassResultOutput(dynamic raw) {
  dynamic decoded = raw;
  if (raw is String) {
    final trimmed = raw.trim();
    if (!trimmed.startsWith('{')) return raw;
    // Cheap substring precheck keeps ordinary JSON tool outputs (which can be
    // large) from being fully decoded on every tile build.
    if (!trimmed.contains('"terminal_reason"') ||
        !trimmed.contains('"duration_ms"')) {
      return raw;
    }
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return raw;
    }
  }
  if (decoded is! Map) return raw;
  final output = decoded['output'];
  if (output is! String) return raw;
  if (decoded['isError'] is! bool) return raw;
  if (decoded['duration_ms'] is! num) return raw;
  if (decoded['terminal_reason'] is! String) return raw;
  return output;
}
