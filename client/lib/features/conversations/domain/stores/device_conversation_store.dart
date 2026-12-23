import 'dart:async';

import 'dart:collection';

import 'package:sanad_client/features/conversations/domain/models/device_conversation_store_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/device_processing_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/runtime_notice.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session_attention_state.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/execution_apply_trace_ingress.dart';
import 'package:sanad_client/features/conversations/domain/models/session_execution_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/pending_suspended_request_registry.dart';
import 'package:sanad_client/features/conversations/domain/stores/session_execution_registry.dart';
import 'package:sanad_client/features/conversations/domain/stores/pending_steer_projection.dart';
import 'package:sanad_client/features/conversations/domain/models/session_route_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_record.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_send_now_result.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/stores/session_route_registry.dart';

import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';
import 'package:sanad_client/features/conversations/domain/stores/canonical_timeline_reconciler.dart';
import 'package:sanad_client/features/conversations/domain/stores/stream_delta_order_gate.dart';

class _RetainedSessionHistory {
  final List<CanonicalEvent> messages;
  final bool hasMore;
  final String? nextCursor;
  final bool hasNewer;
  final String? nextNewerCursor;
  final int? displayedHistoryGeneration;

  const _RetainedSessionHistory({
    required this.messages,
    required this.hasMore,
    required this.nextCursor,
    required this.hasNewer,
    required this.nextNewerCursor,
    required this.displayedHistoryGeneration,
  });
}

class DeviceConversationStore {
  static const int _maxRetainedSessionHistories = 2;

  final ConversationState _conversation;
  final StreamDeltaOrderGate _streamGate;
  final StreamController<List<CanonicalEvent>> _messagesController = StreamController<List<CanonicalEvent>>.broadcast();
  final StreamController<List<CanonicalEvent>> _queuedMessagesController =
      StreamController<List<CanonicalEvent>>.broadcast();
  final StreamController<DeviceProcessingSnapshot> _processingController =
      StreamController<DeviceProcessingSnapshot>.broadcast();
  final StreamController<DeviceSuspendedRequest?> _pendingSuspendedController =
      StreamController<DeviceSuspendedRequest?>.broadcast();
  final StreamController<RuntimeNotice?> _runtimeNoticeController = StreamController<RuntimeNotice?>.broadcast();
  final StreamController<Map<String, SessionAttentionState>> _attentionController =
      StreamController<Map<String, SessionAttentionState>>.broadcast();
  final StreamController<Map<String, SessionRouteSnapshot>> _routeController =
      StreamController<Map<String, SessionRouteSnapshot>>.broadcast();
  final StreamController<StopDraftRecovery> _stopRecoveryController = StreamController<StopDraftRecovery>.broadcast();
  final StreamController<StopRecoveryHistorySnapshot> _stopRecoveryHistoryController =
      StreamController<StopRecoveryHistorySnapshot>.broadcast();
  final StreamController<PendingSteerSendNowResult> _pendingSteerSendNowResultController = StreamController<PendingSteerSendNowResult>.broadcast();

  String? _currentSessionId;
  bool _isDraftSession = false;
  bool _isDraftProcessing = false;
  String? _pendingSessionRequestId;
  final Set<String> _processingSessionIds = {};
  final SessionExecutionRegistry _executionRegistry = SessionExecutionRegistry();
  final SessionRouteRegistry _routeRegistry = SessionRouteRegistry();
  final ExecutionApplyTraceIngress _executionTrace;
  final PendingSuspendedRequestRegistry _pendingSuspendedRegistry = PendingSuspendedRequestRegistry();
  final Map<String, RuntimeNotice> _runtimeNoticeBySessionId = {};
  final List<CanonicalEvent> _queuedMessages = [];
  late final PendingSteerProjection _pendingSteerProjection = PendingSteerProjection(
    conversation: _conversation,
    getCurrentSessionId: () => _currentSessionId,
    emitMessages: _emitMessages,
  );
  bool _historyHasMore = false;
  String? _historyNextCursor;
  bool _historyHasNewer = false;
  String? _historyNextNewerCursor;

  /// The daemon's rewrite-only generation that the loaded window was read at.
  ///
  /// Kept beside the pagination state and never persisted: a window restored
  /// from disk has no proven provenance, so it reads as unknown and must be
  /// revalidated before any row is retained across a reconcile.
  int? _displayedHistoryGeneration;
  final LinkedHashMap<String, _RetainedSessionHistory> _retainedSessionHistories =
      LinkedHashMap<String, _RetainedSessionHistory>();

  /// The latest typed refusal (`final_answer.error_code`) of each session.
  ///
  /// A turn refused before it starts persists no durable history, so the
  /// refusal can only be delivered live. It is retained until the conversation
  /// moves on with an accepted user message, so an authoritative history swap
  /// cannot silently drop the user's only record of the send.
  final Map<String, CanonicalEvent> _refusedTurnsBySession = {};

  DeviceConversationStore({
    ThinkingStreamMode thinkingStreamMode = ThinkingStreamMode.auto,
    DeviceConversationStoreSnapshot? initialSnapshot,
    StreamDeltaOrderGate? streamDeltaGate,
    ConversationLatencyTrace? latencyTrace,
  }) : _conversation = ConversationState(
         thinkingStreamMode: thinkingStreamMode,
       ),
       _streamGate = streamDeltaGate ?? StreamDeltaOrderGate(),
       _executionTrace = ExecutionApplyTraceIngress(latencyTrace ?? ConversationLatencyTrace.instance) {
    if (initialSnapshot != null) {
      _conversation.setHistory(initialSnapshot.messages);
      _currentSessionId = initialSnapshot.currentSessionId;
      _isDraftSession = initialSnapshot.isDraftSession;
      _isDraftProcessing = initialSnapshot.isDraftProcessing;
      _pendingSessionRequestId = initialSnapshot.pendingSessionRequestId;
      for (final snapshot in initialSnapshot.executionSnapshots.values) {
        _executionRegistry.apply(snapshot);
      }
      for (final snapshot in initialSnapshot.routeSnapshots.values) {
        _routeRegistry.apply(snapshot);
      }
      for (final entry in initialSnapshot.pendingSuspendedRequests.entries) {
        _pendingSuspendedRegistry.put(entry.value, sessionIdOverride: entry.key);
      }
      _runtimeNoticeBySessionId.addAll(initialSnapshot.runtimeNotices);
      _pendingSteerProjection.restore(initialSnapshot.pendingSteers);
      _historyHasMore = initialSnapshot.historyHasMore;
      _historyNextCursor = initialSnapshot.historyNextCursor;
      _historyHasNewer = initialSnapshot.historyHasNewer;
      _historyNextNewerCursor = initialSnapshot.historyNextNewerCursor;
      final pending = initialSnapshot.pendingSuspendedRequest;
      if (pending != null && pending.sessionId.isNotEmpty) {
        _pendingSuspendedRegistry.put(pending);
      }
      final notice = initialSnapshot.runtimeNotice;
      if (notice != null && notice.sessionId.isNotEmpty) {
        _runtimeNoticeBySessionId[notice.sessionId] = notice;
      }
      _syncProcessingProjection();
    }
    _messagesController.add(_conversation.events);
    _emitProcessing();
    _pendingSuspendedController.add(currentPendingSuspendedRequest);
    _runtimeNoticeController.add(currentRuntimeNotice);
    _emitAttention();
    _emitQueuedMessages();
  }

  Stream<List<CanonicalEvent>> get messages => _messagesController.stream;
  Stream<List<CanonicalEvent>> get queuedMessages => _queuedMessagesController.stream;
  Stream<DeviceProcessingSnapshot> get processing => _processingController.stream;
  Stream<DeviceSuspendedRequest?> get pendingSuspendedRequest => _pendingSuspendedController.stream;
  Stream<RuntimeNotice?> get runtimeNotice => _runtimeNoticeController.stream;
  Stream<Map<String, SessionAttentionState>> get attentionStates => _attentionController.stream;
  Stream<Map<String, SessionRouteSnapshot>> get routeSnapshots => _routeController.stream;
  Stream<StopDraftRecovery> get stopRecoveries => _stopRecoveryController.stream;
  Stream<StopRecoveryHistorySnapshot> get stopRecoveryHistory => _stopRecoveryHistoryController.stream;
  Stream<PendingSteerSendNowResult> get pendingSteerSendNowResults => _pendingSteerSendNowResultController.stream;
  List<CanonicalEvent> get currentMessages => _conversation.events;
  List<CanonicalEvent> get currentQueuedMessages => List.unmodifiable(_queuedMessages);
  String? get currentSessionId => _currentSessionId;
  bool get historyHasMore => _historyHasMore;
  String? get historyNextCursor => _historyNextCursor;
  bool get historyHasNewer => _historyHasNewer;
  String? get historyNextNewerCursor => _historyNextNewerCursor;

  /// The rewrite-only generation of the rows this store currently shows, or
  /// `null` when the window's provenance is unknown (a restored snapshot, an
  /// older daemon, or a navigation that has not hydrated yet).
  int? get displayedHistoryGeneration => _displayedHistoryGeneration;
  bool get isDraftSession => _isDraftSession;
  String? get pendingSessionRequestId => _pendingSessionRequestId;
  DeviceSuspendedRequest? get currentPendingSuspendedRequest =>
      _currentSessionId == null ? null : _pendingSuspendedRegistry.sortedFor(_currentSessionId!).firstOrNull;
  List<DeviceSuspendedRequest> get currentPendingSuspendedRequests =>
      _currentSessionId == null ? const [] : _pendingSuspendedRegistry.sortedFor(_currentSessionId!);
  RuntimeNotice? get currentRuntimeNotice =>
      _currentSessionId == null ? null : _runtimeNoticeBySessionId[_currentSessionId!];
  bool get isProcessing => processingSnapshot.isProcessing;
  bool get isCurrentConversationProcessing {
    if (_isDraftSession) return _isDraftProcessing;
    if (_currentSessionId != null) {
      return _processingSessionIds.contains(_currentSessionId);
    }
    return _isDraftSession && _isDraftProcessing;
  }

  DeviceProcessingSnapshot get processingSnapshot => DeviceProcessingSnapshot(
    isDraftProcessing: _isDraftProcessing,
    sessionIds: Set.unmodifiable(_processingSessionIds),
  );

  DeviceConversationStoreSnapshot get snapshot => DeviceConversationStoreSnapshot(
    messages: List<CanonicalEvent>.unmodifiable(_conversation.events),
    currentSessionId: _currentSessionId,
    isDraftSession: _isDraftSession,
    isDraftProcessing: _isDraftProcessing,
    pendingSessionRequestId: _pendingSessionRequestId,
    processingSessionIds: Set<String>.unmodifiable(_processingSessionIds),
    pendingSuspendedRequest: currentPendingSuspendedRequest,
    runtimeNotice: currentRuntimeNotice,
    executionSnapshots: _executionRegistry.snapshotsBySessionId,
    pendingSuspendedRequests: _pendingSuspendedRegistry.firstBySession(),
    runtimeNotices: Map.unmodifiable(_runtimeNoticeBySessionId),
    routeSnapshots: _routeRegistry.routesBySessionId,
    pendingSteers: _pendingSteerProjection.pendingSteersBySessionId,
    historyHasMore: _historyHasMore,
    historyNextCursor: _historyNextCursor,
    historyHasNewer: _historyHasNewer,
    historyNextNewerCursor: _historyNextNewerCursor,
  );

  Map<String, SessionRouteSnapshot> get currentRouteSnapshots => _routeRegistry.routesBySessionId;

  SessionRouteSnapshot? routeSnapshotFor(String sessionId) => _routeRegistry.routeFor(sessionId);

  Map<String, SessionAttentionState> get currentAttentionStates {
    final sessionIds = <String>{
      if (_currentSessionId case final sessionId?) sessionId,
      ..._executionRegistry.snapshotsBySessionId.keys,
      ..._runtimeNoticeBySessionId.keys,
      ..._pendingSuspendedRegistry.sessionIds,
    };
    return Map.unmodifiable({
      for (final sessionId in sessionIds) sessionId: attentionStateFor(sessionId),
    });
  }

  SessionAttentionState attentionStateFor(String sessionId) {
    final pending = _pendingSuspendedRegistry.sortedFor(sessionId);
    return SessionAttentionState(
      sessionId: sessionId,
      executionSnapshot: _executionRegistry.snapshotFor(sessionId),
      runtimeNotice: _runtimeNoticeBySessionId[sessionId],
      pendingSuspendedRequest: pending.firstOrNull,
      pendingSuspendedRequests: pending,
    );
  }

  bool isSessionProcessing(String? sessionId) => processingSnapshot.isSessionProcessing(sessionId);
  bool canStopSession(String? sessionId) => sessionId != null && attentionStateFor(sessionId).executionSnapshot.canStop;

  bool activateSession(String sessionId) {
    if (_currentSessionId == sessionId) return false;
    _streamGate.resetSession(_currentSessionId);
    _retainCurrentSessionHistory();
    _currentSessionId = sessionId;
    _isDraftSession = false;
    _pendingSessionRequestId = null;
    final retained = _retainedSessionHistories.remove(sessionId);
    if (retained == null) {
      _conversation.clear();
      _historyHasMore = false;
      _historyNextCursor = null;
      _historyHasNewer = false;
      _historyNextNewerCursor = null;
      _displayedHistoryGeneration = null;
    } else {
      _conversation.setHistory(retained.messages);
      _historyHasMore = retained.hasMore;
      _historyNextCursor = retained.nextCursor;
      _historyHasNewer = retained.hasNewer;
      _historyNextNewerCursor = retained.nextNewerCursor;
      _displayedHistoryGeneration = retained.displayedHistoryGeneration;
    }
    _queuedMessages.clear();
    _emitMessages();
    _emitQueuedMessages();
    _emitPendingSuspended();
    _emitRuntimeNotice();
    return retained != null;
  }

  void _retainCurrentSessionHistory() {
    final sessionId = _currentSessionId;
    if (sessionId == null || _isDraftSession || _conversation.events.isEmpty) {
      return;
    }
    _retainedSessionHistories.remove(sessionId);
    _retainedSessionHistories[sessionId] = _RetainedSessionHistory(
      messages: List<CanonicalEvent>.from(_conversation.events),
      hasMore: _historyHasMore,
      nextCursor: _historyNextCursor,
      hasNewer: _historyHasNewer,
      nextNewerCursor: _historyNextNewerCursor,
      displayedHistoryGeneration: _displayedHistoryGeneration,
    );
    while (_retainedSessionHistories.length > _maxRetainedSessionHistories) {
      _retainedSessionHistories.remove(_retainedSessionHistories.keys.first);
    }
  }

  void beginNewSession() {
    _streamGate.resetSession(_currentSessionId);
    _retainCurrentSessionHistory();
    _currentSessionId = null;
    _isDraftSession = true;
    _pendingSessionRequestId = null;
    _conversation.clear();
    _queuedMessages.clear();
    _historyHasMore = false;
    _historyNextCursor = null;
    _historyHasNewer = false;
    _historyNextNewerCursor = null;
    _displayedHistoryGeneration = null;
    _emitMessages();
    _emitQueuedMessages();
    _emitPendingSuspended();
    _emitRuntimeNotice();
  }

  void beginOutgoingRequest({
    required String requestId,
    String? sessionId,
    bool isDraftRequest = false,
  }) {
    final before = processingSnapshot;
    if (isDraftRequest || sessionId == null) {
      _isDraftProcessing = true;
    }

    _currentSessionId = sessionId;
    if (isDraftRequest || sessionId == null) {
      _isDraftSession = true;
      _pendingSessionRequestId = requestId;
    } else {
      _isDraftSession = false;
      _pendingSessionRequestId = null;
    }

    _emitProcessingIfChanged(before);
  }

  void stopCurrentSession({String? sessionId}) {
    final before = processingSnapshot;
    final targetSessionId = sessionId ?? _currentSessionId;
    if (targetSessionId == null) {
      _isDraftProcessing = false;
    }
    _emitProcessingIfChanged(before);
  }

  bool adoptCreatedSession({
    required String createdSessionId,
    required String? requestId,
  }) {
    final isExpectedDraftSession =
        _isDraftSession && _pendingSessionRequestId != null && requestId == _pendingSessionRequestId;
    if (_isDraftSession && !isExpectedDraftSession) {
      return false;
    }
    if (_currentSessionId != null && createdSessionId != _currentSessionId) {
      return false;
    }

    final before = processingSnapshot;
    _currentSessionId = createdSessionId;
    _isDraftSession = false;
    if (_isDraftProcessing) {
      _isDraftProcessing = false;
    }
    _pendingSessionRequestId = null;
    _emitProcessingIfChanged(before);
    return true;
  }

  bool shouldAcceptStreamingEvent(String? sessionId) {
    return _currentSessionId != null && sessionId != null && sessionId == _currentSessionId;
  }

  void setThinkingStreamMode(ThinkingStreamMode mode) {
    _conversation.updateThinkingStreamMode(mode);
  }

  void apply(CanonicalEvent event) {
    for (final admitted in _streamGate.admit(event)) {
      _applyCanonical(admitted);
      _sealClosedStep(admitted);
    }
  }

  /// Wires the owner's repair query and the peer's declared support.
  ///
  /// The gate is the single owner of stream ordering; the transport only says
  /// how to ask one question. Passing `supported: false` disables repair
  /// requests without changing how arrivals are ordered.
  void attachStreamRepair({
    StreamRepairRequest? request,
    bool? supported,
  }) {
    _streamGate.configure(repair: request, applyAdopted: _applyAdoptedStream);
    if (supported != null) _streamGate.setRepairEnabled(supported);
  }

  /// Closes a step whose terminal event the transport recognised without a
  /// canonical row (for example a stop).
  void noteStreamTerminal({
    String? sessionId,
    String? modelStepId,
    String? runId,
    bool turnTerminal = false,
  }) {
    _streamGate.noteTerminal(
      sessionId: sessionId,
      modelStepId: modelStepId,
      runId: runId,
      turnTerminal: turnTerminal,
    );
  }

  void _applyAdoptedStream(List<CanonicalEvent> events) {
    for (final event in events) {
      _applyCanonical(event);
      _sealClosedStep(event);
    }
  }

  /// A terminal row of one step closes its stream keys, so a late delta of that
  /// step is dropped instead of appending after the final answer.
  void _sealClosedStep(CanonicalEvent event) {
    final isStreamTerminal =
        (event.kind == EventKind.thinking || event.kind == EventKind.reasoning) &&
        event.status != EventStatus.running;
    final isTurnTerminal =
        (event.kind == EventKind.finalAnswer && event.status == EventStatus.done) ||
        event.kind == EventKind.error;
    final isToolStep = event.kind == EventKind.toolCall;
    if (!isStreamTerminal && !isTurnTerminal && !isToolStep) return;
    _streamGate.noteTerminal(
      sessionId: event.sessionId,
      modelStepId: event.modelStepId,
      runId: event.runId,
      turnTerminal: isTurnTerminal,
    );
  }

  void _applyCanonical(CanonicalEvent event) {
    final isQueued = event.metadata?['queued'] == true;
    if (isQueued) {
      final reqId = event.metadata?['request_id'];
      final existingIndex = _queuedMessages.indexWhere(
        (e) => e.metadata?['request_id'] == reqId,
      );
      if (existingIndex != -1) {
        _queuedMessages[existingIndex] = event;
      } else {
        _queuedMessages.add(event);
      }
      _emitQueuedMessages();
    } else {
      final reqId = event.metadata?['request_id'];
      if (reqId != null) {
        _queuedMessages.removeWhere((e) => e.metadata?['request_id'] == reqId);
        _emitQueuedMessages();
      }
      _conversation.apply(event);
      _trackRefusedTurn(event);
      if (event.kind == EventKind.userMessage) _pendingSteerProjection.reconcileCurrentPendingSteerProjections();
      _pendingSteerProjection.moveCurrentPendingSteersToTail();
      _emitMessages();
    }
  }

  /// A typed refusal is retained because no durable history will ever carry it:
  /// the turn was rejected before the root message was persisted. An accepted
  /// user message supersedes it, because the conversation has moved on.
  void _trackRefusedTurn(CanonicalEvent event) {
    final sessionId = event.sessionId;
    if (sessionId == null || sessionId.isEmpty) return;
    if (event.kind == EventKind.finalAnswer &&
        event.metadata?['error_code']?.toString().isNotEmpty == true) {
      _refusedTurnsBySession[sessionId] = event;
      return;
    }
    if (event.kind == EventKind.userMessage) {
      _refusedTurnsBySession.remove(sessionId);
    }
  }

  /// Re-append the retained refusal of [sessionId] when the hydrated history
  /// does not already represent the same request.
  List<CanonicalEvent> _withRetainedRefusal(
    List<CanonicalEvent> events,
    String? sessionId,
  ) {
    if (sessionId == null) return events;
    final retained = _refusedTurnsBySession[sessionId];
    if (retained == null) return events;
    final requestId = retained.requestId;
    final represented = events.any(
      (event) =>
          event.id == retained.id ||
          (requestId != null && event.requestId == requestId),
    );
    if (represented) {
      _refusedTurnsBySession.remove(sessionId);
      return events;
    }
    return [...events, retained];
  }

  /// Projects a pending-steer lifecycle row into the timeline.
  void applyPendingSteer(PendingSteerRecord record) => _pendingSteerProjection.applyPendingSteer(record);

  /// Replaces this session's pending-steer lifecycle rows with the daemon's
  /// authoritative hydration payload.
  void hydratePendingSteers(
    Iterable<PendingSteerRecord> records, {
    required String sessionId,
  }) => _pendingSteerProjection.hydratePendingSteers(records, sessionId: sessionId);

  void applyStopRecovery(StopDraftRecovery recovery) {
    _pendingSteerProjection.recoverStoppedInputs(recovery);
    if (recovery.recoveryReason != 'pending_delete') {
      removeQueuedMessagesForSession(recovery.sessionId);
    }
    if (!_stopRecoveryController.isClosed) {
      _stopRecoveryController.add(recovery);
    }
  }

  void recordStopRecoveryHistory(
    String sessionId, {
    String? stopRequestId,
  }) {
    if (!_stopRecoveryHistoryController.isClosed) {
      _stopRecoveryHistoryController.add(
        StopRecoveryHistorySnapshot(
          sessionId: sessionId,
          stopRequestId: stopRequestId,
        ),
      );
    }
  }

  /// Projects the daemon's cancel outcome onto the current session's
  /// pending-steer row.
  void applyPendingSteerCancelOutcome(String requestId, String outcome) =>
      _pendingSteerProjection.applyPendingSteerCancelOutcome(requestId, outcome);

  /// Applies a send-now result and publishes it to settle in-flight intent.
  void applyPendingSteerSendNowResult(PendingSteerSendNowResult result) {
    _pendingSteerProjection.applyPendingSteerSendNowResult(result);
    if (!_pendingSteerSendNowResultController.isClosed) _pendingSteerSendNowResultController.add(result);
  }

  void applyQueueMutationOutcome(String requestId, String outcome) {
    final index = _queuedMessages.indexWhere(
      (event) => event.requestId == requestId,
    );
    if (index == -1) return;
    _queuedMessages[index] = _queuedMessages[index].copyWith(
      metadata: {
        ...?_queuedMessages[index].metadata,
        'queue_mutation_outcome': outcome,
      },
    );
    _emitQueuedMessages();
  }

  void setHistory(
    List<CanonicalEvent> events, {
    bool hasMore = false,
    String? nextCursor,
    bool hasNewer = false,
    String? nextNewerCursor,
    int? displayedHistoryGeneration,
  }) {
    _conversation.setHistory(
      _withRetainedRefusal(events, _currentSessionId),
    );
    _streamGate.adoptBaseline(sessionId: _currentSessionId, events: events);
    _pendingSteerProjection.reconcileCurrentPendingSteerProjections();
    _historyHasMore = hasMore && nextCursor != null;
    _historyNextCursor = _historyHasMore ? nextCursor : null;
    _historyHasNewer = hasNewer && nextNewerCursor != null;
    _historyNextNewerCursor = _historyHasNewer ? nextNewerCursor : null;
    _displayedHistoryGeneration = displayedHistoryGeneration;
    _emitMessages();
  }

  bool prependHistory(
    List<CanonicalEvent> events, {
    required bool hasMore,
    required String? nextCursor,
    required String requestedCursor,
  }) {
    if (_historyNextCursor != requestedCursor) return false;
    _conversation.setHistory(
      CanonicalTimelineReconciler.fold([
        ...events,
        ..._conversation.events,
      ], allowLegacyUserFallback: true),
    );
    _pendingSteerProjection.reconcileCurrentPendingSteerProjections();
    final advanced = nextCursor != null && nextCursor != requestedCursor;
    _historyHasMore = hasMore && advanced;
    _historyNextCursor = _historyHasMore ? nextCursor : null;
    _emitMessages();
    return events.isNotEmpty || !_historyHasMore;
  }

  bool appendHistory(
    List<CanonicalEvent> events, {
    required bool hasNewer,
    required String? nextNewerCursor,
    required String requestedCursor,
  }) {
    if (_historyNextNewerCursor != requestedCursor) return false;
    final newer = List<CanonicalEvent>.from(events);
    _conversation.setHistory(
      CanonicalTimelineReconciler.fold([
        ..._conversation.events,
        ...newer,
      ], allowLegacyUserFallback: true),
    );
    _pendingSteerProjection.reconcileCurrentPendingSteerProjections();
    final advanced = nextNewerCursor != null && nextNewerCursor != requestedCursor;
    _historyHasNewer = hasNewer && advanced;
    _historyNextNewerCursor = _historyHasNewer ? nextNewerCursor : null;
    _emitMessages();
    return newer.isNotEmpty || !_historyHasNewer;
  }

  bool applyTurnReplayAccepted({
    required String sessionId,
    required String targetRequestId,
    String? targetTurnId,
    String? targetRunId,
    String? targetMessageId,
  }) {
    if (_currentSessionId != sessionId) return false;
    final hidden = _conversation.hideSupersededTail(
      sessionId: sessionId,
      targetRequestId: targetRequestId,
      turnId: targetTurnId,
      runId: targetRunId,
      messageId: targetMessageId,
    );
    if (hidden) {
      _emitMessages();
    }
    return hidden;
  }

  void setQueuedMessages(List<CanonicalEvent> events) {
    _queuedMessages.clear();
    _queuedMessages.addAll(events);
    _emitQueuedMessages();
  }

  void removeQueuedMessagesForSession(String? sessionId) {
    if (sessionId == null) return;
    _queuedMessages.removeWhere((event) => event.sessionId == sessionId);
    _emitQueuedMessages();
  }

  void removeQueuedMessage(String requestId) {
    final before = _queuedMessages.length;
    _queuedMessages.removeWhere((event) => event.requestId == requestId);
    if (_queuedMessages.length != before) {
      _emitQueuedMessages();
    }
  }

  int get pendingRequestSeq => _pendingSuspendedRegistry.mutationSeq;

  void setPendingSuspendedRequest(DeviceSuspendedRequest? request, {bool recordArrival = true}) {
    if (request == null) {
      if (_currentSessionId case final sessionId?) {
        _pendingSuspendedRegistry.remove(sessionId);
      }
    } else if (request.sessionId.isNotEmpty) {
      _pendingSuspendedRegistry.put(request, recordArrival: recordArrival);
    }
    _emitPendingSuspended();
    _emitAttention();
  }

  void setRuntimeNotice(RuntimeNotice? notice) {
    if (notice == null || notice.sessionId.isEmpty) {
      return;
    }
    final executionRevision = notice.executionRevision;
    if (executionRevision != null && executionRevision < _executionRegistry.snapshotFor(notice.sessionId).revision) {
      return;
    }
    _runtimeNoticeBySessionId[notice.sessionId] = notice;
    _emitRuntimeNotice();
    _emitAttention();
  }

  void clearRuntimeNotice({
    String? sessionId,
    String? requestId,
    int? executionRevision,
  }) {
    final targetSessionId = sessionId ?? _currentSessionId;
    if (targetSessionId == null || targetSessionId.isEmpty) {
      return;
    }
    final current = _runtimeNoticeBySessionId[targetSessionId];
    if (current == null || (requestId != null && current.requestId != requestId)) {
      return;
    }
    if (executionRevision != null &&
        current.executionRevision != null &&
        executionRevision < current.executionRevision!) {
      return;
    }
    if (_runtimeNoticeBySessionId.remove(targetSessionId) != null) {
      _emitRuntimeNotice();
      _emitAttention();
    }
  }

  void clearPendingSuspendedRequest({String? requestId}) {
    final sessionId = _currentSessionId;
    if (sessionId == null) return;
    clearPendingSuspendedRequestForSession(sessionId, requestId: requestId);
  }

  void clearPendingSuspendedRequestForSession(
    String sessionId, {
    String? requestId,
  }) {
    final bool changed;
    if (requestId != null) {
      changed = _pendingSuspendedRegistry.remove(sessionId, requestId: requestId);
    } else {
      // A clear-all never ends a card a live background task still owns: the
      // Agent keeps waiting on it (its answer, its own cancel, or its deadline
      // ends it), so a turn-terminal event or Stop cannot evict it.
      final liveOwned = _liveBackgroundOwnedRequestIds(sessionId);
      changed = liveOwned.isEmpty
          ? _pendingSuspendedRegistry.remove(sessionId)
          : _pendingSuspendedRegistry.retainLive(sessionId, liveOwned);
    }
    if (!changed) return;
    _emitPendingSuspended();
    _emitAttention();
  }

  /// Pending cards of [sessionId] whose call a live background task owns.
  ///
  /// The moved row carries the durable task state, so a card stays while that
  /// task runs or waits for the user, and stops being protected once the
  /// durable second entry settles it.
  Set<String> _liveBackgroundOwnedRequestIds(String sessionId) {
    final liveCallIds = <String>{
      for (final event in _conversation.events)
        if (event.background?.isRunning == true &&
            (event.sessionId == null || event.sessionId == sessionId))
          if (event.toolCallId case final id? when id.isNotEmpty) id,
    };
    if (liveCallIds.isEmpty) return const {};
    return {
      for (final request in _pendingSuspendedRegistry.sortedFor(sessionId))
        if (liveCallIds.contains(request.toolCallId)) request.requestId,
    };
  }

  /// Clears every pending card of [sessionId] except [requestIds].
  void retainPendingSuspendedRequestsForSession(String sessionId, Set<String> requestIds) {
    if (!_pendingSuspendedRegistry.retainLive(sessionId, requestIds)) return;
    _emitPendingSuspended();
    _emitAttention();
  }

  SessionExecutionApplyResult applyExecutionSnapshot(
    SessionExecutionSnapshot snapshot, {
    ExecutionApplySource source = ExecutionApplySource.live, int? arrivedAtMicros,
  }) {
    final retained = _executionTrace.enabled && _executionTrace.hadRetainedState(_executionRegistry, snapshot.sessionId);
    final result = _executionRegistry.apply(snapshot);
    if (result.changed) {
      final notice = _runtimeNoticeBySessionId[snapshot.sessionId];
      if (notice?.executionRevision != null && notice!.executionRevision! < result.current.revision) {
        _runtimeNoticeBySessionId.remove(snapshot.sessionId);
        _emitRuntimeNotice();
      }
      final before = processingSnapshot;
      _syncProcessingProjection();
      _emitProcessingIfChanged(before);
      _emitAttention();
    }
    _executionTrace.record(result, source: source, arrivedAtMicros: arrivedAtMicros, hadRetainedState: retained);
    return result;
  }

  SessionExecutionApplyResult applyExecutionPayload(
    Map<String, dynamic> payload, {
    String? expectedSessionId,
  }) {
    final arrivalMicros = _executionTrace.captureArrival();
    return applyExecutionSnapshot(
      SessionExecutionSnapshot.fromJson(payload, expectedSessionId: expectedSessionId),
      arrivedAtMicros: arrivalMicros,
    );
  }

  SessionExecutionApplyResult hydrateExecutionSnapshot(
    Map<String, dynamic>? payload, {
    required String sessionId,
    ExecutionApplySource source = ExecutionApplySource.hydration,
  }) => applyExecutionSnapshot(
    SessionExecutionSnapshot.fromNullablePayload(payload, sessionId: sessionId), source: source,
  );

  void hydrateSessionState(
    Map<String, dynamic> payload, {
    required String sessionId,
    ExecutionApplySource source = ExecutionApplySource.hydration,
    int? pendingStateSeq,
  }) {
    final executionPayload = payload['execution_snapshot'];
    hydrateExecutionSnapshot(
      executionPayload is Map ? Map<String, dynamic>.from(executionPayload) : null,
      sessionId: sessionId, source: source,
    );

    final rawRoute = payload['route_snapshot'];
    final routePayload = rawRoute is Map
        ? Map<String, dynamic>.from(rawRoute)
        : payload.containsKey('route_revision')
        ? Map<String, dynamic>.from(payload)
        : null;
    if (routePayload != null) {
      routePayload['session_id'] ??= sessionId;
      applyRoutePayload(routePayload, expectedSessionId: sessionId);
    }

    final rawAttention = payload['attention_state'];
    final attention = rawAttention is Map ? Map<String, dynamic>.from(rawAttention) : const <String, dynamic>{};
    final rawPendingIds = payload.containsKey('pending_permission_request_ids')
        ? payload['pending_permission_request_ids']
        : attention['pending_permission_request_ids'];
    final hasCompletePendingIds =
        rawPendingIds is List && rawPendingIds.every((id) => id is String && id.isNotEmpty);
    final hasSingletonField =
        payload.containsKey('pending_permission_request') || attention.containsKey('pending_permission_request');
    final rawPermission = hasSingletonField
        ? (payload['pending_permission_request'] ?? attention['pending_permission_request'])
        : null;
    final singleton = rawPermission is Map
        ? DeviceSuspendedRequest.fromJson({
            ...Map<String, dynamic>.from(rawPermission),
            'session_id': sessionId,
          })
        : null;
    if (_pendingSuspendedRegistry.reconcileSnapshot(
      sessionId,
      completeIds: hasCompletePendingIds ? rawPendingIds.cast<String>().toSet() : null,
      singleton: singleton,
      hasSingletonField: hasSingletonField,
      sinceSeq: pendingStateSeq,
      protectedIds: _liveBackgroundOwnedRequestIds(sessionId),
    )) {
      _emitPendingSuspended();
      _emitAttention();
    }

    if (payload.containsKey('runtime_notice') || attention.containsKey('runtime_notice')) {
      final rawNotice = payload['runtime_notice'] ?? attention['runtime_notice'];
      if (rawNotice is Map) {
        final noticePayload = Map<String, dynamic>.from(rawNotice);
        noticePayload['execution_revision'] ??= _executionRegistry.snapshotFor(sessionId).revision;
        setRuntimeNotice(
          RuntimeNotice.fromJson({...noticePayload, 'session_id': sessionId}),
        );
      } else {
        clearRuntimeNotice(sessionId: sessionId);
      }
    }
  }

  SessionRouteApplyResult applyRoutePayload(
    Map<String, dynamic> payload, {
    String? expectedSessionId,
  }) {
    final result = _routeRegistry.applyPayload(
      payload,
      expectedSessionId: expectedSessionId,
    );
    if (result.changed) _emitRoutes();
    return result;
  }

  void removeThinkingByRunId(String? runId) {
    if (runId == null || runId.isEmpty) return;
    _conversation.removeThinkingByRunId(runId);
    _emitMessages();
  }

  void removeRunningThinkingForSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return;
    _conversation.removeRunningThinkingForSession(sessionId);
    _emitMessages();
  }

  void removeRunningThinkingStep({
    required String? modelStepId,
    String? runId,
    String? sessionId,
  }) {
    if (modelStepId == null || modelStepId.isEmpty) return;
    final changed = _conversation.removeRunningThinkingStep(
      modelStepId: modelStepId,
      runId: runId,
      sessionId: sessionId,
    );
    if (changed) _emitMessages();
  }

  void cancelRunningToolsForRun({
    required String runId,
    String? sessionId,
    String message = 'Command cancelled by user.',
  }) {
    final hadRunningTools = _conversation.events.any(
      (event) =>
          event.kind == EventKind.toolCall &&
          event.status == EventStatus.running &&
          event.runId == runId &&
          (sessionId == null || event.sessionId == sessionId),
    );
    if (!hadRunningTools) return;
    _conversation.cancelRunningToolsForRun(
      runId: runId,
      sessionId: sessionId,
      message: message,
    );
    _emitMessages();
  }

  void updateProcessingState(String? type, String? sessionId) {
    // Compatibility no-op. Session processing is projected exclusively from
    // authoritative execution snapshots.
  }

  void _emitProcessingIfChanged(DeviceProcessingSnapshot before) {
    final after = processingSnapshot;
    if (before.isDraftProcessing == after.isDraftProcessing &&
        before.sessionIds.length == after.sessionIds.length &&
        before.sessionIds.containsAll(after.sessionIds)) {
      return;
    }
    _emitProcessing();
  }

  void _emitProcessing() {
    if (!_processingController.isClosed) {
      _processingController.add(processingSnapshot);
    }
  }

  void dispose() {
    _streamGate.dispose();
    unawaited(_messagesController.close());
    unawaited(_queuedMessagesController.close());
    unawaited(_processingController.close());
    unawaited(_pendingSuspendedController.close());
    unawaited(_runtimeNoticeController.close());
    unawaited(_attentionController.close());
    unawaited(_routeController.close());
    unawaited(_stopRecoveryController.close());
    unawaited(_stopRecoveryHistoryController.close());
    unawaited(_pendingSteerSendNowResultController.close());
  }

  void _emitMessages() {
    if (!_messagesController.isClosed) {
      _messagesController.add(_conversation.events);
    }
  }

  void _emitQueuedMessages() {
    if (!_queuedMessagesController.isClosed) {
      _queuedMessagesController.add(List.unmodifiable(_queuedMessages));
    }
  }

  void _emitPendingSuspended() {
    if (!_pendingSuspendedController.isClosed) {
      _pendingSuspendedController.add(currentPendingSuspendedRequest);
    }
  }

  void _emitRuntimeNotice() {
    if (!_runtimeNoticeController.isClosed) {
      _runtimeNoticeController.add(currentRuntimeNotice);
    }
  }

  void _syncProcessingProjection() {
    _processingSessionIds
      ..clear()
      ..addAll(
        _executionRegistry.snapshotsBySessionId.values
            .where((snapshot) => snapshot.isExecuting)
            .map((snapshot) => snapshot.sessionId),
      );
  }

  void _emitAttention() {
    if (!_attentionController.isClosed) {
      _attentionController.add(currentAttentionStates);
    }
  }

  void _emitRoutes() {
    if (!_routeController.isClosed) {
      _routeController.add(currentRouteSnapshots);
    }
  }
}
