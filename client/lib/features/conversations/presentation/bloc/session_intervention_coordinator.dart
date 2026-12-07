import 'dart:async';

import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/compaction_event_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/models/session_fork_result.dart';
import 'package:sanad_client/features/conversations/domain/models/slash_command_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/conversation_draft.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_draft_recovery.dart';
import 'package:sanad_client/features/conversations/domain/models/stop_recovery_ack_result.dart';
import 'package:sanad_client/features/conversations/domain/models/recovered_draft_attachment.dart';
import 'package:sanad_client/features/conversations/domain/models/turn_replay_result.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/devices/domain/device_preferences_repository.dart';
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
  }) setPendingRouteSelection;
  final Map<String, String> nextMessageProviderByAgentId;
  final Map<String, String> nextMessageModelByAgentId;
  final Map<String, String> nextMessageThinkingByAgentId;
  final DeviceWorkspace? Function(DeviceConfig) selectedWorkspaceForAgent;

  final Set<String> _initiatedStopRequestIds = {};
  final Map<String, String> _stopRecoveryClaimIds = {};

  /// Stop-recovery acknowledgments already dispatched by this client.
  ///
  /// A second delivery of the same recovery (a reconnect replay, a duplicate
  /// stream event, or a rebuilt UI surface) must not dispatch a second
  /// acknowledgment, so the request id is claimed for the whole in-flight
  /// window and released only when the attempt settles.
  final Set<String> _inFlightStopRecoveryAckIds = {};
  StreamSubscription<StopDraftRecovery>? _stopRecoverySubscription;
  StreamSubscription<StopRecoveryAckResult>? _stopRecoveryAckSubscription;

  /// Releases every in-flight stop-recovery acknowledgment claim.
  ///
  /// Called when the owning session surface is torn down or reset so a stale
  /// claim can never suppress a legitimate later acknowledgment.
  void clearInFlightStopRecoveryAcks() => _inFlightStopRecoveryAckIds.clear();

  /// Links the recovery-event and correlated-ack streams for [agent].
  ///
  /// The coordinator owns both subscriptions so a rebind, an agent reset, or a
  /// close always stops them as one unit; a stale ack can never bind authority
  /// to a different Agent's draft.
  void bindStopRecoveryStreams(DeviceConfig agent, ConversationRepository repository) {
    unawaited(_stopRecoverySubscription?.cancel());
    unawaited(_stopRecoveryAckSubscription?.cancel());
    _stopRecoverySubscription = repository
        .watchStopRecoveries(agent)
        .listen((recovery) => unawaited(applyStopRecovery(agent, recovery)));
    _stopRecoveryAckSubscription = repository
        .watchStopRecoveryAckResults(agent)
        .listen((result) => unawaited(applyStopRecoveryAckResult(agent, result)));
  }

  /// Stops both streams and drops any in-flight ack claim.
  void resetStopRecoveryStreams() {
    unawaited(_stopRecoverySubscription?.cancel());
    unawaited(_stopRecoveryAckSubscription?.cancel());
    clearInFlightStopRecoveryAcks();
  }

  Future<void> disposeStopRecoveryStreams() async {
    await _stopRecoverySubscription?.cancel();
    await _stopRecoveryAckSubscription?.cancel();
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
  });

  Future<void> steerMessage(String text, {required String requestId}) async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty) return;
    emit(getState().copyWith(
      queuedMutationRequestIds: {...getState().queuedMutationRequestIds, requestId},
    ));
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
    emit(getState().copyWith(
      queuedMutationRequestIds: {...getState().queuedMutationRequestIds, requestId},
    ));
    final operationId = await conversationRepository.deleteQueuedMessage(
      agent,
      requestId: requestId,
      sessionId: sessionId,
    );
    if (operationId == null) {
      emit(getState().copyWith(
        queuedMutationRequestIds: {...getState().queuedMutationRequestIds}..remove(requestId),
      ));
    }
  }

  Future<void> cancelPendingSteer({required String requestId}) async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || requestId.isEmpty) return;
    emit(
      getState().copyWith(
        pendingSteerCancellationRequestIds: {
          ...getState().pendingSteerCancellationRequestIds,
          requestId,
        },
      ),
    );
    final operationId = await conversationRepository.cancelPendingSteer(
      agent,
      requestId: requestId,
      sessionId: sessionId,
    );
    if (operationId == null) {
      emit(
        getState().copyWith(
          pendingSteerCancellationRequestIds: {
            ...getState().pendingSteerCancellationRequestIds,
          }..remove(requestId),
        ),
      );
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
    String? acceptedRequestId;
    try {
      acceptedRequestId = await conversationRepository.stop(
        agent,
        sessionId: sessionId,
        requestId: requestId,
        recoveryOwnerToken: recoveryOwnerToken,
      );
    } catch (_) {
      // A stop that never left this process can never produce a recovery; the
      // pending marker must not outlive the attempt and pause later sends.
      acceptedRequestId = null;
    }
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
      String? acceptedClaimId;
      try {
        acceptedClaimId = await conversationRepository.claimStopRecovery(
          agent,
          sessionId: recovery.sessionId,
          stopRequestId: recovery.stopRequestId,
          commandRequestId: claimId,
        );
      } catch (_) {
        // The claim never left this process; drop the local marker so the same
        // recovery can be claimed again on its next delivery instead of being
        // suppressed by an attempt that cannot settle.
        acceptedClaimId = null;
      }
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
        (_stopRecoveryClaimIds[recovery.stopRequestId] == recovery.claimedBy ||
            persistedClaimId == recovery.claimedBy);
    final alreadyApplied =
        draft?.appliedStopRecoveryIds.contains(recovery.stopRequestId) == true;
    // A re-delivery after a lost acknowledgement result still owns its surfaced
    // rows: they carry no grant yet, so the acknowledgement may be replayed and
    // the same opaque grants come back.
    final awaitingGrant =
        draft?.recoveredAttachments.any(
          (attachment) =>
              attachment.stopRequestId == recovery.stopRequestId &&
              !attachment.isRestorable,
        ) ==
        true;
    final isOwned = recovery.recoveryReason == 'daemon_restart'
        ? claimedByThisClient || alreadyApplied
        : (recoveryOwnerToken != null &&
              recoveryOwnerToken.isNotEmpty &&
              (!alreadyApplied || awaitingGrant));
    if (!isOwned) return;
    if (_inFlightStopRecoveryAckIds.contains(recovery.stopRequestId)) return;
    _inFlightStopRecoveryAckIds.add(recovery.stopRequestId);
    final surfaced = _surfacedAttachments(recovery, draft);
    try {
      final changed = await cache.prependStopRecoveryAndFlush(
        agent.id,
        recovery.sessionId,
        stopRequestId: recovery.stopRequestId,
        texts: recovery.inputs.map((input) => input.text),
        attachments: surfaced,
      );
      if (!changed && !alreadyApplied) {
        _inFlightStopRecoveryAckIds.remove(recovery.stopRequestId);
        return;
      }
    } catch (_) {
      _inFlightStopRecoveryAckIds.remove(recovery.stopRequestId);
      return;
    }
    final claimantId = recovery.recoveryReason == 'daemon_restart'
        ? (recovery.claimedBy ?? persistedClaimId)
        : null;
    final ownerToken = recoveryOwnerToken;
    try {
      await conversationRepository.acknowledgeStopRecovery(
        agent,
        sessionId: recovery.sessionId,
        stopRequestId: recovery.stopRequestId,
        claimantId: claimantId,
        recoveryOwnerToken: recovery.recoveryReason == 'user_stop' ? ownerToken : null,
      );
    } finally {
      // The acknowledgement is replay-safe, so the claim guards only its own
      // in-flight window instead of suppressing a legitimate later replay.
      _inFlightStopRecoveryAckIds.remove(recovery.stopRequestId);
    }
    _initiatedStopRequestIds.remove(recovery.stopRequestId);
  }

  /// Links the grants the daemon minted for one acknowledged Stop.
  ///
  /// Nothing is retired before the draft owns a replayable grant-and-actor
  /// pair: [ConversationCacheRepository.applyStopRecoveryGrantsAndFlush] writes
  /// the binding and the retired owner/claim authority as one persisted state.
  Future<void> applyStopRecoveryAckResult(
    DeviceConfig agent,
    StopRecoveryAckResult result,
  ) async {
    final cache = sessionCubit.conversationCacheRepository;
    if (cache == null) return;
    final draft = cache.sessionDraft(agent.id, result.sessionId);
    if (draft == null) return;
    if (!draft.appliedStopRecoveryIds.contains(result.stopRequestId)) return;
    final ownerToken = draft.stopRecoveryOwnerTokens[result.stopRequestId];
    final claimId = draft.stopRecoveryClaimIds[result.stopRequestId];
    final actorToken = ownerToken ?? claimId;
    final actorKind = ownerToken != null
        ? RecoveredAttachmentActor.owner
        : claimId != null
        ? RecoveredAttachmentActor.claim
        : null;
    if (!result.acknowledged) {
      // A refused actor is terminal for this attempt: the text and files stay
      // in the draft and are reported as not restored, never re-guessed.
      _logger.info(
        'Stop recovery acknowledgement refused type=actor session=${result.sessionId}',
      );
      return;
    }
    if (result.grants.isEmpty) {
      await cache.clearStopRecoveryAuthorityAndFlush(
        agent.id,
        result.sessionId,
        result.stopRequestId,
      );
      return;
    }
    if (actorToken == null || actorKind == null) {
      _logger.info(
        'Stop recovery grants received without a surviving actor session=${result.sessionId}',
      );
      return;
    }
    final bound = await cache.applyStopRecoveryGrantsAndFlush(
      agent.id,
      result.sessionId,
      stopRequestId: result.stopRequestId,
      grants: result.grants,
      actorToken: actorToken,
      actorKind: actorKind,
    );
    if (!bound) {
      _logger.info(
        'Stop recovery grants did not match surfaced rows session=${result.sessionId} grants=${result.grants.length}',
      );
    }
    _stopRecoveryClaimIds.remove(result.stopRequestId);
  }

  /// Metadata-only rows for the files this recovery surfaced, in input order.
  List<RecoveredDraftAttachment> _surfacedAttachments(
    StopDraftRecovery recovery,
    ConversationDraft? draft,
  ) {
    final existingIds = {
      for (final attachment in draft?.recoveredAttachments ?? const [])
        attachment.attachmentId,
    };
    var order = (draft?.recoveredAttachments ?? const []).fold<int>(
      0,
      (highest, attachment) =>
          attachment.order > highest ? attachment.order : highest,
    );
    final surfaced = <RecoveredDraftAttachment>[];
    for (final input in recovery.inputs) {
      for (final attachment in input.attachments) {
        order += 1;
        if (attachment.id.isEmpty || existingIds.contains(attachment.id)) {
          continue;
        }
        surfaced.add(
          RecoveredDraftAttachment.surfaced(
            stopRequestId: recovery.stopRequestId,
            attachmentId: attachment.id,
            safeName: attachment.safeName,
            mimeType: attachment.mimeType,
            kind: attachment.kind,
            byteSize: attachment.byteSize,
            order: order,
          ),
        );
      }
    }
    return surfaced;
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
    final revision =
        expectedHistoryRevision ??
        sessionCubit.state.selectedSession?.historyRevision ??
        0;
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
      result = await (repository as AttachmentReplayRepository)
          .replayTurnWithAttachments(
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
      providerInstanceId:
          providerId == null || providerId.isEmpty ? null : providerId,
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
        pendingNextMessageModel: modelId?.trim().isEmpty ?? true
            ? getState().pendingNextMessageModel
            : modelId!.trim(),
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

  Future<void> respondToSuspendedRequest(
    DeviceSuspendedRequest request, {
    required bool allow,
    String? scope,
    String? comment,
    String? answer,
    Map<String, String>? secretValues,
  }) async {
    final agent = getCurrentAgent();
    if (agent == null) return;
    try {
      await conversationRepository.respondToSuspendedRequest(
        agent,
        request,
        allow: allow,
        scope: scope,
        comment: comment,
        answer: answer,
        secretValues: secretValues,
      );
      emit(
        getState().copyWith(
          clearPendingSuspendedRequest: true,
        ),
      );
    } catch (e) {
      emit(getState().copyWith(error: e.toString()));
    }
  }

  Future<SessionCompactResult> compactSession() async {
    final agent = getCurrentAgent();
    final sessionId = getState().activeSessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty) {
      return const SessionCompactResult(outcome: 'missing_session');
    }
    return conversationRepository.compactSession(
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
