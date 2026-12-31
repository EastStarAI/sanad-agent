import 'dart:async';

import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/engine/runtime/runner_construction_trace.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

import 'blocked_request_replacement_coordinator.dart';
import 'conversation_hooks_gate.dart';
import 'session_command_outcome_publisher.dart';
import 'session_idle_root_admission.dart';
import 'session_queue_coordinator.dart';
import 'session_run_trace.dart';
import 'session_stop_coordinator.dart';
import 'session_turn_request_helpers.dart';
import 'turn_executor_trace.dart';

enum QueuedSendOutcome { replaced, enqueued, duplicate, refused }

/// Result of the one Send decision taken under the session chain.
class QueuedSendAdmission {
  final QueuedSendOutcome outcome;

  /// Whether a durable row belongs to this request after the decision.
  final bool durable;

  const QueuedSendAdmission._(this.outcome, {this.durable = true});

  const QueuedSendAdmission.replaced() : this._(QueuedSendOutcome.replaced);

  const QueuedSendAdmission.refused()
    : this._(QueuedSendOutcome.refused, durable: false);

  const QueuedSendAdmission.enqueued({required bool durable})
    : this._(QueuedSendOutcome.enqueued, durable: durable);

  /// Whether the caller may acknowledge and run this message.
  bool get accepted =>
      outcome == QueuedSendOutcome.replaced ||
      outcome == QueuedSendOutcome.enqueued;

  const QueuedSendAdmission.duplicate() : this._(QueuedSendOutcome.duplicate);
}

/// One Send decision under the per-session chain shared with Stop and Retry.
///
/// The chain covers the duplicate lookup, the owner re-read, and either the
/// parked-owner settlement or the ordinary durable enqueue; it is released
/// before provider execution. The body has no await between the owner re-read
/// and the commit, so no other intent can interleave there.
class SessionSendAdmissionCoordinator {
  final SessionStopCoordinator _stopCoordinator;
  final SessionQueueCoordinator _queueCoordinator;
  final BlockedRequestReplacementCoordinator _replacement;
  final PersistedRuntimeStateRepository? Function() _getPersistedState;
  final SessionCommandOutcomePublisher _outcomePublisher;
  final bool Function(String sessionId) _isSessionBusy;
  final bool Function(String sessionId) _isSessionCompacting;
  final void Function(String sessionId) _drainNextQueuedEvent;
  final Set<String> _busySessions;
  final void Function(String sessionId, DateTime receivedAt)
  _recordUserMessageAccepted;

  SessionSendAdmissionCoordinator({
    required SessionStopCoordinator stopCoordinator,
    required SessionQueueCoordinator queueCoordinator,
    required BlockedRequestReplacementCoordinator replacement,
    required PersistedRuntimeStateRepository? Function() getPersistedState,
    required SessionCommandOutcomePublisher outcomePublisher,
    required bool Function(String sessionId) isSessionBusy,
    required bool Function(String sessionId) isSessionCompacting,
    required void Function(String sessionId) drainNextQueuedEvent,
    required Set<String> busySessions,
    required void Function(String sessionId, DateTime receivedAt)
    recordUserMessageAccepted,
  }) : _stopCoordinator = stopCoordinator,
       _queueCoordinator = queueCoordinator,
       _replacement = replacement,
       _getPersistedState = getPersistedState,
       _outcomePublisher = outcomePublisher,
       _isSessionBusy = isSessionBusy,
       _isSessionCompacting = isSessionCompacting,
       _drainNextQueuedEvent = drainNextQueuedEvent,
       _busySessions = busySessions,
       _recordUserMessageAccepted = recordUserMessageAccepted;

  /// [publishAccepted] runs inside the chain for an accepted admission, so no
  /// other intent can observe the released chain before the acknowledgement.
  Future<QueuedSendAdmission> admit({
    required GatewayEvent event,
    required AgentTurnRequest request,
    TurnStageTrace? trace,
    required void Function(QueuedSendAdmission admission) publishAccepted,
  }) {
    final sessionId = event.sessionId;
    return _stopCoordinator.serializeSessionOperation(sessionId, () async {
      final store = _getPersistedState();
      final duplicate = _duplicateAdmission(
        event: event,
        request: request,
        store: store,
      );
      if (duplicate != null) return duplicate;
      final owner = store?.findActiveWorkItem(sessionId);
      final notice = store?.findNotice(sessionId);
      // Only an ordinary (auto) message replaces a waiting retry. An explicit
      // queue or scheduled dispatch keeps today's queue-behind-the-wait
      // behavior, so its wait is never settled or woken by this Send.
      final waitingKeepsWait =
          owner?.state == SessionWorkState.waiting &&
          request.deliveryIntent != MessageDeliveryIntent.auto;
      if (!waitingKeepsWait &&
          _replacement.canSettle(
            sessionId: sessionId,
            owner: owner,
            noticeStatus: notice?.status,
          )) {
        final settled = await _replacement.settle(
          sessionId: sessionId,
          event: event,
          request: request,
          owner: owner!,
          trace: trace,
        );
        if (settled) {
          const admission = QueuedSendAdmission.replaced();
          publishAccepted(admission);
          return admission;
        }
        // The countdown won the chain and the old request already resumed: the
        // message is queued, never lost, and runs after it. A parked request
        // that changed under the Send is a request-correlated refusal instead.
        if (owner.state != SessionWorkState.waiting ||
            _replacement.waitingRetryIntact(sessionId)) {
          _outcomePublisher.steerRejected(
            event: event,
            requestId: request.requestId,
            code: 'replacement_refused',
            message: owner.state == SessionWorkState.waiting
                ? 'The waiting retry changed before the new message could be '
                      'accepted. Nothing was queued; resend the message.'
                : 'The parked request changed before the new message could be '
                      'accepted. Nothing was queued; resend the message.',
          );
          return const QueuedSendAdmission.refused();
        }
      }
      // Stop or Retry won the chain and left no parked owner: ordinary
      // admission still runs here so the accepted message starts or hands off
      // the FIFO instead of escaping the chain.
      final queued = _queueCoordinator.enqueue(
        sessionId,
        event,
        request,
        SessionWorkState.queued,
        trace: trace,
      );
      final admission = QueuedSendAdmission.enqueued(durable: queued != null);
      publishAccepted(admission);
      return admission;
    });
  }

  /// Admits one immediate (idle) Send on the same chain as Stop.
  ///
  /// The chain covers the duplicate lookup, the durable running enqueue, the
  /// queued acknowledgement when older work still owns the session, the busy
  /// projection, and the synchronous start of the turn. It is released before
  /// provider execution; the started turn is awaited afterwards with one
  /// listener already attached, so an early error reaches the caller once
  /// instead of being reported unhandled.
  Future<void> admitImmediate({
    required GatewayEvent event,
    required AgentTurnRequest request,
    required DateTime receivedAt,
    String? runId,
    required Future<void> Function(String? workItemId, Message? precommittedRoot)
    startTurn,
    TurnStageTrace? trace,
  }) async {
    Future<void>? startedTurn;
    final chainWatch = trace?.begin();
    await _stopCoordinator.serializeSessionOperation<void>(
      event.sessionId,
      () async {
        trace?.noteSummaryPart('root_commit', 'chain_wait', chainWatch?.finish());
        final store = _getPersistedState();
        if (_duplicateAdmission(event: event, request: request, store: store) !=
            null) {
          return;
        }
        // A manual compaction may have reserved after this Send classified
        // idle; the serialized decision rechecks it so the message queues
        // behind the owner instead of racing its summary. A settings-
        // bearing turn is refused at this final decision instead of being
        // queued (Task 720): nothing is written for it.
        if (_isSessionCompacting(event.sessionId)) {
          if (isLocalHooksPlatform(event.platformId) && carriesConversationHooksRequest(request)) {
            _outcomePublisher.conversationHooksBusyRejected(event, requestId: request.requestId ?? requestIdForEvent(event));
            return;
          }
          final queued = _queueCoordinator.enqueue(
            event.sessionId,
            event,
            request,
            SessionWorkState.queued,
            trace: trace,
          );
          if (queued == null || queued.state == SessionWorkState.queued) {
            _acknowledgeQueued(
              event: event,
              request: request,
              receivedAt: receivedAt,
            );
          }
          return;
        }
        final sessionManager = getIt.isRegistered<SessionManager>()
            ? getIt<SessionManager>()
            : null;
        final rawAttachmentIds = request.metadata['attachment_ids'];
        final attachmentIds = rawAttachmentIds is List
            ? rawAttachmentIds.whereType<String>().toList(growable: false)
            : const <String>[];
        final machineContinuation =
            request.metadata['machine_continuation'] == true;
        final rootCommit = store == null ||
                sessionManager == null ||
                machineContinuation
            ? null
            : prepareIdleRootAdmission(
                sessionManager: sessionManager,
                attachmentStore:
                    store.attachmentStore ??
                    (getIt.isRegistered<AttachmentStore>()
                        ? getIt<AttachmentStore>()
                        : null),
                sessionId: event.sessionId,
                requestId: request.requestId,
                content: request.message,
                receivedAt: receivedAt,
                attachmentIds: attachmentIds,
              );
        final enqueueWatch = trace?.begin();
        final appendWatch = trace?.begin();
        Message? committedRoot;
        var rootInserted = false;
        SessionWorkItem? liveWorkItem;
        try {
          liveWorkItem = _queueCoordinator.enqueue(
            event.sessionId,
            event,
            request,
            SessionWorkState.running,
            trace: trace,
            onAdmittedRunning: rootCommit == null
                ? null
                : (transaction, item) {
                    final commit = rootCommit(transaction);
                    committedRoot = commit.message;
                    rootInserted = commit.inserted;
                    recordAppendRootTrace(
                      trace,
                      appendWatch,
                      inserted: commit.inserted,
                      attachments: attachmentIds.length,
                    );
                    // Only an item admitted as running owns this stored root,
                    // so the restart marker lives on its durable payload, not
                    // on the input event every queued admission would copy.
                    final eventMetadata = item.payload['eventMetadata'];
                    store!.workItems.updateWorkItem(
                      item.copyWith(
                        payload: {
                          ...item.payload,
                          'eventMetadata': {
                            if (eventMetadata is Map) ...eventMetadata,
                            'root_precommitted': true,
                          },
                        },
                      ),
                      transaction: transaction,
                    );
                  },
          );
        } catch (_) {
          // The root row shared the admission transaction, which rolled back;
          // drop any history snapshot the nested append optimistically cached.
          sessionManager?.invalidateHistorySnapshot(event.sessionId);
          rethrow;
        }
        recordEnqueueTrace(
          trace,
          enqueueWatch,
          liveWorkItem != null,
          liveWorkItem?.state == SessionWorkState.queued,
        );
        if (liveWorkItem?.state == SessionWorkState.queued) {
          _acknowledgeQueued(
            event: event,
            request: request,
            receivedAt: receivedAt,
          );
          return;
        }
        final root = committedRoot;
        if (root != null) {
          recordRootCommitTrace(trace);
          if (rootInserted) {
            final echoWatch = trace?.begin();
            _outcomePublisher.promotedUserMessage(
              sessionId: event.sessionId,
              platformId: event.platformId,
              message: root,
              turnId: MessageHistoryIdentity.read(root).turnId,
              runId:
                  runId ??
                  event.runId ??
                  'run_${DateTime.now().microsecondsSinceEpoch}',
            );
            recordTurnEchoTrace(trace, echoWatch, root);
          }
        }
        _busySessions.add(event.sessionId);
        final turn = startTurn(liveWorkItem?.workItemId, rootInserted ? root : null);
        unawaited(turn.then((_) {}, onError: (Object _) {}));
        startedTurn = turn;
      },
    );
    final turn = startedTurn;
    if (turn != null) await turn;
  }

  /// The one duplicate-Send decision shared by immediate and queued admission.
  QueuedSendAdmission? _duplicateAdmission({
    required GatewayEvent event,
    required AgentTurnRequest request,
    required PersistedRuntimeStateRepository? store,
  }) {
    final requestId = request.requestId;
    final existing = requestId == null
        ? null
        : store?.workItems.findByRequestId(event.sessionId, requestId);
    if (existing == null || requestId == null) return null;
    _outcomePublisher.messageClassified(
      event,
      requestId: requestId,
      classification: existing.state == SessionWorkState.queued
          ? 'queue'
          : 'think',
    );
    if (!_isSessionBusy(event.sessionId)) {
      _drainNextQueuedEvent(event.sessionId);
    }
    return const QueuedSendAdmission.duplicate();
  }

  void _acknowledgeQueued({
    required GatewayEvent event,
    required AgentTurnRequest request,
    required DateTime receivedAt,
  }) {
    _recordUserMessageAccepted(event.sessionId, receivedAt);
    _outcomePublisher.queuedUserAccepted(
      event: event,
      requestId: request.requestId ?? requestIdForEvent(event),
      receivedAt: receivedAt,
      runId: event.runId ?? 'queued_${DateTime.now().millisecondsSinceEpoch}',
    );
  }
}
