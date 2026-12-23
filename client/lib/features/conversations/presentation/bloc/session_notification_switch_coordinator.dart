import 'package:flutter/foundation.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Owns the per-conversation notification switch for [SessionMessagesCubit].
///
/// The switch moves optimistically through [SessionCubit] and is sent as the
/// only preference key. A refused request restores the exact previous raw
/// metadata value and returns the error text for the host cubit to surface.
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

  /// Applies [enabled] at once and sends it; returns null on success.
  Future<String?> set(bool enabled) async {
    final agent = currentAgent;
    final sessionId = this.sessionId;
    if (agent == null || sessionId == null || sessionId.isEmpty) {
      return null;
    }
    final previous = sessionCubit.applySessionNotificationsEnabled(
      sessionId,
      enabled,
    );
    try {
      await conversationRepository.updateSessionPreferences(
        agent,
        sessionId: sessionId,
        notificationsEnabled: enabled,
      );
      return null;
    } catch (e) {
      sessionCubit.applySessionNotificationsEnabled(sessionId, previous);
      final error = e.toString();
      onError(error);
      return error;
    }
  }
}
