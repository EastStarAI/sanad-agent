import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';

/// Owns the synchronous projection of one session's change into every copy
/// `SessionCubit` holds: the authoritative cache when it has the session,
/// otherwise the per-device lists and the selected session.
///
/// The cubit injects its current state and emit callback, and the shared
/// notification-switch bookkeeping, so every projection lands on the cubit's
/// state exactly where it did before this owner existed.
class SessionProjection {
  SessionProjection({
    required SessionState Function() getState,
    required void Function(SessionState) emit,
    required ConversationCacheRepository? conversationCacheRepository,
    required Map<String, SessionNotificationSwitchState> notificationSwitches,
  }) : _getState = getState,
       _emit = emit,
       _conversationCacheRepository = conversationCacheRepository,
       _notificationSwitches = notificationSwitches;

  final SessionState Function() _getState;
  final void Function(SessionState) _emit;
  final ConversationCacheRepository? _conversationCacheRepository;
  final Map<String, SessionNotificationSwitchState> _notificationSwitches;

  /// Applies the route preferences to [sessionId] synchronously.
  void applyRoutePreferences(
    String sessionId, {
    String? providerId,
    String? model,
    String? thinkingMode,
  }) {
    final normalizedProvider = providerId?.trim();
    final effectiveProvider = (normalizedProvider == null || normalizedProvider.isEmpty) ? null : normalizedProvider;
    final normalizedModel = model?.trim();
    final effectiveModel = (normalizedModel == null || normalizedModel.isEmpty) ? null : normalizedModel;
    final normalizedThinking = thinkingMode?.trim();
    final effectiveThinking = (normalizedThinking == null || normalizedThinking.isEmpty) ? null : normalizedThinking;
    final hasThinkingKey = thinkingMode != null;

    _projectSession(
      sessionId,
      (s) => s.copyWith(
        modelProvider: effectiveProvider ?? s.modelProvider,
        model: effectiveModel ?? s.model,
        thinkingMode: hasThinkingKey ? effectiveThinking : s.thinkingMode,
        clearThinkingMode: hasThinkingKey && effectiveThinking == null,
      ),
    );
  }

  /// Applies a raw `notifications_enabled` metadata value to [sessionId].
  ///
  /// A null [rawValue] removes the key, restoring the unset default. Returns
  /// the Agent-confirmed value, which a refused request restores exactly;
  /// [confirm] records [rawValue] as that confirmed value.
  Object? applyNotificationsEnabled(String sessionId, Object? rawValue, {bool confirm = false}) {
    final previous = _projectSession(sessionId, (s) {
      final metadata = <String, dynamic>{...?s.metadata};
      if (rawValue == null) {
        metadata.remove('notifications_enabled');
      } else {
        metadata['notifications_enabled'] = rawValue;
      }
      return s.copyWith(metadata: metadata);
    });
    final switchState = _notificationSwitches.putIfAbsent(sessionId, SessionNotificationSwitchState.new);
    final confirmed = switchState.hasConfirmed ? switchState.confirmed : previous?.metadata?['notifications_enabled'];
    switchState..confirmed = confirm ? rawValue : confirmed..hasConfirmed = true;
    return confirmed;
  }

  /// Applies a thinking-mode selection to [sessionId] synchronously.
  void applyThinkingMode(String sessionId, String? thinkingMode) {
    applyRoutePreferences(
      sessionId,
      thinkingMode: thinkingMode ?? '',
    );
  }

  /// Replaces every copy of [sessionId] with the result of [update].
  ///
  /// The cache is authoritative when it holds the session; otherwise the
  /// per-device lists and the selected session are updated together. Returns
  /// the session as it was before the update, or null when nothing matched.
  Session? _projectSession(String sessionId, Session Function(Session) update) {
    final state = _getState();
    final selected = state.selectedSession;
    final target = selected?.id == sessionId
        ? selected
        : state.agentSessions.values
            .expand((sessions) => sessions)
            .where((session) => session.id == sessionId)
            .firstOrNull;
    final deviceId = target?.deviceId;

    if (_conversationCacheRepository != null && deviceId != null) {
      final list = _conversationCacheRepository.sessionsForDevice(deviceId);
      final index = list.indexWhere((s) => s.id == sessionId);
      if (index != -1) {
        final previous = list[index];
        final updated = update(previous);
        _conversationCacheRepository.applySessionUpdated(deviceId, updated);
        if (selected?.id == sessionId) {
          _emit(state.copyWith(selectedSession: updated));
        }
        return previous;
      }
    }

    final sessionsByAgent = {
      for (final entry in state.agentSessions.entries)
        entry.key: [
          for (final session in entry.value)
            if (session.id == sessionId) update(session) else session,
        ],
    };
    final updatedSelected = selected?.id == sessionId ? update(selected!) : selected;
    _emit(state.copyWith(selectedSession: updatedSelected, agentSessions: sessionsByAgent));
    return target;
  }
}
