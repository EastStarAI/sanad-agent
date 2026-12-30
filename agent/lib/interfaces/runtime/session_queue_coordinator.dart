import 'dart:async';

import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_session_sync.dart';
import 'package:sanad_agent/core/secrets_redactor.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'conversation_hooks_gate.dart';
import 'promoted_batch_continuation.dart';
import 'session_run_trace.dart';
import 'session_turn_request_helpers.dart';

class QueuedRun {
  final GatewayEvent event;
  final AgentTurnRequest request;
  final bool isResume;
  final String? workItemId;
  final TurnStageTrace? trace;
  final bool restored;

  const QueuedRun({
    required this.event,
    required this.request,
    this.isResume = false,
    this.workItemId,
    this.trace,
    this.restored = false,
  });

  QueuedRun copyWith({
    GatewayEvent? event,
    AgentTurnRequest? request,
    bool? isResume,
    String? workItemId,
    TurnStageTrace? trace,
    bool? restored,
  }) {
    return QueuedRun(
      event: event ?? this.event,
      request: request ?? this.request,
      isResume: isResume ?? this.isResume,
      workItemId: workItemId ?? this.workItemId,
      trace: trace ?? this.trace,
      restored: restored ?? this.restored,
    );
  }
}

class SessionQueueCoordinator {
  static const _secretsRedactor = SecretsRedactor();

  final Map<String, List<QueuedRun>> _pendingEvents = {};
  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final String? Function(String providerInstanceId) _defaultModelForProvider;

  SessionQueueCoordinator({
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required String? Function(String providerInstanceId)
    defaultModelForProvider,
  }) : _getPersistedState = getPersistedState,
       _defaultModelForProvider = defaultModelForProvider;

  List<GatewayEvent> getQueuedEvents(String sessionId) {
    final queue = _pendingEvents[sessionId];
    if (queue == null) {
      return const [];
    }
    return queue.map((entry) => entry.event).toList(growable: false);
  }

  bool hasQueuedEvents(String sessionId) {
    final queue = _pendingEvents[sessionId];
    return queue != null && queue.isNotEmpty;
  }

  Iterable<String> get sessionIds => _pendingEvents.keys;

  /// Resolves the request identity this Send uses for its stored root and work.
  String effectiveRequestId(GatewayEvent event, AgentTurnRequest request) =>
      request.requestId ??
      event.runId ??
      'run_${DateTime.now().millisecondsSinceEpoch}';

  /// Inserts one durable work item and, for the ordinary path, installs its
  /// in-memory FIFO entry.
  ///
  /// With [transaction] the caller owns the aggregate commit, so the FIFO
  /// entry is deliberately not installed here: the caller appends it through
  /// [rememberQueuedRun] only after that commit succeeds.
  SessionWorkItem? enqueue(
    String sessionId,
    GatewayEvent event,
    AgentTurnRequest request,
    SessionWorkState state, {
    TurnStageTrace? trace,
    AgentStateTransaction? transaction,
    bool aheadOfQueue = false,
    void Function(AgentStateTransaction transaction, SessionWorkItem item)?
    onAdmittedRunning,
  }) {
    final item = aheadOfQueue &&
            state == SessionWorkState.queued &&
            transaction != null
        ? _insertQueuedWorkItemAhead(
            event,
            request,
            transaction: transaction,
          )
        : _insertDurableWorkItem(
            event,
            request,
            state,
            transaction: transaction,
            onAdmittedRunning: onAdmittedRunning,
          );
    final admittedState = item?.state ?? state;
    if (transaction == null && admittedState == SessionWorkState.queued) {
      rememberQueuedRun(
        sessionId,
        event,
        request,
        workItemId: item?.workItemId,
        trace: trace,
      );
    }
    return item;
  }

  /// Appends an already-committed queued row to the in-memory FIFO, or puts it
  /// at the head when it was admitted ahead of older queued work.
  void rememberQueuedRun(
    String sessionId,
    GatewayEvent event,
    AgentTurnRequest request, {
    String? workItemId,
    TurnStageTrace? trace,
    bool aheadOfQueue = false,
  }) {
    final run = QueuedRun(
      event: event,
      request: request,
      workItemId: workItemId,
      trace: trace,
    );
    final queue = _pendingEvents.putIfAbsent(sessionId, () => []);
    aheadOfQueue ? queue.insert(0, run) : queue.add(run);
  }

  /// Bounded re-drive policy for a claim that failed without dequeuing.
  static const int claimMaxAttempts = 5;
  static const Duration claimRetryDelay = Duration(milliseconds: 100);

  /// Schedules one bounded re-drive of a failed claim and returns true, or
  /// returns false when the policy is exhausted and the queue stays retained.
  bool scheduleClaimRetry(int attempt, void Function(int nextAttempt) retry) {
    if (attempt + 1 >= claimMaxAttempts) return false;
    Timer(claimRetryDelay, () => retry(attempt + 1));
    return true;
  }

  /// Claims the FIFO head durably, dequeuing it only after a matching claim.
  ///
  /// A null or throwing claim changes nothing: the accepted head stays in the
  /// queue so the caller can re-drive it without another Send.
  QueuedRun? claimNext(String sessionId) {
    final queue = _pendingEvents[sessionId];
    if (queue == null || queue.isEmpty) {
      return null;
    }
    final nextRun = queue.first;
    final trace = startQueuedRunTrace(nextRun.event, nextRun.trace);
    final claimWatch = trace?.begin();
    final store = _getPersistedState();
    SessionWorkItem? claimed;
    try {
      claimed = store?.claimNextQueuedWorkItem(
        sessionId,
        toState: nextRun.isResume
            ? SessionWorkState.resuming
            : SessionWorkState.running,
        expectedWorkItemId: nextRun.workItemId,
      );
    } catch (_) {
      return null;
    }
    // Without a durable queue the in-memory FIFO is the only owner of the
    // message, so it drains exactly as before the durable claim existed. With
    // one, a null claim keeps the head: it is never dequeued unclaimed.
    if (store != null && claimed == null) return null;
    queue.removeAt(0);
    if (queue.isEmpty) {
      _pendingEvents.remove(sessionId);
    }
    recordQueuedClaimTrace(trace, claimWatch, restored: nextRun.restored);
    final promoted = isPromotedBatchContinuation(claimed, _getPersistedState());
    final requestMetadata =
        Map<String, dynamic>.from(nextRun.request.metadata)
          ..remove(compactionCancelPromotedKey);
    return nextRun.copyWith(
      workItemId: claimed?.workItemId,
      trace: trace,
      // Stamped fresh from the claimed durable row, never restored from stored
      // metadata, so a Client-supplied marker cannot survive the claim.
      request: nextRun.request.copyWith(
        metadata: {
          ...requestMetadata,
          if (promoted) compactionCancelPromotedKey: true,
        },
      ),
    );
  }

  void removePendingEvents(String sessionId) {
    _pendingEvents.remove(sessionId);
  }

  void removeQueuedRunByRequestId(String sessionId, String requestId) {
    final queue = _pendingEvents[sessionId];
    if (queue != null) {
      queue.removeWhere(
        (queuedRun) => requestIdForEvent(queuedRun.event) == requestId,
      );
      if (queue.isEmpty) {
        _pendingEvents.remove(sessionId);
      }
    }
  }

  void rewriteQueuedRoute(
    String sessionId, {
    String? providerInstanceId,
    String? modelId,
    bool allNonTerminal = false,
    bool persist = true,
  }) {
    final queue = _pendingEvents[sessionId];
    if (queue != null && queue.isNotEmpty) {
      _pendingEvents[sessionId] = queue
          .map((queuedRun) {
            var request = overrideTurnRoute(
              queuedRun.request,
              providerInstanceId: providerInstanceId,
              modelId: modelId,
              defaultModelForProvider: _defaultModelForProvider,
            );
            if (getIt.isRegistered<ThinkingRouteSessionSync>()) {
              request = getIt<ThinkingRouteSessionSync>().revalidateTurnRequest(
                request,
              );
            }
            return queuedRun.copyWith(request: request);
          })
          .toList();
    }
    if (!persist) return;
    final store = _getPersistedState();
    if (store == null) return;
    if (allNonTerminal) {
      store.rewriteAllNonTerminalWorkItemRoute(
        sessionId,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
      );
    } else {
      store.rewriteQueuedWorkItemRoute(
        sessionId,
        providerInstanceId: providerInstanceId,
        modelId: modelId,
      );
    }
  }

  void restoreQueue(String sessionId, List<QueuedRun> runs) {
    if (runs.isNotEmpty) {
      _pendingEvents[sessionId] = runs;
    }
  }

  /// Inserts already-committed promoted turns ahead of older queued runs.
  void prependQueuedRuns(String sessionId, List<QueuedRun> runs) {
    if (runs.isEmpty) return;
    final existing = _pendingEvents[sessionId];
    _pendingEvents[sessionId] = [...runs, ...?existing];
  }

  /// Inserts the admitted replacement at the FIFO head inside the caller's
  /// transaction, shifting older queued rows, so it starts before them.
  SessionWorkItem? _insertQueuedWorkItemAhead(
    GatewayEvent event,
    AgentTurnRequest request, {
    required AgentStateTransaction transaction,
  }) {
    final repo = _getPersistedState();
    if (repo == null) return null;
    final arguments = _workItemArguments(event, request);
    repo.workItems.shiftQueuedWorkItemSequences(
      event.sessionId,
      1,
      transaction: transaction,
    );
    return repo.workItems.upsertPromotedQueuedWorkItem(
      workItemId: arguments.workItemId,
      sessionId: event.sessionId,
      requestId: arguments.requestId,
      sequence: 0,
      providerInstanceId: arguments.providerInstanceId,
      modelId: arguments.modelId,
      workspaceId: arguments.workspaceId,
      payload: arguments.payload,
      transaction: transaction,
    );
  }

  SessionWorkItem? _insertDurableWorkItem(
    GatewayEvent event,
    AgentTurnRequest request,
    SessionWorkState state, {
    AgentStateTransaction? transaction,
    void Function(AgentStateTransaction transaction, SessionWorkItem item)?
    onAdmittedRunning,
  }) {
    final repo = _getPersistedState();
    if (repo == null) return null;

    final arguments = _workItemArguments(event, request);
    if (state == SessionWorkState.running) {
      return repo.admitWorkItem(
        workItemId: arguments.workItemId,
        sessionId: event.sessionId,
        requestId: arguments.requestId,
        providerInstanceId: arguments.providerInstanceId,
        modelId: arguments.modelId,
        workspaceId: arguments.workspaceId,
        payload: arguments.payload,
        attempt: arguments.attempt,
        onAdmittedRunning: onAdmittedRunning,
      );
    }
    return repo.workItems.enqueueWorkItem(
      workItemId: arguments.workItemId,
      sessionId: event.sessionId,
      requestId: arguments.requestId,
      providerInstanceId: arguments.providerInstanceId,
      modelId: arguments.modelId,
      workspaceId: arguments.workspaceId,
      payload: arguments.payload,
      attempt: arguments.attempt,
      state: state,
      transaction: transaction,
    );
  }

  ({
    String workItemId,
    String requestId,
    String? providerInstanceId,
    String? modelId,
    String? workspaceId,
    Map<String, dynamic> payload,
    int attempt,
  })
  _workItemArguments(GatewayEvent event, AgentTurnRequest request) {
    return (
      workItemId:
          'work_${DateTime.now().millisecondsSinceEpoch}_${javaRandInt()}',
      requestId: effectiveRequestId(event, request),
      providerInstanceId: request.effectiveProviderInstanceId,
      modelId: request.model,
      workspaceId: request.effectiveWorkspaceId,
      payload: _secretsRedactor.redactMap({
        'message': event.message.content,
        // A queued row never retains a conversation hooks document: busy
        // settings turns are refused at admission, and any forged copy is
        // scrubbed here before the envelope is stored (Task 720).
        'eventMetadata': scrubConversationHooksFromEventMetadata(
          event.metadata,
        ),
        'runId': event.runId,
        'thinkingMode': request.thinkingMode,
        // Request-only markers the event never carried (background wake):
        // stored here so startup recovery rebuilds the same turn instead of
        // dropping to an empty, unattributed request.
        if (request.metadata['machine_continuation'] == true)
          'machine_continuation': true,
        if (request.metadata[workNotificationAttributionMetadataKey] != null)
          workNotificationAttributionMetadataKey:
              request.metadata[workNotificationAttributionMetadataKey],
      }),
      attempt: 0,
    );
  }

  static int javaRandInt() {
    return (DateTime.now().microsecondsSinceEpoch % 1000000).abs();
  }
}

/// Reads the ordered attachment ids admitted with a steer turn request.
List<String> turnSteerAttachmentIds(AgentTurnRequest request) =>
    _normalizedAttachmentIds(request.metadata['attachment_ids']);

/// Resolves the attachment ids a steer keeps across both admission routes.
///
/// A promoted queue item retains the original event metadata in its work-item
/// payload, so its files follow the text into the pending steer instead of
/// being stranded as staged rows.
List<String> steerFiles(SessionWorkItem? work, AgentTurnRequest request) =>
    work != null
    ? _queuedAttachmentIds(work.payload)
    : turnSteerAttachmentIds(request);

/// Reads the ordered ids a queued work item retained from its event metadata.
List<String> queuedSteerAttachmentIds(Object? payload) =>
    _queuedAttachmentIds(payload);

List<String> _queuedAttachmentIds(Object? payload) {
  if (payload is! Map) return const [];
  final eventMetadata = payload['eventMetadata'];
  if (eventMetadata is! Map) return const [];
  final eventPayload = eventMetadata['payload'];
  if (eventPayload is! Map) return const [];
  return _normalizedAttachmentIds(eventPayload['attachment_ids']);
}

List<String> _normalizedAttachmentIds(Object? raw) {
  if (raw is! List) return const [];
  final seen = <String>{};
  final ordered = <String>[];
  for (final value in raw.whereType<String>()) {
    final id = value.trim();
    if (id.isEmpty || !seen.add(id)) continue;
    ordered.add(id);
  }
  return List<String>.unmodifiable(ordered);
}
