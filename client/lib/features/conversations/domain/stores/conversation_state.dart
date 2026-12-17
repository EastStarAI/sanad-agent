import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/optimistic_user_row.dart';
import 'package:sanad_client/features/conversations/domain/models/stream_text_accumulator.dart';

import 'canonical_timeline_reconciler.dart';

/// Manages the state of a single conversation session.
///
/// Single source of truth for the UI — accepts `CanonicalEvent`s produced by any
/// agent mapper and merges them with upsert-by-id semantics:
///
/// - `thinking` (running)  → append delta text to the existing bubble.
/// - `thinking` (done)     → replace with the finalized text.
/// - `toolCall`            → merge `tool` fields (input from `tool_use`, output
///                            from `tool_result`) and advance status.
/// - everything else       → replace by id.
class ConversationState {
  ConversationState({ThinkingStreamMode thinkingStreamMode = ThinkingStreamMode.auto})
    : _thinkingStreamMode = thinkingStreamMode;

  final List<CanonicalEvent> _events = [];
  ThinkingStreamMode _thinkingStreamMode;
  final Set<String> _supersededTurnIds = <String>{};
  final Set<String> _supersededRunIds = <String>{};
  final Set<String> _supersededMessageIds = <String>{};
  final Set<String> _retainedReplayRowKeys = <String>{};
  final Set<String> _legacyReplayBarrierSessionIds = <String>{};

  List<CanonicalEvent> get events => List.unmodifiable(_events);

  bool get isEmpty => _events.isEmpty;

  void clear() {
    _events.clear();
    _supersededTurnIds.clear();
    _supersededRunIds.clear();
    _supersededMessageIds.clear();
    _retainedReplayRowKeys.clear();
    _legacyReplayBarrierSessionIds.clear();
  }

  void updateThinkingStreamMode(ThinkingStreamMode value) {
    _thinkingStreamMode = value;
  }

  /// Replace all events with [history]. Used when loading a session from DB.
  ///
  /// `reasoning` events are transient provider-stream artifacts: they are
  /// never persisted into the visible timeline from history, so a session
  /// reopened from the DB never rebuilds them (see transient-reasoning law in
  /// `client/AGENTS.md`).
  void setHistory(List<CanonicalEvent> history) {
    _events.clear();
    for (final event in history) {
      if (event.kind == EventKind.reasoning) continue;
      if (OptimisticUserRow.isProjected(event)) continue;
      if (_isSuperseded(event)) continue;
      _applyInternal(event);
    }
  }

  /// Daemon-owned events only: local projected rows never enter folds or
  /// persisted history.
  List<CanonicalEvent> get durableEvents =>
      _events.where((event) => !OptimisticUserRow.isProjected(event)).toList(growable: false);

  List<CanonicalEvent> get localEvents =>
      _events.where(OptimisticUserRow.isProjected).toList(growable: false);

  /// Carries still-pending local rows across a history load. A page that
  /// carries the durable row for the same request id replaces the local row.
  void restoreLocalRows(List<CanonicalEvent> rows) {
    final durableRequestIds = durableEvents.map((event) => event.requestId).whereType<String>().toSet();
    for (final row in rows) {
      final requestId = row.requestId;
      if (requestId == null || durableRequestIds.contains(requestId)) continue;
      insertLocalUserRow(row);
    }
  }

  bool hasLocalUserRow(String requestId) =>
      _events.any((event) => OptimisticUserRow.isProjected(event) && event.requestId == requestId);

  void insertLocalUserRow(CanonicalEvent event) {
    final existing = OptimisticUserRow.projectedIndexFor(_events, event);
    if (existing != -1) {
      _events[existing] = event;
      return;
    }
    _events.add(event);
  }

  bool removeLocalUserRow(String requestId) {
    final before = _events.length;
    _events.removeWhere((event) => OptimisticUserRow.isProjected(event) && event.requestId == requestId);
    return _events.length != before;
  }

  /// Apply a new event to the state.
  void apply(CanonicalEvent event) {
    if (_isSuperseded(event) || _isBlockedLegacyLiveEvent(event)) return;
    _applyInternal(event);
  }

  void removeThinkingByRunId(String runId) {
    _events.removeWhere(
      (event) => (event.kind == EventKind.thinking || event.kind == EventKind.reasoning) && event.runId == runId,
    );
  }

  void removeRunningThinkingForSession(String sessionId) {
    _events.removeWhere(
      (event) =>
          (event.kind == EventKind.thinking || event.kind == EventKind.reasoning) &&
          event.status == EventStatus.running &&
          event.sessionId == sessionId,
    );
  }

  bool removeRunningThinkingStep({
    required String modelStepId,
    String? runId,
    String? sessionId,
  }) {
    final before = _events.length;
    _events.removeWhere(
      (event) =>
          (event.kind == EventKind.thinking || event.kind == EventKind.reasoning) &&
          event.status == EventStatus.running &&
          event.modelStepId == modelStepId &&
          (runId == null || event.runId == runId) &&
          (sessionId == null || event.sessionId == sessionId),
    );
    return _events.length != before;
  }

  void removeById(String id) {
    _events.removeWhere((event) => event.id == id);
  }

  /// Defensive fallback when `stopped` arrives before a terminal tool_result.
  void cancelRunningToolsForRun({
    required String runId,
    String? sessionId,
    String message = 'Command cancelled by user.',
  }) {
    for (var index = 0; index < _events.length; index++) {
      final event = _events[index];
      if (event.kind != EventKind.toolCall || event.status != EventStatus.running) {
        continue;
      }
      if (event.runId != runId) continue;
      if (sessionId != null && event.sessionId != sessionId) continue;
      _events[index] = event.copyWith(
        status: EventStatus.cancelled,
        tool: {
          ...?event.tool,
          'output': message,
        },
      );
    }
  }

  /// Hide the superseded root turn by stable identity. Late live events with
  /// the same `turn_id` or `message_id` are dropped instead of resurrecting it.
  bool hideSupersededIdentities({
    String? turnId,
    String? messageId,
  }) {
    if (turnId != null && turnId.isNotEmpty) {
      _supersededTurnIds.add(turnId);
    }
    if (messageId != null && messageId.isNotEmpty) {
      _supersededMessageIds.add(messageId);
    }
    final before = _events.length;
    _events.removeWhere(_isSuperseded);
    return _events.length != before;
  }

  /// Hides the superseded replay tail at the exact target row and tombstones
  /// its turn, run, and message identities against late events.
  ///
  /// The boundary matches only exact row identity (`request_id`/`message_id`),
  /// never a shared turn id, and rows of the same turn that precede the
  /// boundary stay visible live and across authoritative hydration. An absent
  /// or ambiguous boundary mutates no visible row and leaves reconciliation to
  /// authoritative history.
  bool hideSupersededTail({
    required String sessionId,
    required String targetRequestId,
    String? turnId,
    String? runId,
    String? messageId,
  }) {
    final normalizedTurnId = turnId != null && turnId.isNotEmpty ? turnId : null;
    final normalizedRunId = runId != null && runId.isNotEmpty ? runId : null;
    final normalizedMessageId =
        messageId != null && messageId.isNotEmpty ? messageId : null;
    _legacyReplayBarrierSessionIds.add(sessionId);
    final rootIndices = <int>[
      for (var index = 0; index < _events.length; index++)
        if (_isExactReplayRoot(_events[index], sessionId)) index,
    ];
    var matches = <int>[];
    if (normalizedMessageId != null) {
      matches = <int>[
        for (final index in rootIndices)
          if (_events[index].messageId == normalizedMessageId) index,
      ];
    }
    if (matches.isEmpty && targetRequestId.isNotEmpty) {
      matches = <int>[
        for (final index in rootIndices)
          if (_events[index].requestId == targetRequestId) index,
      ];
    }
    if (matches.length != 1) {
      if (normalizedMessageId != null) {
        _supersededMessageIds.add(normalizedMessageId);
      }
      return false;
    }
    final boundary = matches.single;
    final earlierRootTurnIds = <String>{
      for (final event in _events.take(boundary))
        if (event.kind == EventKind.userMessage &&
            !event.isSteerInput &&
            event.turnId != null)
          event.turnId!,
    };
    final retained = _events.take(boundary).toList(growable: true);
    final removedTail = <CanonicalEvent>[];
    for (var index = boundary; index < _events.length; index++) {
      final event = _events[index];
      final eventTurnId = event.turnId;
      final belongsToEarlierTurn =
          eventTurnId != null &&
          eventTurnId != normalizedTurnId &&
          earlierRootTurnIds.contains(eventTurnId);
      if (belongsToEarlierTurn) {
        retained.add(event);
      } else {
        removedTail.add(event);
      }
    }
    if (normalizedTurnId != null) {
      _supersededTurnIds.add(normalizedTurnId);
    }
    if (normalizedRunId != null) {
      _supersededRunIds.add(normalizedRunId);
    }
    if (normalizedMessageId != null) {
      _supersededMessageIds.add(normalizedMessageId);
    }
    for (final event in removedTail) {
      final removedMessageId = event.messageId;
      if (removedMessageId != null) {
        _supersededMessageIds.add(removedMessageId);
      }
      final removedRunId = event.runId;
      if (removedRunId != null) {
        _supersededRunIds.add(removedRunId);
      }
    }
    for (final event in retained) {
      _retainedReplayRowKeys.addAll(_replayRowKeys(event));
    }
    final before = _events.length;
    _events
      ..clear()
      ..addAll(retained);
    return _events.length != before;
  }

  bool _isExactReplayRoot(CanonicalEvent event, String sessionId) {
    if (event.kind != EventKind.userMessage || event.isSteerInput) return false;
    return event.sessionId == null || event.sessionId == sessionId;
  }

  Iterable<String> _replayRowKeys(CanonicalEvent event) sync* {
    final messageId = event.messageId;
    if (messageId != null) yield 'message:$messageId';
    final requestId = event.requestId;
    if (requestId != null) yield 'request:$requestId';
    if (event.id.isNotEmpty) yield 'event:${event.id}';
    final toolCallId = event.toolCallId;
    if (toolCallId != null && toolCallId.isNotEmpty) {
      yield 'tool_call:$toolCallId';
    }
  }

  bool _isRetainedReplayRow(CanonicalEvent event) {
    for (final key in _replayRowKeys(event)) {
      if (_retainedReplayRowKeys.contains(key)) return true;
    }
    return false;
  }

  void moveToEnd(String id) {
    final index = _events.indexWhere((event) => event.id == id);
    if (index < 0 || index == _events.length - 1) return;
    _events.add(_events.removeAt(index));
  }

  void moveAfterAnchor(
    String id, {
    String? anchorMessageId,
    String? anchorToolCallId,
  }) {
    final sourceIndex = _events.indexWhere((event) => event.id == id);
    if (sourceIndex < 0) return;
    final hasAnchor = _events.any(
      (candidate) =>
          (anchorToolCallId != null && candidate.toolCallId == anchorToolCallId) ||
          (anchorMessageId != null && candidate.messageId == anchorMessageId),
    );
    if (!hasAnchor) return;
    final event = _events[sourceIndex];
    final anchoredSteers = <CanonicalEvent>[event];
    _events.removeAt(sourceIndex);
    _events.removeWhere((candidate) {
      final metadata = candidate.metadata;
      final sharesAnchor =
          (anchorToolCallId != null && metadata?['anchor_tool_call_id']?.toString() == anchorToolCallId) ||
          (anchorMessageId != null && metadata?['anchor_message_id']?.toString() == anchorMessageId);
      if (!sharesAnchor || !candidate.isSteerInput) return false;
      anchoredSteers.add(candidate);
      return true;
    });
    final anchorIndex = _events.lastIndexWhere(
      (candidate) =>
          (anchorToolCallId != null && candidate.toolCallId == anchorToolCallId) ||
          (anchorMessageId != null && candidate.messageId == anchorMessageId),
    );
    if (anchorIndex < 0) {
      _events.addAll(anchoredSteers);
      return;
    }
    anchoredSteers.sort((left, right) {
      final byReceivedAt = left.timestamp.compareTo(right.timestamp);
      if (byReceivedAt != 0) return byReceivedAt;
      return (left.requestId ?? left.id).compareTo(right.requestId ?? right.id);
    });
    _events.insertAll(anchorIndex + 1, anchoredSteers);
  }

  bool _isSuperseded(CanonicalEvent event) {
    if (event.metadata?['history_status']?.toString() == 'superseded') {
      return true;
    }
    final messageId = event.messageId;
    if (messageId != null && _supersededMessageIds.contains(messageId)) {
      return true;
    }
    if (_isRetainedReplayRow(event)) return false;
    final turnId = event.turnId;
    final runId = event.runId;
    if (turnId != null && _supersededTurnIds.contains(turnId)) return true;
    if (runId != null && _supersededRunIds.contains(runId)) return true;
    return false;
  }

  bool _isBlockedLegacyLiveEvent(CanonicalEvent event) =>
      event.sessionId != null &&
      _legacyReplayBarrierSessionIds.contains(event.sessionId) &&
      event.turnId == null &&
      event.runId == null;

  void _applyInternal(CanonicalEvent event) {
    if (OptimisticUserRow.isProjected(event)) return;
    final projectedIndex = OptimisticUserRow.projectedIndexFor(_events, event);
    if (projectedIndex != -1 && event.kind == EventKind.userMessage) {
      if (OptimisticUserRow.isOrdinaryRoot(event)) {
        final existing = _events[projectedIndex];
        _events[projectedIndex] = _withSlotKey(existing, _merge(existing, event));
        return;
      }
      // Same-request non-root user event (steer or queued input): the local row
      // is withdrawn and the daemon-owned surface applies normally.
      _events.removeAt(projectedIndex);
    }
    if (_isRunningAssistantStream(event)) {
      _removeSupersededRunningStream(event);
    }
    // Any event that advances the turn past a running `reasoning` stream
    // supersedes it. Reasoning is a transient, live-only artifact: once a
    // successor event arrives (tool call, thinking text, final answer, or a
    // new user message) the reasoning row is removed rather than finalized,
    // so it never lingers in the timeline or in history.
    if (event.kind != EventKind.reasoning) {
      _dropSupersededRunningReasoning(event);
    }
    if (event.kind == EventKind.toolCall && event.status == EventStatus.running && event.modelStepId != null) {
      _completeThinkingStep(
        modelStepId: event.modelStepId!,
        runId: event.runId,
        sessionId: event.sessionId,
      );
    }
    // Final assistant text supersedes only the ordinary streaming text for the
    // same model step. Provider reasoning is transient: it has already been
    // dropped by the supersede pass above.
    if (event.kind == EventKind.finalAnswer && event.status == EventStatus.done) {
      _events.removeWhere(
        (existing) =>
            existing.kind == EventKind.thinking &&
            existing.status == EventStatus.running &&
            _matchesModelStep(existing, event),
      );
    }

    final index = _events.indexWhere(
      (existing) => !OptimisticUserRow.isProjected(existing) && CanonicalTimelineReconciler.matches(existing, event),
    );

    if (index == -1) {
      if (event.kind == EventKind.userMessage) {
        final existingIndex = _findMatchingOptimisticUserMessage(event);
        if (existingIndex != -1) {
          _events[existingIndex] = _merge(_events[existingIndex], event);
          return;
        }
      }

      _insertInTurnBlock(event);
      return;
    }

    final existing = _events[index];
    if (event.metadata?['compaction_event'] == true && !_shouldApplyCompactionLifecycle(existing, event)) {
      return;
    }
    _events[index] = _withSlotKey(existing, _merge(existing, event));
  }

  CanonicalEvent _withSlotKey(CanonicalEvent existing, CanonicalEvent merged) {
    final slot = existing.metadata?[OptimisticUserRow.slotKey];
    if (slot == null || merged.metadata?[OptimisticUserRow.slotKey] == slot) return merged;
    return merged.copyWith(metadata: {...?merged.metadata, OptimisticUserRow.slotKey: slot});
  }

  /// Places a new live row under the visible root row of its own `turn_id`,
  /// ahead of any later root, so a pre-published promoted root never leaves an
  /// earlier turn's rows after a later root. Rows without an identified visible
  /// root keep arrival order.
  void _insertInTurnBlock(CanonicalEvent event) {
    final turnId = event.turnId;
    if (turnId != null) {
      final rootIndex = _events.indexWhere(
        (existing) =>
            existing.kind == EventKind.userMessage &&
            !existing.isSteerInput &&
            existing.turnId == turnId,
      );
      if (rootIndex >= 0) {
        var insertAt = _events.length;
        for (var index = rootIndex + 1; index < _events.length; index++) {
          final candidate = _events[index];
          if (candidate.kind == EventKind.userMessage &&
              !candidate.isSteerInput &&
              candidate.turnId != null &&
              candidate.turnId != turnId) {
            insertAt = index;
            break;
          }
        }
        _events.insert(insertAt, event);
        return;
      }
    }
    _events.add(event);
  }

  bool _isRunningAssistantStream(CanonicalEvent event) =>
      (event.kind == EventKind.thinking || event.kind == EventKind.reasoning) && event.status == EventStatus.running;

  /// Remove any still-running `reasoning` rows that the [incoming] event
  /// supersedes. Matching follows the same turn-identity rules as
  /// [_matchesModelStep] (modelStepId when present, else runId), and falls
  /// back to sessionId so a bare successor still clears the live reasoning.
  void _dropSupersededRunningReasoning(CanonicalEvent incoming) {
    _events.removeWhere((existing) {
      if (existing.kind != EventKind.reasoning || existing.status != EventStatus.running) {
        return false;
      }
      return _matchesModelStep(existing, incoming) ||
          (incoming.sessionId != null && existing.sessionId == incoming.sessionId);
    });
  }

  void _removeSupersededRunningStream(CanonicalEvent incoming) {
    _events.removeWhere((existing) {
      if (existing.id == incoming.id || existing.kind != incoming.kind || existing.status != EventStatus.running) {
        return false;
      }
      if (incoming.sessionId != null) {
        return existing.sessionId == incoming.sessionId;
      }
      if (incoming.runId != null) {
        return existing.runId == incoming.runId;
      }
      return true;
    });
  }

  void _completeThinkingStep({
    required String modelStepId,
    String? runId,
    String? sessionId,
  }) {
    for (var index = 0; index < _events.length; index++) {
      final event = _events[index];
      if ((event.kind != EventKind.thinking && event.kind != EventKind.reasoning) ||
          event.status != EventStatus.running ||
          event.modelStepId != modelStepId ||
          (runId != null && event.runId != runId) ||
          (sessionId != null && event.sessionId != sessionId)) {
        continue;
      }
      _events[index] = event.copyWith(status: EventStatus.done);
    }
  }

  bool _matchesModelStep(CanonicalEvent existing, CanonicalEvent terminal) {
    if (terminal.modelStepId != null) {
      return existing.modelStepId == terminal.modelStepId;
    }
    return terminal.runId != null && existing.runId == terminal.runId;
  }

  CanonicalEvent _merge(CanonicalEvent existing, CanonicalEvent incoming) {
    switch (incoming.kind) {
      case EventKind.thinking:
      case EventKind.reasoning:
        final incomingText = incoming.text;
        if (incoming.status == EventStatus.running) {
          if (incoming.isSnapshot) {
            // A snapshot is a whole-text projection: it replaces the visible
            // text instead of extending it, so adopting one can never double
            // the prefix the consumer already saw.
            return existing.copyWith(
              text: incomingText,
              status: EventStatus.running,
              timestamp: incoming.timestamp,
              runId: incoming.runId ?? existing.runId,
              modelStepId: incoming.modelStepId ?? existing.modelStepId,
            );
          }
          return existing.copyWith(
            textView: _mergeBufferedThinkingText(existing, incomingText).view,
            status: EventStatus.running,
            timestamp: incoming.timestamp,
            runId: incoming.runId ?? existing.runId,
            modelStepId: incoming.modelStepId ?? existing.modelStepId,
          );
        }
        return existing.copyWith(
          text: incomingText.isNotEmpty ? incomingText : null,
          status: incoming.status,
          timestamp: incoming.timestamp,
          runId: incoming.runId ?? existing.runId,
          modelStepId: incoming.modelStepId ?? existing.modelStepId,
        );

      case EventKind.toolCall:
        if (!_shouldApplyToolEvent(existing, incoming)) return existing;
        // tool_use seeds `name`/`input`, tool_result adds `output` and flips status.
        final merged = <String, dynamic>{...?existing.tool};
        incoming.tool?.forEach((k, v) {
          if (v != null) merged[k] = v;
        });
        final incomingText = incoming.text;
        final derivedRuntimeMs = incoming.runtimeMs ??
            existing.runtimeMs ??
            (incoming.timestamp.isAfter(existing.timestamp)
                ? incoming.timestamp.difference(existing.timestamp).inMilliseconds
                : null);
        return existing.copyWith(
          text: incomingText.isNotEmpty ? incomingText : null,
          tool: merged,
          status: _mergedToolStatus(existing, incoming),
          timestamp: existing.timestamp,
          sessionId: incoming.sessionId ?? existing.sessionId,
          runId: incoming.runId ?? existing.runId,
          modelStepId: incoming.modelStepId ?? existing.modelStepId,
          toolCallId: incoming.toolCallId ?? existing.toolCallId,
          eventId: incoming.eventId ?? existing.eventId,
          runtimeMs: derivedRuntimeMs,
          metadata: incoming.metadata != null ? {...?existing.metadata, ...incoming.metadata!} : existing.metadata,
        );

      case EventKind.finalAnswer:
        // Streaming final answers append; finalized replace.
        final incomingText = incoming.text;
        if (incoming.status == EventStatus.running) {
          final accumulator = StreamTextAccumulator.fromView(
            existing.mergeTextView,
          )..append(incomingText);
          return existing.copyWith(
            textView: accumulator.view,
            status: EventStatus.running,
            timestamp: incoming.timestamp,
            runId: incoming.runId ?? existing.runId,
            model: incoming.model ?? existing.model,
            modelDisplay: incoming.modelDisplay ?? existing.modelDisplay,
            provider: incoming.provider ?? existing.provider,
            usage: incoming.usage ?? existing.usage,
            runtimeMs: incoming.runtimeMs ?? existing.runtimeMs,
            contextTokens: incoming.contextTokens ?? existing.contextTokens,
            thinkingMode: incoming.thinkingMode ?? existing.thinkingMode,
            reasoningLevel: incoming.reasoningLevel ?? existing.reasoningLevel,
            metadata: incoming.metadata ?? existing.metadata,
          );
        }
        return existing.copyWith(
          text: incomingText.isNotEmpty ? incomingText : null,
          status: incoming.status,
          timestamp: incoming.timestamp,
          runId: incoming.runId ?? existing.runId,
          model: incoming.model ?? existing.model,
          modelDisplay: incoming.modelDisplay ?? existing.modelDisplay,
          provider: incoming.provider ?? existing.provider,
          usage: incoming.usage ?? existing.usage,
          runtimeMs: incoming.runtimeMs ?? existing.runtimeMs,
          contextTokens: incoming.contextTokens ?? existing.contextTokens,
          thinkingMode: incoming.thinkingMode ?? existing.thinkingMode,
          reasoningLevel: incoming.reasoningLevel ?? existing.reasoningLevel,
          metadata: incoming.metadata ?? existing.metadata,
        );

      default:
        if (existing.metadata?['compaction_event'] == true) {
          return incoming.copyWith(
            metadata: {...?existing.metadata, ...?incoming.metadata},
          );
        }
        return incoming;
    }
  }

  bool _shouldApplyCompactionLifecycle(
    CanonicalEvent existing,
    CanonicalEvent incoming,
  ) {
    final existingStatus = existing.metadata?['compaction_status']?.toString();
    final incomingStatus = incoming.metadata?['compaction_status']?.toString();
    final existingRank = _compactionLifecycleRank(existingStatus);
    final incomingRank = _compactionLifecycleRank(incomingStatus);
    if (existingRank == 2 && incomingRank == 2) {
      return existingStatus == incomingStatus;
    }
    return incomingRank >= existingRank;
  }

  int _compactionLifecycleRank(String? status) {
    return switch (status) {
      'completed' || 'failed' => 2,
      'started' => 1,
      _ => 0,
    };
  }

  bool _isLegacyOptimistic(CanonicalEvent event) =>
      event.metadata?['optimistic'] == true && !OptimisticUserRow.isProjected(event);

  int _findMatchingOptimisticUserMessage(CanonicalEvent incoming) {
    if (OptimisticUserRow.isProjected(incoming)) return -1;
    final requestId = incoming.metadata?['request_id']?.toString();
    if (requestId != null && requestId.isNotEmpty) {
      final byRequestId = _events.indexWhere(
        (event) =>
            event.kind == EventKind.userMessage &&
            _isLegacyOptimistic(event) &&
            event.metadata?['request_id']?.toString() == requestId,
      );
      if (byRequestId != -1) return byRequestId;
    }

    var bestIndex = -1;
    var bestDeltaMs = 1 << 62;
    for (var i = 0; i < _events.length; i += 1) {
      final event = _events[i];
      if (event.kind != EventKind.userMessage) continue;
      if (!_isLegacyOptimistic(event)) continue;
      if (event.text != incoming.text) continue;
      if (event.sessionId != incoming.sessionId) continue;

      final deltaMs = event.timestamp.difference(incoming.timestamp).abs().inMilliseconds;
      if (deltaMs < bestDeltaMs && deltaMs <= const Duration(seconds: 30).inMilliseconds) {
        bestDeltaMs = deltaMs;
        bestIndex = i;
      }
    }
    return bestIndex;
  }

  StreamTextAccumulator _mergeBufferedThinkingText(
    CanonicalEvent existing,
    String incomingText,
  ) {
    final accumulator = StreamTextAccumulator.fromView(existing.mergeTextView);
    switch (_thinkingStreamMode) {
      case ThinkingStreamMode.delta:
        accumulator.append(incomingText);
        return accumulator;
      case ThinkingStreamMode.snapshot:
        if (incomingText.isNotEmpty) accumulator.replace(incomingText);
        return accumulator;
      case ThinkingStreamMode.auto:
        // Backward-compatible fallback while bridges adopt the explicit
        // capability. Supports delta ("A" -> "B") and cumulative snapshot
        // streams ("A" -> "AB").
        _mergeBufferedAutoText(accumulator, incomingText);
        return accumulator;
    }
  }

  /// Byte-identical semantics to plain concatenation and prefix adoption:
  /// empty keeps the existing text, an equal text keeps it, a cumulative
  /// snapshot starting with the existing text replaces it, and anything else
  /// appends.
  ///
  /// Equality and prefix checks run only when the incoming length could match
  /// or contain the accumulated text, and compare against the stored segments
  /// directly, so appending a delta never materializes the accumulated answer.
  void _mergeBufferedAutoText(
    StreamTextAccumulator accumulator,
    String incomingText,
  ) {
    if (incomingText.isEmpty) return;
    if (accumulator.isEmpty) {
      accumulator.replace(incomingText);
      return;
    }
    final existingLength = accumulator.length;
    if (incomingText.length == existingLength) {
      if (accumulator.equalsText(incomingText)) return;
      accumulator.append(incomingText);
      return;
    }
    if (incomingText.length < existingLength) {
      accumulator.append(incomingText);
      return;
    }
    if (accumulator.isPrefixOf(incomingText)) {
      accumulator.replace(incomingText);
      return;
    }
    accumulator.append(incomingText);
  }

  EventStatus _advanceStatus(EventStatus current, EventStatus incoming) {
    return terminalStatusRank(incoming) >= terminalStatusRank(current) ? incoming : current;
  }

  EventStatus _mergedToolStatus(
    CanonicalEvent existing,
    CanonicalEvent incoming,
  ) {
    final hasVersionMetadata =
        existing.generation != null ||
        incoming.generation != null ||
        existing.revision != null ||
        incoming.revision != null;
    if (hasVersionMetadata && isNewerToolTerminalEvent(existing, incoming)) {
      return incoming.status;
    }
    return _advanceStatus(existing.status, incoming.status);
  }

  bool _shouldApplyToolEvent(
    CanonicalEvent existing,
    CanonicalEvent incoming,
  ) {
    if (incoming.status == EventStatus.running) {
      return existing.status == EventStatus.running;
    }
    if (existing.status == EventStatus.running) return true;

    final sameVersion = existing.generation == incoming.generation && existing.revision == incoming.revision;
    if (sameVersion && existing.revision != null) {
      return existing.status == incoming.status;
    }
    if (isNewerToolTerminalEvent(existing, incoming)) return true;
    // Fold a hydrated tool_result into an already-terminal tool_use without
    // letting status regress (status still advances through _mergedToolStatus).
    return canEnrichToolTerminal(existing, incoming);
  }

  void dispose() {}
}
