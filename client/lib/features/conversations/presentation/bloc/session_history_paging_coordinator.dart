import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Owns the older/newer history paging of the open conversation for
/// `SessionMessagesCubit`.
///
/// A page is requested only for the active session with no pending navigation,
/// and its result is published only while the cubit's navigation generation
/// and active session still match the request.
class SessionHistoryPagingCoordinator {
  SessionHistoryPagingCoordinator({
    required ConversationRepository conversationRepository,
    required DeviceConfig? Function() getAgent,
    required SessionMessagesState Function() getState,
    required void Function(SessionMessagesState) emit,
    required bool Function() getIsClosed,
    required int Function() getNavigationGeneration,
    required Logger logger,
  }) : _conversationRepository = conversationRepository,
       _getAgent = getAgent,
       _getState = getState,
       _emit = emit,
       _getIsClosed = getIsClosed,
       _getNavigationGeneration = getNavigationGeneration,
       _logger = logger;

  final ConversationRepository _conversationRepository;
  final DeviceConfig? Function() _getAgent;
  final SessionMessagesState Function() _getState;
  final void Function(SessionMessagesState) _emit;
  final bool Function() _getIsClosed;
  final int Function() _getNavigationGeneration;
  final Logger _logger;

  Future<void> loadOlderHistory() async {
    final agent = _getAgent();
    final state = _getState();
    final sessionId = state.activeSessionId;
    if (agent == null ||
        sessionId == null ||
        state.isOlderHistoryLoading ||
        !state.hasOlderHistory ||
        state.requestedSessionId != null ||
        state.isHistoryLoading) {
      return;
    }
    final generation = _getNavigationGeneration();
    _emit(
      state.copyWith(
        isOlderHistoryLoading: true,
        clearOlderHistoryError: true,
      ),
    );
    try {
      await _conversationRepository.loadOlderSessionHistory(agent, sessionId);
      if (_getIsClosed() || generation != _getNavigationGeneration() || _getState().activeSessionId != sessionId) {
        return;
      }
      _emit(
        _getState().copyWith(
          messages: _conversationRepository.currentMessages(agent),
          hasOlderHistory: _conversationRepository.historyHasMore(agent),
          hasNewerHistory: _conversationRepository.historyHasNewer(agent),
          isOlderHistoryLoading: false,
          clearOlderHistoryError: true,
          isNewerHistoryLoading: false,
          clearNewerHistoryError: true,
        ),
      );
    } catch (error, stackTrace) {
      if (_getIsClosed() || generation != _getNavigationGeneration()) return;
      _logger.warning(
        'Older history load failed device_id=${agent.id} '
        'session_id=$sessionId error_type=${error.runtimeType}',
        error,
        stackTrace,
      );
      _emit(
        _getState().copyWith(
          isOlderHistoryLoading: false,
          olderHistoryError: 'Could not load earlier messages.',
        ),
      );
    }
  }

  Future<void> loadNewerHistory() async {
    final agent = _getAgent();
    final state = _getState();
    final sessionId = state.activeSessionId;
    if (agent == null ||
        sessionId == null ||
        state.isNewerHistoryLoading ||
        !state.hasNewerHistory ||
        state.requestedSessionId != null ||
        state.isHistoryLoading) {
      return;
    }
    final generation = _getNavigationGeneration();
    _emit(
      state.copyWith(
        isNewerHistoryLoading: true,
        clearNewerHistoryError: true,
      ),
    );
    try {
      await _conversationRepository.loadNewerSessionHistory(agent, sessionId);
      if (_getIsClosed() || generation != _getNavigationGeneration() || _getState().activeSessionId != sessionId) {
        return;
      }
      _emit(
        _getState().copyWith(
          messages: _conversationRepository.currentMessages(agent),
          hasNewerHistory: _conversationRepository.historyHasNewer(agent),
          isNewerHistoryLoading: false,
          clearNewerHistoryError: true,
        ),
      );
    } catch (error, stackTrace) {
      if (_getIsClosed() || generation != _getNavigationGeneration()) return;
      _logger.warning(
        'Newer history load failed device_id=${agent.id} '
        'session_id=$sessionId error_type=${error.runtimeType}',
        error,
        stackTrace,
      );
      _emit(
        _getState().copyWith(
          isNewerHistoryLoading: false,
          newerHistoryError: 'Could not load later messages.',
        ),
      );
    }
  }
}
