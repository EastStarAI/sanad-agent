import 'package:flutter/foundation.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Owns the per-conversation notification switch for [SessionMessagesCubit].
///
/// The switch moves optimistically through [SessionCubit] and is sent as the
/// only preference key. Requests serialize per conversation, so a burst of
/// taps settles in order: only the last one settles the projection, restoring
/// the Agent-confirmed value when it is refused.
class SessionNotificationSwitchCoordinator {
  const SessionNotificationSwitchCoordinator({
    required this.sessionCubit,
    required this.conversationRepository,
    required this.currentAgent,
    required this.sessionId,
    required this.onError,
  });

  final SessionCubit sessionCubit;
  final ConversationRepository conversationRepository;
  final DeviceConfig? currentAgent;
  final String? sessionId;

  /// Receives the refusal text so the host cubit can surface it.
  final ValueChanged<String> onError;

  /// Applies [enabled] at once and sends it after earlier requests settle.
  ///
  /// Returns the error text when its own request is refused; the returned
  /// value never changes the projection of a later pending choice.
  Future<String?> set(bool enabled) async {
    final agent = currentAgent;
    final sessionId = this.sessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty) {
      return null;
    }
    final switchState = sessionCubit.notificationSwitches.putIfAbsent(
      sessionId,
      SessionNotificationSwitchState.new,
    );
    switchState.pending++;
    sessionCubit.applySessionNotificationsEnabled(sessionId, enabled);
    final request = switchState.tail.then((_) async {
      try {
        await conversationRepository.updateSessionPreferences(
          agent,
          sessionId: sessionId,
          notificationsEnabled: enabled,
        );
        switchState
          ..confirmed = enabled
          ..hasConfirmed = true;
        if (switchState.pending == 1) {
          sessionCubit.applySessionNotificationsEnabled(sessionId, enabled);
        }
        return null;
      } catch (e) {
        final error = e.toString();
        if (switchState.pending == 1) {
          sessionCubit.applySessionNotificationsEnabled(
            sessionId,
            switchState.confirmed,
          );
          onError(error);
        }
        return error;
      } finally {
        switchState.pending--;
      }
    });
    switchState.tail = request.then((_) {});
    return request;
  }
}
