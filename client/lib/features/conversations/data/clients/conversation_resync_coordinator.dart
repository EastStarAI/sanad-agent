import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_commands.dart';
import 'package:sanad_client/features/conversations/domain/models/history_hydration_intent.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';

/// Owns the ordering, generation token, and settled state of one conversation
/// client's reconnect/re-announce re-sync.
///
/// The session-list refresh and the open conversation's tail reconcile are
/// independent: a failed or unanswered list never delays or suppresses history,
/// and a failed history never suppresses the list. Only a session that has not
/// yet been resolved from a list/query/create response, a successful history
/// hydration, or an explicit `activateSession` stays list-first.
class ConversationResyncCoordinator {
  static final _logger = Logger('ConversationResyncCoordinator');

  final Future<SessionQueryResult> Function() _listSessions;
  final String? Function() _activeSessionId;
  final bool Function() _isConnected;
  final ConversationCommands? Function() _commands;
  final Future<void> Function(String sessionId)? _onActiveSessionMissingFromList;

  final Set<String> _resolvedSessionIds = {};
  int _generation = 0;
  _ResyncRun? _currentRun;

  ConversationResyncCoordinator({
    required Future<SessionQueryResult> Function() listSessions,
    required String? Function() activeSessionId,
    required bool Function() isConnected,
    required ConversationCommands? Function() commands,
    Future<void> Function(String sessionId)? onActiveSessionMissingFromList,
  }) : _listSessions = listSessions,
       _activeSessionId = activeSessionId,
       _isConnected = isConnected,
       _commands = commands,
       _onActiveSessionMissingFromList = onActiveSessionMissingFromList;

  void markSessionResolved(String sessionId) {
    if (sessionId.isNotEmpty) _resolvedSessionIds.add(sessionId);
  }

  void markSessionsResolved(Iterable<Session> sessions) {
    for (final session in sessions) {
      markSessionResolved(session.id);
    }
  }

  /// Invalidates the list first (the caller owns that statement), then starts
  /// the session-list refresh and the open conversation's history refresh
  /// concurrently with independent error isolation.
  Future<void> synchronize({void Function()? onListAnswered}) {
    final generation = ++_generation;
    _completeCurrentRun();
    final activeSessionId = _activeSessionId();
    final activePresent = activeSessionId != null && activeSessionId.isNotEmpty;
    final connected = _isConnected();
    final canRefreshOpen = activePresent && connected;
    final resolved = activePresent && _resolvedSessionIds.contains(activeSessionId);
    final decision = !canRefreshOpen
        ? 'skipped'
        : resolved
        ? 'concurrent'
        : 'list_first';
    final gate = !activePresent
        ? 'no_active'
        : !connected
        ? 'disconnected'
        : resolved
        ? 'none'
        : 'unresolved';
    _logger.info(
      'conv_resync active=${activePresent ? 'present' : 'absent'} '
      'connected=$connected resolved=$resolved decision=$decision gate=$gate',
    );
    final run = _ResyncRun(generation, canRefreshOpen ? activeSessionId : null);
    _currentRun = canRefreshOpen ? run : null;
    final listTask = _issueList(generation, onListAnswered);
    if (!canRefreshOpen) return listTask;

    final Future<void> historyTask;
    if (resolved) {
      historyTask = _dispatchHistory(run, activeSessionId);
    } else {
      historyTask = listTask.then((_) async {
        if (run.generation != _generation) return;
        if (!_isConnected() || _activeSessionId() != activeSessionId) {
          run.completeSuccess();
          return;
        }
        await _dispatchHistory(run, activeSessionId);
      });
    }
    return Future.wait<void>([listTask, historyTask]);
  }

  /// Settles with the current sync run's history reconcile. A matching run
  /// that was superseded or disposed completes normally; a history failure
  /// surfaces the failure to the caller without failing the sync itself.
  Future<void> awaitOpenHistoryRefresh(String sessionId) {
    final run = _currentRun;
    if (run == null || run.sessionId != sessionId) return Future<void>.value();
    return _awaitRunOutcome(run);
  }

  /// Issues only the open conversation's tail reconcile, with no session-list
  /// request and no full-window replace.
  Future<void> retryOpenConversationHistoryRefresh(String sessionId) {
    if (sessionId.isEmpty || !_isConnected() || _activeSessionId() != sessionId) {
      return Future<void>.value();
    }
    final generation = ++_generation;
    _completeCurrentRun();
    final run = _ResyncRun(generation, sessionId);
    _currentRun = run;
    unawaited(_dispatchHistory(run, sessionId));
    return _awaitRunOutcome(run);
  }

  void dispose() {
    _generation++;
    _completeCurrentRun();
    _resolvedSessionIds.clear();
  }

  Future<void> _issueList(int generation, void Function()? onListAnswered) async {
    try {
      final result = await _listSessions();
      onListAnswered?.call();
      if (generation != _generation) return;
      final activeSessionId = _activeSessionId();
      if (activeSessionId == null || activeSessionId.isEmpty) return;
      if (result.sessions.any((session) => session.id == activeSessionId)) return;
      await _onActiveSessionMissingFromList?.call(activeSessionId);
    } catch (error) {
      onListAnswered?.call();
      if (generation == _generation) {
        _logger.fine('Session-list re-sync failed: ${error.runtimeType}');
      }
    }
  }

  Future<void> _dispatchHistory(_ResyncRun run, String sessionId) async {
    try {
      await _reconcileTail(sessionId);
      if (run.generation != _generation) return;
      run.completeSuccess();
    } catch (error, stackTrace) {
      if (run.generation != _generation) return;
      _logger.warning(
        'Open conversation refresh failed session_id=$sessionId '
        'error_type=${error.runtimeType}',
      );
      run.completeError(error, stackTrace);
    }
  }

  Future<void> _reconcileTail(String sessionId) async {
    final commands = _commands();
    if (commands == null) {
      throw StateError('Conversation commands are unavailable.');
    }
    await commands.loadSessionHistory(
      sessionId,
      intent: HistoryHydrationIntent.reconcileTail,
    );
  }

  Future<void> _awaitRunOutcome(_ResyncRun run) async {
    await run.settled;
    if (run.generation != _generation) return;
    final error = run.error;
    if (error != null) {
      Error.throwWithStackTrace(error, run.stackTrace ?? StackTrace.current);
    }
  }

  void _completeCurrentRun() {
    final run = _currentRun;
    if (run != null) run.completeSuccess();
    _currentRun = null;
  }
}

class _ResyncRun {
  _ResyncRun(this.generation, this.sessionId);

  final int generation;
  final String? sessionId;
  final Completer<void> _settled = Completer<void>();
  Object? error;
  StackTrace? stackTrace;

  Future<void> get settled => _settled.future;

  void completeSuccess() {
    if (!_settled.isCompleted) _settled.complete();
  }

  void completeError(Object error, StackTrace stackTrace) {
    if (_settled.isCompleted) return;
    this.error = error;
    this.stackTrace = stackTrace;
    _settled.complete();
  }
}
