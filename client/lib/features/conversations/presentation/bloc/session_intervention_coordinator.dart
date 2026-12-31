import 'dart:async';

import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_request_response.dart';
import 'package:sanad_client/features/conversations/domain/models/pending_steer_send_now_result.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachments.dart';
import 'package:sanad_client/features/conversations/domain/models/suspended_answer_failure.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/devices/domain/device_preferences_repository.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Encapsulates turn intervention, steer, stop/recovery, turn replay, fork,
/// runtime notice recovery, and suspended requests for [SessionMessagesCubit].
class SessionInterventionCoordinator {
  static final _logger = Logger('SessionInterventionCoordinator');

  final ConversationRepository conversationRepository;
  final SessionCubit sessionCubit;
  final IDevicePreferencesRepository preferencesRepository;
  final DeviceConfig? Function() getCurrentAgent;
  final SessionMessagesState Function() getState;
  final void Function(SessionMessagesState) emit;
  final bool Function() getIsClosed;
  final void Function({
    required String sessionId,
    String? providerId,
    String? modelId,
  })
  setPendingRouteSelection;
  final Map<String, String> nextMessageProviderByAgentId;
  final Map<String, String> nextMessageModelByAgentId;
  final Map<String, String> nextMessageThinkingByAgentId;
  final DeviceWorkspace? Function(DeviceConfig) selectedWorkspaceForAgent;
  final bool Function()? getSupportsPendingSteerSendNow;
  final bool Function()? getSupportsBackgroundTools;
  final Capability Function(String agentId)? getCapability;
  final void Function(RecoveredDraftAttachments recovered) publishRecoveredDraftAttachments;

  /// The live composer editor, registered by the input panel while it shows
  /// a session: its current text for that session (including edits whose
  /// debounced draft save has not fired yet), and the sink that replaces
  /// the editor text with a merged recovery. Both stay null when no panel
  /// is showing the session, and recovery then merges with the persisted
  /// draft only.
  String? Function(String sessionId)? currentEditorTextForSession;
  void Function(String sessionId, String text)? applyEditorTextForSession;

  /// Registers the live composer editor's text access so a stop-draft
  /// recovery for the shown session merges with the current editor text
  /// (including edits not yet debounce-saved) before it is acknowledged.
  void registerStopRecoveryEditor({
    required String? Function(String sessionId) currentText,
    required void Function(String sessionId, String text) applyText,
  }) {
    currentEditorTextForSession = currentText;
    applyEditorTextForSession = applyText;
  }

  /// Drops a registration made by [registerStopRecoveryEditor], unless a
  /// newer editor has already replaced it.
  void unregisterStopRecoveryEditor({
    required String? Function(String sessionId) currentText,
    required void Function(String sessionId, String text) applyText,
  }) {
    if (identical(currentEditorTextForSession, currentText)) {
      currentEditorTextForSession = null;
    }
    if (identical(applyEditorTextForSession, applyText)) {
      applyEditorTextForSession = null;
    }
  }

  final Set<String> _initiatedStopRequestIds = {};
  final Map<String, String> _stopRecoveryClaimIds = {};
  final Set<String> _queuedDeletesFlushing = {};

  /// Stop-recovery acknowledgments currently in flight.
  ///
  /// A concurrent duplicate delivery of the same recovery is suppressed only
  /// while the attempt is in flight. Once it settles, a redelivery while the
  /// owner token is still retained re-sends the idempotent acknowledgment.
  final Set<String> _inFlightStopRecoveryAckIds = {};

  /// Suspended-request answers currently in flight, keyed by session and
  /// request id. A second copy of the same card cannot send a duplicate
  /// answer; the key is released when the attempt settles so a failed send
  /// can be retried.
  final Set<String> _inFlightSuspendedResponseIds = {};

  StreamSubscription<PendingSteerSendNowResult>? _pendingSteerSendNowResultSubscription;
  StreamSubscription<StopDraftRecovery>? _stopRecoverySubscription;
  StreamSubscription<StopRecoveryHistorySnapshot>? _stopRecoveryHistorySubscription;

  /// Releases every in-flight stop-recovery acknowledgment claim and detaches
  /// the send-now result stream.
  ///
  /// Called when the owning session surface is torn down or reset so a stale
  /// claim can never suppress a legitimate later acknowledgment.
  void clearInFlightStopRecoveryAcks() {
    _inFlightStopRecoveryAckIds.clear();
    cancelPendingSteerSendNowBinding();
  }

  /// Binds the authoritative send-now result stream for [agent].
  void bindPendingSteerSendNow(DeviceConfig agent) {
    cancelPendingSteerSendNowBinding();
    _pendingSteerSendNowResultSubscription = conversationRepository.watchPendingSteerSendNowResults(agent).listen((
      result,
    ) {
      if (getIsClosed()) return;
      final target = result.targetMessageId;
      if (target.isEmpty) return;
      final current = getState().pendingSteerSendNowInFlightMessageIds;
      if (!current.contains(target)) return;
      emit(
        getState().copyWith(
          pendingSteerSendNowInFlightMessageIds: {...current}..remove(target),
        ),
      );
    });
  }

  void cancelPendingSteerSendNowBinding() {
    unawaited(_pendingSteerSendNowResultSubscription?.cancel());
    _pendingSteerSendNowResultSubscription = null;
  }

  /// Binds the device-scoped stop-recovery outcome and authoritative history
  /// streams that drive the coordinator's acknowledgment and cleanup rules.
  void bindStopRecoveryStreams(DeviceConfig agent) {
    unbindStopRecoveryStreams();
    _stopRecoverySubscription = conversationRepository
        .watchStopRecoveries(agent)
        .listen((recovery) => unawaited(applyStopRecovery(agent, recovery)));
    _stopRecoveryHistorySubscription = conversationRepository
        .watchStopRecoveryHistory(agent)
        .listen(
          (snapshot) => unawaited(applyAuthoritativeStopRecoveryHistory(agent, snapshot)),
        );
  }

  void unbindStopRecoveryStreams() {
    unawaited(_stopRecoverySubscription?.cancel());
    unawaited(_stopRecoveryHistorySubscription?.cancel());
    _stopRecoverySubscription = null;
    _stopRecoveryHistorySubscription = null;
  }

  Future<void> disposeStopRecoveryStreams() async {
    final stopRecoverySubscription = _stopRecoverySubscription;
    final stopRecoveryHistorySubscription = _stopRecoveryHistorySubscription;
    _stopRecoverySubscription = null;
    _stopRecoveryHistorySubscription = null;
    await stopRecoverySubscription?.cancel();
    await stopRecoveryHistorySubscription?.cancel();
  }

  /// Keeps only in-flight targets whose pending row is still authoritative.
  Set<String> prunePendingSteerSendNowInFlight(
    Iterable<CanonicalEvent> messages,
  ) {
    final pendingMessageIds = messages
        .where(
          (event) => event.kind == EventKind.userMessage && event.metadata?['pending_steer_state'] == 'pending',
        )
        .map((event) => event.messageId)
        .whereType<String>()
        .toSet();
    return getState().pendingSteerSendNowInFlightMessageIds.where(pendingMessageIds.contains).toSet();
  }

  /// Keeps only cancellation intents whose pending steer still awaits one.
  Set<String> prunePendingSteerCancellations(
    Iterable<CanonicalEvent> messages,
  ) {
    return getState().pendingSteerCancellationRequestIds
        .where(
          (requestId) => messages.any(
            (event) => event.requestId == requestId && event.awaitsSteerCancellation,
          ),
        )
        .toSet();
  }

  SessionInterventionCoordinator({
    required this.conversationRepository,
    required this.sessionCubit,
    required this.preferencesRepository,
    required this.getCurrentAgent,
    required this.getState,
    required this.emit,
    required this.getIsClosed,
    required this.setPendingRouteSelection,
    required this.nextMessageProviderByAgentId,
    required this.nextMessageModelByAgentId,
    required this.nextMessageThinkingByAgentId,
    required this.selectedWorkspaceForAgent,
    this.getSupportsPendingSteerSendNow,
    this.getSupportsBackgroundTools,
    this.getCapability,
    required this.publishRecoveredDraftAttachments,
  });

  Future<void> steerMessage(String text, {required String requestId}) async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty) return;
    emit(
      getState().copyWith(
        queuedMutationRequestIds: {...getState().queuedMutationRequestIds, requestId},
      ),
    );
    try {
      await conversationRepository.steerMessage(
        agent,
        text,
        requestId: requestId,
        sessionId: sessionId,
      );
    } catch (e) {
      emit(
        getState().copyWith(
          error: e.toString(),
          queuedMutationRequestIds: {...getState().queuedMutationRequestIds}..remove(requestId),
        ),
      );
    }
  }

  Future<void> deleteQueuedMessage({required String requestId}) async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || requestId.isEmpty) return;
    if (getState().queuedMutationRequestIds.contains(requestId) || !_queuedDeletesFlushing.add(requestId)) return;
    final commandRequestId = const Uuid().v4();
    final recoveryOwnerToken = const Uuid().v4();
    final cache = sessionCubit.conversationCacheRepository;
    try {
      await cache?.markStopRecoveryPendingAndFlush(
        agent.id,
        sessionId,
        commandRequestId,
        ownerToken: recoveryOwnerToken,
      );
    } catch (_) {
      return;
    } finally {
      _queuedDeletesFlushing.remove(requestId);
    }
    emit(
      getState().copyWith(
        queuedMutationRequestIds: {...getState().queuedMutationRequestIds, requestId},
      ),
    );
    String? operationId;
    try {
      operationId = await conversationRepository.deleteQueuedMessage(
        agent,
        requestId: requestId,
        sessionId: sessionId,
        commandRequestId: commandRequestId,
        recoveryOwnerToken: recoveryOwnerToken,
      );
    } catch (_) {
      operationId = null;
    }
    if (operationId == null) {
      try {
        await cache?.unmarkStopRecoveryPendingAndFlush(
          agent.id,
          sessionId,
          commandRequestId,
        );
      } catch (_) {}
      emit(
        getState().copyWith(
          queuedMutationRequestIds: {...getState().queuedMutationRequestIds}..remove(requestId),
        ),
      );
    }
  }

  Future<void> cancelPendingSteer({required String requestId}) async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || requestId.isEmpty) return;
    final commandRequestId = const Uuid().v4();
    final recoveryOwnerToken = const Uuid().v4();
    final cache = sessionCubit.conversationCacheRepository;
    try {
      await cache?.markStopRecoveryPendingAndFlush(
        agent.id,
        sessionId,
        commandRequestId,
        ownerToken: recoveryOwnerToken,
      );
    } catch (_) {
      return;
    }
    emit(
      getState().copyWith(
        pendingSteerCancellationRequestIds: {
          ...getState().pendingSteerCancellationRequestIds,
          requestId,
        },
      ),
    );
    String? operationId;
    try {
      operationId = await conversationRepository.cancelPendingSteer(
        agent,
        requestId: requestId,
        sessionId: sessionId,
        commandRequestId: commandRequestId,
        recoveryOwnerToken: recoveryOwnerToken,
      );
    } catch (_) {
      operationId = null;
    }
    if (operationId == null) {
      try {
        await cache?.unmarkStopRecoveryPendingAndFlush(
          agent.id,
          sessionId,
          commandRequestId,
        );
      } catch (_) {}
      emit(
        getState().copyWith(
          pendingSteerCancellationRequestIds: {
            ...getState().pendingSteerCancellationRequestIds,
          }..remove(requestId),
        ),
      );
    }
  }

  /// Sends one intent-only `session.pending_steer_send_now` command.
  ///
  /// The client never optimistically stops, resends, or mutates authoritative
  /// rows here; the pending row stays disabled until an authoritative result,
  /// pending-change, or stopped reconciliation settles the intent.
  Future<void> sendPendingSteerNow({required String messageId}) async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty || messageId.isEmpty) return;
    if (getSupportsPendingSteerSendNow?.call() != true) return;
    final current = getState().pendingSteerSendNowInFlightMessageIds;
    if (current.contains(messageId)) return;
    final requestId = const Uuid().v4();
    emit(getState().copyWith(pendingSteerSendNowInFlightMessageIds: {...current, messageId}));
    final acceptedRequestId = await conversationRepository.sendPendingSteerNow(
      agent,
      sessionId: sessionId,
      messageId: messageId,
      requestId: requestId,
    );
    if (acceptedRequestId == null && !getIsClosed()) {
      emit(
        getState().copyWith(
          pendingSteerSendNowInFlightMessageIds: {
            ...getState().pendingSteerSendNowInFlightMessageIds,
          }..remove(messageId),
        ),
      );
    }
  }

  /// Asks the Agent to move one running tool call to the background now.
  ///
  /// Capability is checked again here, so a stale row can never send a request
  /// to an Agent that would ignore it. No local terminal state is written: the
  /// row follows the Agent's tool event.
  Future<void> requestToolBackground({required String toolCallId}) async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || toolCallId.isEmpty) return;
    if (getSupportsBackgroundTools?.call() != true) return;
    await conversationRepository.requestToolBackground(
      agent,
      sessionId: sessionId,
      toolCallId: toolCallId,
    );
  }

  /// Cancels exactly one live tool call, foreground or background.
  ///
  /// Returns whether the cancel request left the Client; the row is never
  /// removed here, so a failed send keeps it and the caller says so.
  Future<bool> cancelToolCall({required String toolCallId}) async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || toolCallId.isEmpty) return false;
    if (getSupportsBackgroundTools?.call() != true) return false;
    try {
      final requestId = await conversationRepository.cancelToolCall(
        agent,
        sessionId: sessionId,
        toolCallId: toolCallId,
      );
      return requestId != null;
    } catch (e) {
      emit(getState().copyWith(error: e.toString()));
      return false;
    }
  }

  Future<void> stop() async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null) return;
    final requestId = const Uuid().v4();
    final recoveryOwnerToken = const Uuid().v4();
    final cache = sessionCubit.conversationCacheRepository;
    try {
      await cache?.markStopRecoveryPendingAndFlush(
        agent.id,
        sessionId,
        requestId,
        ownerToken: recoveryOwnerToken,
      );
    } catch (_) {
      return;
    }
    _initiatedStopRequestIds.add(requestId);
    final acceptedRequestId = await conversationRepository.stop(
      agent,
      sessionId: sessionId,
      requestId: requestId,
      recoveryOwnerToken: recoveryOwnerToken,
    );
    if (acceptedRequestId == null) {
      _initiatedStopRequestIds.remove(requestId);
      await cache?.unmarkStopRecoveryPendingAndFlush(agent.id, sessionId, requestId);
    }
  }

  Future<void> applyStopRecovery(DeviceConfig agent, StopDraftRecovery recovery) async {
    final cache = sessionCubit.conversationCacheRepository;
    if (cache == null) return;
    if (recovery.claimRequired) {
      if (_stopRecoveryClaimIds.containsKey(recovery.stopRequestId)) return;
      final claimId = const Uuid().v4();
      _stopRecoveryClaimIds[recovery.stopRequestId] = claimId;
      try {
        await cache.setStopRecoveryClaimAndFlush(
          agent.id,
          recovery.sessionId,
          recovery.stopRequestId,
          claimId,
        );
      } catch (_) {
        _stopRecoveryClaimIds.remove(recovery.stopRequestId);
        return;
      }
      final acceptedClaimId = await conversationRepository.claimStopRecovery(
        agent,
        sessionId: recovery.sessionId,
        stopRequestId: recovery.stopRequestId,
        commandRequestId: claimId,
      );
      if (acceptedClaimId == null) {
        _stopRecoveryClaimIds.remove(recovery.stopRequestId);
        try {
          await cache.clearStopRecoveryClaimAndFlush(
            agent.id,
            recovery.sessionId,
            recovery.stopRequestId,
          );
        } catch (_) {}
      }
      return;
    }
    final draft = cache.sessionDraft(agent.id, recovery.sessionId);
    final persistedClaimId = draft?.stopRecoveryClaimIds[recovery.stopRequestId];
    final recoveryOwnerToken = draft?.stopRecoveryOwnerTokens[recovery.stopRequestId];
    final claimedByThisClient =
        recovery.recoveryReason == 'daemon_restart' &&
        recovery.claimedBy != null &&
        (_stopRecoveryClaimIds[recovery.stopRequestId] == recovery.claimedBy || persistedClaimId == recovery.claimedBy);
    final alreadyApplied = draft?.appliedStopRecoveryIds.contains(recovery.stopRequestId) == true;
    final isOwned = recovery.recoveryReason == 'daemon_restart'
        ? claimedByThisClient || alreadyApplied
        : (recoveryOwnerToken != null && recoveryOwnerToken.isNotEmpty);
    if (!isOwned) return;
    final ackByOwnerToken = recovery.recoveryReason == 'user_stop' || recovery.recoveryReason == 'pending_delete';
    if (_inFlightStopRecoveryAckIds.contains(recovery.stopRequestId)) return;
    _inFlightStopRecoveryAckIds.add(recovery.stopRequestId);
    if (alreadyApplied) {
      try {
        await cache.flushStopRecoveryDraft();
      } catch (_) {
        _inFlightStopRecoveryAckIds.remove(recovery.stopRequestId);
        return;
      }
    } else {
      try {
        // When the panel is showing this session, merge with the current
        // editor text first — synchronously, so neither the panel's pending
        // debounced save nor the acknowledgment below can overtake the
        // merge: store the editor text preserving recovery metadata,
        // prepend onto it, hand the merged text back to the editor (which
        // cancels its pending save), and only then flush and acknowledge.
        final editorText = currentEditorTextForSession?.call(recovery.sessionId);
        final bool changed;
        if (editorText != null) {
          final current =
              cache.sessionDraft(agent.id, recovery.sessionId) ??
              ConversationDraft.empty();
          cache.setSessionDraft(
            agent.id,
            recovery.sessionId,
            current.copyWith(text: editorText),
          );
          changed = cache.prependStopRecovery(
            agent.id,
            recovery.sessionId,
            stopRequestId: recovery.stopRequestId,
            texts: recovery.inputs.map((input) => input.text),
            requestIds: recovery.inputs.map((input) => input.requestId),
          );
          if (!changed) {
            _inFlightStopRecoveryAckIds.remove(recovery.stopRequestId);
            return;
          }
          final merged = cache.sessionDraft(agent.id, recovery.sessionId)?.text;
          if (merged != null) {
            applyEditorTextForSession?.call(recovery.sessionId, merged);
          }
          await cache.flushStopRecoveryDraft();
        } else {
          changed = await cache.prependStopRecoveryAndFlush(
            agent.id,
            recovery.sessionId,
            stopRequestId: recovery.stopRequestId,
            texts: recovery.inputs.map((input) => input.text),
            requestIds: recovery.inputs.map((input) => input.requestId),
          );
          if (!changed) {
            _inFlightStopRecoveryAckIds.remove(recovery.stopRequestId);
            return;
          }
        }
        final recoveredFiles = [
          for (final input in recovery.inputs) ...input.attachments,
        ];
        if (recoveredFiles.isNotEmpty) {
          publishRecoveredDraftAttachments(
            RecoveredDraftAttachments(
              agentId: agent.id,
              sessionId: recovery.sessionId,
              capability: getCapability?.call(agent.id) ?? const Capability(),
              attachments: recoveredFiles,
            ),
          );
        }
      } catch (_) {
        _inFlightStopRecoveryAckIds.remove(recovery.stopRequestId);
        return;
      }
    }
    var acknowledged = false;
    try {
      acknowledged = await conversationRepository.acknowledgeStopRecovery(
        agent,
        sessionId: recovery.sessionId,
        stopRequestId: recovery.stopRequestId,
        claimantId: recovery.recoveryReason == 'daemon_restart' ? recovery.claimedBy : null,
        recoveryOwnerToken: ackByOwnerToken ? recoveryOwnerToken : null,
      );
    } catch (_) {
      acknowledged = false;
    }
    if (!acknowledged) {
      _inFlightStopRecoveryAckIds.remove(recovery.stopRequestId);
      return;
    }
    _initiatedStopRequestIds.remove(recovery.stopRequestId);
    if (ackByOwnerToken) {
      // Local dispatch is not daemon acknowledgement. Keep the owner token
      // persisted and release the in-flight guard so every history redelivery
      // re-sends the idempotent ack until authoritative history no longer
      // carries this outcome.
      _inFlightStopRecoveryAckIds.remove(recovery.stopRequestId);
      return;
    }
    _stopRecoveryClaimIds.remove(recovery.stopRequestId);
    try {
      await cache.clearStopRecoveryClaimAndFlush(
        agent.id,
        recovery.sessionId,
        recovery.stopRequestId,
      );
    } catch (_) {}
  }

  /// Clears retained applied owner tokens only when a fresh authoritative
  /// history snapshot reports no outstanding outcome.
  ///
  /// History reports only the newest unacknowledged outcome, so any snapshot
  /// naming an outcome is inconclusive for every other retained token and
  /// must never discard it.
  Future<void> applyAuthoritativeStopRecoveryHistory(
    DeviceConfig agent,
    StopRecoveryHistorySnapshot snapshot,
  ) async {
    final cache = sessionCubit.conversationCacheRepository;
    if (cache == null) return;
    final draft = cache.sessionDraft(agent.id, snapshot.sessionId);
    if (draft == null) return;
    if (snapshot.stopRequestId != null) return;
    final staleStopRequestIds = draft.stopRecoveryOwnerTokens.keys
        .where(draft.appliedStopRecoveryIds.contains)
        .toList(growable: false);
    if (staleStopRequestIds.isEmpty) return;
    for (final stopRequestId in staleStopRequestIds) {
      _initiatedStopRequestIds.remove(stopRequestId);
      _stopRecoveryClaimIds.remove(stopRequestId);
      _inFlightStopRecoveryAckIds.remove(stopRequestId);
      try {
        await cache.clearStopRecoveryOwnerTokenAndFlush(
          agent.id,
          snapshot.sessionId,
          stopRequestId,
        );
      } catch (_) {}
      try {
        await cache.clearStopRecoveryClaimAndFlush(
          agent.id,
          snapshot.sessionId,
          stopRequestId,
        );
      } catch (_) {}
    }
  }

  Future<TurnReplayResult> replayTurn({
    required String targetRequestId,
    String? targetMessageId,
    String? targetTurnId,
    int? expectedHistoryRevision,
    required TurnReplayAction action,
    String? message,
    List<Map<String, dynamic>>? attachmentEdits,
    bool confirmedReplayUnsafe = false,
    bool confirmedDropSteers = false,
    bool requireLatestRoot = false,
  }) async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty) {
      return const TurnReplayResult(
        outcome: 'missing_session',
        safety: TurnReplaySafety.unknown,
        requiresConfirmation: false,
      );
    }
    final revision = expectedHistoryRevision ?? sessionCubit.state.selectedSession?.historyRevision ?? 0;
    final repository = conversationRepository;
    final TurnReplayResult result;
    if (attachmentEdits != null) {
      if (repository is! AttachmentReplayRepository) {
        return const TurnReplayResult(
          outcome: 'attachments_unsupported',
          safety: TurnReplaySafety.unknown,
          requiresConfirmation: false,
        );
      }
      result = await (repository as AttachmentReplayRepository).replayTurnWithAttachments(
        agent,
        sessionId: sessionId,
        targetRequestId: targetRequestId,
        targetMessageId: targetMessageId,
        targetTurnId: targetTurnId,
        expectedHistoryRevision: revision,
        action: action,
        message: message ?? '',
        attachmentEdits: attachmentEdits,
        providerInstanceId: getState().nextMessageProviderId,
        modelId: getState().nextMessageModel,
        thinkingMode: getState().nextMessageThinkingMode,
        confirmedReplayUnsafe: confirmedReplayUnsafe,
        confirmedDropSteers: confirmedDropSteers,
        requireLatestRoot: requireLatestRoot,
      );
    } else {
      result = await repository.replayTurn(
        agent,
        sessionId: sessionId,
        targetRequestId: targetRequestId,
        targetMessageId: targetMessageId,
        targetTurnId: targetTurnId,
        expectedHistoryRevision: revision,
        action: action,
        message: message,
        providerInstanceId: getState().nextMessageProviderId,
        modelId: getState().nextMessageModel,
        thinkingMode: getState().nextMessageThinkingMode,
        confirmedReplayUnsafe: confirmedReplayUnsafe,
        confirmedDropSteers: confirmedDropSteers,
        requireLatestRoot: requireLatestRoot,
      );
    }
    final nextRevision = result.historyRevision;
    final selected = sessionCubit.state.selectedSession;
    if (nextRevision != null && selected != null && selected.id == sessionId) {
      sessionCubit.applyHistoryRevision(sessionId, nextRevision);
    }
    return result;
  }

  Future<SessionForkResult> forkSession({
    required String targetMessageId,
    required String targetTurnId,
  }) async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty) {
      return const SessionForkResult(outcome: 'missing_session');
    }
    final result = await conversationRepository.forkSession(
      agent,
      sessionId: sessionId,
      targetMessageId: targetMessageId,
      targetTurnId: targetTurnId,
    );
    final child = result.child;
    if (result.isAccepted && child != null) {
      try {
        await sessionCubit.adoptForkedSession(
          child.copyWith(deviceId: child.deviceId ?? agent.id),
        );
      } catch (error, stackTrace) {
        _logger.warning(
          'Fork committed but child navigation failed.',
          error,
          stackTrace,
        );
        return SessionForkResult(
          outcome: result.outcome,
          child: child,
          navigationFailed: true,
        );
      }
    }
    return result;
  }

  Future<void> retryRuntimeNotice() async {
    final agent = getCurrentAgent();
    final notice = getState().runtimeNotice;
    if (agent == null || notice == null) {
      return;
    }
    final providerId = getState().nextMessageProviderId?.trim();
    final modelId = getState().nextMessageModel?.trim();
    await conversationRepository.retryRuntimeNotice(
      agent,
      sessionId: notice.sessionId,
      requestId: notice.requestId,
      providerInstanceId: providerId == null || providerId.isEmpty ? null : providerId,
      modelId: modelId == null || modelId.isEmpty ? null : modelId,
    );
  }

  Future<void> continueWithProvider({
    required String providerInstanceId,
    String? modelId,
  }) async {
    final agent = getCurrentAgent();
    final notice = getState().runtimeNotice;
    if (agent == null || notice == null) {
      return;
    }
    setPendingRouteSelection(
      sessionId: notice.sessionId,
      providerId: providerInstanceId,
      modelId: modelId,
    );
    emit(
      getState().copyWith(
        activeSessionId: notice.sessionId,
        pendingNextMessageProviderId: providerInstanceId,
        pendingNextMessageModel: modelId?.trim().isEmpty ?? true ? getState().pendingNextMessageModel : modelId!.trim(),
      ),
    );
    await conversationRepository.continueWithProvider(
      agent,
      sessionId: notice.sessionId,
      providerInstanceId: providerInstanceId,
      requestId: notice.requestId,
      modelId: modelId?.trim().isEmpty ?? true ? null : modelId!.trim(),
    );
  }

  /// Removes submitted secret values from any surfaced or logged error text,
  /// longest first so a shorter value cannot leave part of a longer one.
  static String secretSafeError(Object error, Map<String, String>? values) {
    var text = error.toString();
    if (values == null || values.isEmpty) return text;
    final ordered = values.values
        .where((value) => value.isNotEmpty)
        .toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final value in ordered) {
      text = text.replaceAll(value, '[REDACTED]');
    }
    return text;
  }

  /// Sends one answer and reports whether it left the Client.
  ///
  /// The pending request is removed only after the command was sent: an
  /// unreachable Agent keeps the card and surfaces the error.
  Future<bool> respondToSuspendedRequest(
    DeviceSuspendedRequest request,
    SuspendedRequestResponse response,
  ) async {
    final agent = getCurrentAgent();
    if (agent == null) return false;
    final inFlightKey = '${request.sessionId}:${request.requestId}';
    if (!_inFlightSuspendedResponseIds.add(inFlightKey)) return false;
    try {
      await conversationRepository.respondToSuspendedRequest(
        agent,
        request,
        response,
      );
      final remaining = getState().effectivePendingSuspendedRequests
          .where((item) => item.requestId != request.requestId)
          .toList(growable: false);
      emit(
        getState().copyWith(
          pendingSuspendedRequest: remaining.firstOrNull,
          pendingSuspendedRequests: remaining,
          clearPendingSuspendedRequest: remaining.isEmpty,
          error: null,
        ),
      );
      return true;
    } on SuspendedAnswerFailure catch (e) {
      emit(
        getState().copyWith(
          error: secretSafeError(
            e.isWorkspaceUnavailable ? SuspendedAnswerFailure.workspaceUnavailable : e.message,
            response.secretValues,
          ),
        ),
      );
      return false;
    } catch (e) {
      emit(getState().copyWith(error: secretSafeError(e, response.secretValues)));
      return false;
    } finally {
      _inFlightSuspendedResponseIds.remove(inFlightKey);
    }
  }

  Future<void> compactSession() async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty) {
      return;
    }
    await conversationRepository.compactSession(
      agent,
      sessionId: sessionId,
    );
  }

  Future<List<SlashCommandEntry>> searchSlashCommands({String? query}) async {
    final agent = getCurrentAgent();
    if (agent == null) {
      return const [];
    }

    return conversationRepository.searchSlashCommands(
      agent,
      query: query,
      workspaceId: selectedWorkspaceForAgent(agent)?.id,
    );
  }
}
