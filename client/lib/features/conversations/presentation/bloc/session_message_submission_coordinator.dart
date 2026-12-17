import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/conversations/domain/models/message_delivery_intent.dart';
import 'package:sanad_client/features/conversations/domain/diagnostics/conversation_latency_trace.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

import 'session_cubit.dart';
import 'session_messages_state.dart';

typedef AttachmentUploadProgressCallback = void Function(int fileIndex, double progress);

/// Owns user-message submission for [SessionMessagesCubit]: eager session
/// creation, attachment admission/dispatch with hosted upload progress,
/// thinking-mode application, and the correlation request persisted for
/// canonical acceptance. Keeping this responsibility out of the cubit keeps
/// the state owner within the file-size ratchet.
class SessionMessageSubmissionCoordinator {
  SessionMessageSubmissionCoordinator({
    required this.conversationRepository,
    required this.sessionCubit,
    required this.getCurrentAgent,
    required this.getState,
    required this.emit,
    required this.nextMessageThinkingByAgentId,
    required this.selectedWorkspaceForAgent,
    required this.requiresWorkspace,
    required this.effectiveProviderFor,
    required this.effectiveModelFor,
    required this.freshSessionIdsAwaitingFirstTurn,
  });

  final ConversationRepository conversationRepository;
  final SessionCubit sessionCubit;
  final DeviceConfig? Function() getCurrentAgent;
  final SessionMessagesState Function() getState;
  final void Function(SessionMessagesState) emit;
  final Map<String, String> nextMessageThinkingByAgentId;
  final DeviceWorkspace? Function(DeviceConfig agent) selectedWorkspaceForAgent;
  final bool Function(DeviceConfig agent) requiresWorkspace;
  final String? Function(DeviceConfig? agent, String? sessionId) effectiveProviderFor;
  final String? Function(DeviceConfig? agent, String? sessionId) effectiveModelFor;
  final Set<String> freshSessionIdsAwaitingFirstTurn;

  /// Sends [text], creating the session first when none is active.
  ///
  /// [omitThinkingMode] is set by the composer when the target route's
  /// resolved thinking control is `noControl`/`unknown`: the user cannot see or
  /// choose a value there, so no `thinking_mode` is sent with `create_session`
  /// or the turn and none is written onto the new session. The stored
  /// per-device preference is left untouched for routes that do offer it.
  Future<bool> sendMessage(
    String text, {
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
    List<Map<String, dynamic>> attachments = const [],
    bool omitThinkingMode = false,
    SendLatencyStamp? sendStamp,
    AttachmentUploadProgressCallback? onAttachmentUploadProgress,
    void Function(String sessionId)? onSessionCreated,
  }) async {
    final agent = getCurrentAgent();
    if (agent == null) return false;
    final thinkingForTurn = omitThinkingMode ? null : nextMessageThinkingByAgentId[agent.id];
    final workspaceId = selectedWorkspaceForAgent(agent)?.id;
    if (requiresWorkspace(agent) && (workspaceId == null || workspaceId.isEmpty)) {
      emit(getState().copyWith(error: 'Select a workspace before sending your first Sanad Agent message.'));
      return false;
    }

    try {
      var targetSessionId = getState().activeSessionId;
      if (targetSessionId == null || targetSessionId.isEmpty) {
        // Unified session-creation path: the first send always creates the
        // session eagerly (with or without a workspace), then navigates to it.
        // There is no deferred daemon-side draft creation path.
        final createdSession = await conversationRepository.createSession(
          agent,
          workspaceId: workspaceId,
          title: text.length > 80 ? '${text.substring(0, 77)}...' : text,
          isTitlePlaceholder: true,
          providerId: effectiveProviderFor(agent, targetSessionId),
          model: effectiveModelFor(agent, targetSessionId),
          thinkingMode: thinkingForTurn,
        );
        targetSessionId = createdSession.id;
        onSessionCreated?.call(createdSession.id);
        freshSessionIdsAwaitingFirstTurn.add(createdSession.id);
        conversationRepository.activateSession(agent, targetSessionId);
        // Keep SessionCubit's selectedSession in sync with the locally created
        // session immediately, so that stream listeners in the cubit (which
        // derive activeSessionId via _selectedSessionBelongsToCurrentClient)
        // do not clear activeSessionId before the remote session_created event
        // arrives. Without this, the next sendMessage() would see a null
        // activeSessionId and create yet another new session.
        sessionCubit.markSessionSelectedSync(createdSession);
        sessionCubit.transferNewConversationDraftToSession(
          agent.id,
          createdSession.id,
        );
        emit(getState().copyWith(activeSessionId: targetSessionId));
      }

      final repository = conversationRepository;
      final String? requestId;
      if (attachments.isNotEmpty) {
        if (repository is! AttachmentSendRepository) {
          throw StateError('Attachment admission is unavailable.');
        }
        requestId = await (repository as AttachmentSendRepository).sendMessageWithAttachments(
          agent,
          text,
          sessionId: targetSessionId,
          workspaceId: workspaceId,
          providerId: effectiveProviderFor(agent, targetSessionId),
          model: effectiveModelFor(agent, targetSessionId),
          thinkingMode: thinkingForTurn,
          attachments: attachments,
          intent: intent,
          sendStamp: sendStamp,
          onAttachmentUploadProgress: onAttachmentUploadProgress,
        );
      } else {
        requestId = await repository.sendMessage(
          agent,
          text,
          sessionId: targetSessionId,
          workspaceId: workspaceId,
          providerId: effectiveProviderFor(agent, targetSessionId),
          model: effectiveModelFor(agent, targetSessionId),
          thinkingMode: thinkingForTurn,
          intent: intent,
          sendStamp: sendStamp,
        );
      }
      if (targetSessionId.isNotEmpty && !omitThinkingMode) {
        sessionCubit.applyThinkingMode(targetSessionId, thinkingForTurn);
      }
      if (requestId != null && targetSessionId.isNotEmpty) {
        sessionCubit.markSessionDraftAwaitingAcceptance(
          agent.id,
          targetSessionId,
          requestId,
        );
        return true;
      }
      return false;
    } catch (e) {
      emit(getState().copyWith(error: e.toString()));
      return false;
    }
  }
}
