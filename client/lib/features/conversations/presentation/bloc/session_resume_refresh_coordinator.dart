import 'dart:async';

import 'package:sanad_client/features/conversations/domain/conversation_client.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Owns the resume/reconnect refresh visibility for [SessionMessagesCubit].
///
/// Subscribes once to the repository's resynchronization signal and routes an
/// eligible active-conversation refresh through the existing delayed-loading
/// timer, overlay error flag, and retry entry point. It adds no new state,
/// widget, or duration and never requests the session list itself.
class SessionResumeRefreshCoordinator {
  final ConversationRepository _conversationRepository;
  final DeviceConfig? Function() _getAgent;
  final SessionMessagesState Function() _getState;
  final void Function(SessionMessagesState) _emit;
  final bool Function() _getIsClosed;
  final void Function(String sessionId) _scheduleDelayedLoading;
  final void Function() _cancelDelayedLoading;
  final int Function() _getNavigationGeneration;

  StreamSubscription<DeviceConfig>? _resyncSubscription;
  int _generation = 0;
  bool _disposed = false;

  SessionResumeRefreshCoordinator({
    required ConversationRepository conversationRepository,
    required DeviceConfig? Function() getAgent,
    required SessionMessagesState Function() getState,
    required void Function(SessionMessagesState) emit,
    required bool Function() getIsClosed,
    required void Function(String sessionId) scheduleDelayedLoading,
    required void Function() cancelDelayedLoading,
    required int Function() getNavigationGeneration,
  }) : _conversationRepository = conversationRepository,
       _getAgent = getAgent,
       _getState = getState,
       _emit = emit,
       _getIsClosed = getIsClosed,
       _scheduleDelayedLoading = scheduleDelayedLoading,
       _cancelDelayedLoading = cancelDelayedLoading,
       _getNavigationGeneration = getNavigationGeneration {
    final source = conversationRepository;
    if (source is ConversationResynchronizationSource) {
      _resyncSubscription = (source as ConversationResynchronizationSource).resynchronizations.listen(
        _onResynchronized,
      );
    }
  }

  void _onResynchronized(DeviceConfig agent) {
    if (_disposed || _getIsClosed()) return;
    final currentAgent = _getAgent();
    if (currentAgent == null || currentAgent.id != agent.id) return;
    final state = _getState();
    if (state.requestedSessionId != null) return;
    final sessionId = state.activeSessionId;
    if (sessionId == null || sessionId.isEmpty) return;
    final source = _conversationRepository;
    if (source is! ConversationOpenHistoryRefreshSource) return;
    final refreshSource = source as ConversationOpenHistoryRefreshSource;
    final token = ++_generation;
    final navigationGeneration = _getNavigationGeneration();
    if (state.historyLoadError != null) {
      _emit(state.copyWith(clearHistoryLoadError: true));
    }
    _scheduleDelayedLoading(sessionId);
    unawaited(
      _settleRefresh(
        request: () => refreshSource.awaitOpenHistoryRefresh(currentAgent, sessionId),
        agentId: currentAgent.id,
        sessionId: sessionId,
        token: token,
        navigationGeneration: navigationGeneration,
      ),
    );
  }

  /// Retries the active conversation's tail refresh without a session-list
  /// request or a full-window replace.
  void retry(DeviceConfig agent, String sessionId) {
    if (_disposed || _getIsClosed()) return;
    final source = _conversationRepository;
    if (source is! ConversationOpenHistoryRefreshSource) return;
    final state = _getState();
    if (state.requestedSessionId != null || state.activeSessionId != sessionId) return;
    final refreshSource = source as ConversationOpenHistoryRefreshSource;
    final token = ++_generation;
    final navigationGeneration = _getNavigationGeneration();
    _scheduleDelayedLoading(sessionId);
    _emit(state.copyWith(showDelayedLoading: false, clearHistoryLoadError: true));
    unawaited(
      _settleRefresh(
        request: () => refreshSource.retryOpenConversationHistoryRefresh(agent, sessionId),
        agentId: agent.id,
        sessionId: sessionId,
        token: token,
        navigationGeneration: navigationGeneration,
      ),
    );
  }

  Future<void> _settleRefresh({
    required Future<void> Function() request,
    required String agentId,
    required String sessionId,
    required int token,
    required int navigationGeneration,
  }) async {
    Object? error;
    try {
      await request();
    } catch (caught) {
      error = caught;
    }
    if (!_isCurrent(token, navigationGeneration, agentId, sessionId)) return;
    _cancelDelayedLoading();
    final state = _getState();
    if (error != null) {
      _emit(state.copyWith(showDelayedLoading: false, historyLoadError: 'Could not load this conversation.'));
    } else {
      _emit(state.copyWith(showDelayedLoading: false, clearHistoryLoadError: true));
    }
  }

  bool _isCurrent(int token, int navigationGeneration, String agentId, String sessionId) {
    if (_disposed || _getIsClosed() || token != _generation) return false;
    if (_getNavigationGeneration() != navigationGeneration) return false;
    final agent = _getAgent();
    if (agent == null || agent.id != agentId) return false;
    final state = _getState();
    return state.requestedSessionId == null && state.activeSessionId == sessionId;
  }

  void dispose() {
    _disposed = true;
    _generation++;
    final subscription = _resyncSubscription;
    _resyncSubscription = null;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
  }
}
