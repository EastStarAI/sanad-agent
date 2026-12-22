import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_route_session_sync.dart';
import 'package:sanad_agent/core/secrets_redactor.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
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

  SessionWorkItem? enqueue(
    String sessionId,
    GatewayEvent event,
    AgentTurnRequest request,
    SessionWorkState state, {
    TurnStageTrace? trace,
  }) {
    final item = _insertDurableWorkItem(event, request, state);
    final admittedState = item?.state ?? state;
    if (admittedState == SessionWorkState.queued) {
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

  /// Inserts the queued row for [event] inside an already-open transaction.
  ///
  /// The caller owns the surrounding aggregate commit, so the in-memory FIFO
  /// is untouched here: it is appended only through [rememberQueuedRun] after
  /// that commit succeeds.
  SessionWorkItem enqueueInTransaction(
    AgentStateTransaction transaction,
    String sessionId,
    GatewayEvent event,
    AgentTurnRequest request,
  ) {
    final repo = _getPersistedState();
    if (repo == null) {
      throw StateError('Queued work requires persisted runtime state.');
    }
    final arguments = _workItemArguments(event, request);
    return repo.workItems.enqueueWorkItem(
      workItemId: arguments.workItemId,
      sessionId: sessionId,
      requestId: arguments.requestId,
      providerInstanceId: arguments.providerInstanceId,
      modelId: arguments.modelId,
      workspaceId: arguments.workspaceId,
      payload: arguments.payload,
      attempt: arguments.attempt,
      state: SessionWorkState.queued,
      transaction: transaction,
    );
  }

  /// Appends an already-committed queued row to the in-memory FIFO.
  void rememberQueuedRun(
    String sessionId,
    GatewayEvent event,
    AgentTurnRequest request, {
    String? workItemId,
    TurnStageTrace? trace,
  }) {
    _pendingEvents
        .putIfAbsent(sessionId, () => [])
        .add(
          QueuedRun(
            event: event,
            request: request,
            workItemId: workItemId,
            trace: trace,
          ),
        );
  }

  QueuedRun? claimNext(String sessionId) {
    final queue = _pendingEvents[sessionId];
    if (queue == null || queue.isEmpty) {
      return null;
    }
    final nextRun = queue.removeAt(0);
    if (queue.isEmpty) {
      _pendingEvents.remove(sessionId);
    }
    final trace = startQueuedRunTrace(nextRun.event, nextRun.trace);
    final claimWatch = trace?.begin();
    final claimed = _getPersistedState()?.claimNextQueuedWorkItem(
      sessionId,
      toState: nextRun.isResume
          ? SessionWorkState.resuming
          : SessionWorkState.running,
    );
    if (claimed != null &&
        nextRun.workItemId != null &&
        claimed.workItemId != nextRun.workItemId) {
      throw StateError(
        'FIFO claim mismatch: expected ${nextRun.workItemId}, got ${claimed.workItemId}',
      );
    }
    recordQueuedClaimTrace(trace, claimWatch, restored: nextRun.restored);
    return nextRun.copyWith(
      workItemId: claimed?.workItemId,
      trace: trace,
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

  SessionWorkItem? _insertDurableWorkItem(
    GatewayEvent event,
    AgentTurnRequest request,
    SessionWorkState state,
  ) {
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
      );
    }
    return repo.enqueueWorkItem(
      workItemId: arguments.workItemId,
      sessionId: event.sessionId,
      requestId: arguments.requestId,
      providerInstanceId: arguments.providerInstanceId,
      modelId: arguments.modelId,
      workspaceId: arguments.workspaceId,
      payload: arguments.payload,
      attempt: arguments.attempt,
      state: state,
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
      requestId:
          request.requestId ??
          event.runId ??
          'run_${DateTime.now().millisecondsSinceEpoch}',
      providerInstanceId: request.effectiveProviderInstanceId,
      modelId: request.model,
      workspaceId: request.effectiveWorkspaceId,
      payload: _secretsRedactor.redactMap({
        'message': event.message.content,
        'eventMetadata': event.metadata,
        'runId': event.runId,
        'thinkingMode': request.thinkingMode,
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
