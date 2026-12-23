import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_commands.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/session_query.dart';

/// Owns one conversation client's session-list cache, paging, and publication.
///
/// The socket client keeps transport binding and conversation lifecycle; this
/// owner keeps the one bounded default page, the per-query request
/// deduplication and generation checks, and publishes each hydrated or fetched
/// default list on [sessions].
class ConversationSessionsOwner {
  static final _logger = Logger('SocketConversationClient');

  final bool Function() _isConnected;
  final ConversationCommands? Function() _commands;
  final void Function(Iterable<Session> sessions) _markSessionsResolved;
  final StreamController<List<Session>> _sessionsController =
      StreamController<List<Session>>.broadcast();

  List<Session>? _lastSessionsSnapshot;
  final Map<String, SessionQueryResult> _sessionQueryCache = {};
  final Map<String, Future<SessionQueryResult>> _sessionQueryRequests = {};
  final Map<String, int> _sessionQueryGenerations = {};
  bool _sessionsHydrationPending = true;
  Future<SessionQueryResult>? _defaultRefreshInFlight;
  int _defaultRefreshGeneration = 0;
  int _sessionQueryGeneration = 0;

  static const _defaultSessionQueryCacheKey = '__default__';
  static const _legacyDefaultPageSize = 100;

  ConversationSessionsOwner({
    required bool Function() isConnected,
    required ConversationCommands? Function() commands,
    required void Function(Iterable<Session> sessions) markSessionsResolved,
  }) : _isConnected = isConnected,
       _commands = commands,
       _markSessionsResolved = markSessionsResolved;

  Stream<List<Session>> get sessions => _sessionsController.stream;

  /// Marks the next default list read as needing a fresh hydration.
  ///
  /// Binding a socket or leaving the ready state keeps the cached rows as the
  /// disconnect fallback while forcing the next read to go back to the Agent.
  void markHydrationPending() {
    _sessionsHydrationPending = true;
  }

  Future<SessionQueryResult> getSessions({SessionQueryRequest? query}) async {
    final resolvedQuery = query;
    final queryKey = _sessionQueryCacheKeyFor(resolvedQuery);
    final isLegacyDefault = resolvedQuery == null;
    final exactCached = _sessionQueryCache[queryKey];
    if (exactCached != null && (!isLegacyDefault || !_sessionsHydrationPending)) {
      return exactCached;
    }
    if (isLegacyDefault) {
      final cached = _lastSessionsSnapshot;
      if (!_sessionsHydrationPending && cached != null) {
        return SessionQueryResult(sessions: cached, hasMore: false);
      }
    }

    if (!_isConnected() || _commands() == null) {
      if (exactCached != null) {
        return exactCached;
      }
      return SessionQueryResult(
        sessions: isLegacyDefault ? (_lastSessionsSnapshot ?? const []) : const [],
        hasMore: false,
      );
    }

    try {
      if (isLegacyDefault) {
        return await _fetchLegacyDefaultSessions();
      }
      return await _fetchSessionQuery(resolvedQuery, queryKey: queryKey);
    } catch (error) {
      _logger.severe('[SocketConversationClient] Failed to fetch sessions: $error');
      if (exactCached != null) {
        return exactCached;
      }
      if (isLegacyDefault && _lastSessionsSnapshot != null) {
        return SessionQueryResult(
          sessions: _lastSessionsSnapshot!,
          hasMore: false,
        );
      }
      rethrow;
    }
  }

  Future<SessionQueryResult> _fetchSessionQuery(SessionQueryRequest query, {required String queryKey}) {
    final inFlight = _sessionQueryRequests[queryKey];
    if (inFlight != null) {
      return inFlight;
    }

    final generation = _sessionQueryGeneration;
    final queryGeneration = _sessionQueryGenerations[queryKey] ?? 0;
    final future = _commands()!.getSessions(query: query).then((result) {
      // An authoritative list reply resolves its rows even when a concurrent
      // snapshot invalidation already superseded this cache generation.
      _markSessionsResolved(result.sessions);
      if (generation == _sessionQueryGeneration && queryGeneration == (_sessionQueryGenerations[queryKey] ?? 0)) {
        _sessionQueryCache[queryKey] = result;
      }
      return result;
    });
    _sessionQueryRequests[queryKey] = future;
    return future.whenComplete(() {
      if (identical(_sessionQueryRequests[queryKey], future)) {
        final _ = _sessionQueryRequests.remove(queryKey);
      }
    });
  }

  Future<SessionQueryResult> _fetchLegacyDefaultSessions() {
    final inFlight = _defaultRefreshInFlight;
    if (inFlight != null) return inFlight;
    final generation = ++_defaultRefreshGeneration;
    final future = _fetchLegacyDefaultSessionsUncached(generation);
    _defaultRefreshInFlight = future;
    return future.whenComplete(() {
      if (identical(_defaultRefreshInFlight, future)) _defaultRefreshInFlight = null;
    });
  }

  /// Publishes the one bounded legacy default page.
  ///
  /// The default (unfiltered) query is a single first page, never a corpus
  /// walk: no cursor is sent and no second request is issued, so cold start,
  /// reconnect, and the legacy manual refresh stay bounded. Further rows are
  /// available only through an explicit paginated query.
  Future<SessionQueryResult> _fetchLegacyDefaultSessionsUncached(int generation) async {
    final page = await _commands()!.getSessions(
      query: SessionQueryRequest(limit: _legacyDefaultPageSize),
    );
    final sessions = <Session>[];
    final seenIds = <String>{};
    for (final session in page.sessions) {
      if (seenIds.add(session.id)) {
        sessions.add(session);
      }
    }
    final result = SessionQueryResult(sessions: sessions, hasMore: false);
    // A superseded default reply does not publish, but its sessions are still
    // authoritative for resume resolution.
    _markSessionsResolved(sessions);
    if (generation == _defaultRefreshGeneration) {
      _lastSessionsSnapshot = sessions;
      _sessionQueryCache[_defaultSessionQueryCacheKey] = result;
      _sessionsHydrationPending = false;
      _publishDefaultSessions(sessions);
    }
    return result;
  }

  Future<SessionQueryResult> refreshSessions({SessionQueryRequest? query}) {
    if (query == null || query.isDefault) {
      invalidate();
    } else {
      invalidateQuery(query);
    }
    return getSessions(query: query);
  }

  /// Drops every cached list and starts a new cache generation.
  void invalidate() {
    _defaultRefreshGeneration++;
    _defaultRefreshInFlight = null;
    _sessionQueryGeneration++;
    _sessionQueryRequests.clear();
    _sessionsHydrationPending = true;
    _sessionQueryCache.clear();
  }

  /// Drops one filtered query and supersedes its in-flight reply.
  void invalidateQuery(SessionQueryRequest query) {
    _sessionQueryCache.remove(query.cacheKey);
    final _ = _sessionQueryRequests.remove(query.cacheKey);
    _sessionQueryGenerations[query.cacheKey] = (_sessionQueryGenerations[query.cacheKey] ?? 0) + 1;
  }

  /// Records and publishes a default list hydrated from a transport event.
  void applySessionsList({
    required List<Session> sessions,
    String? nextCursor,
    bool hasMore = false,
  }) {
    _lastSessionsSnapshot = sessions;
    _sessionQueryCache[_defaultSessionQueryCacheKey] = SessionQueryResult(
      sessions: sessions,
      nextCursor: nextCursor,
      hasMore: hasMore,
    );
    _sessionsHydrationPending = false;
    _publishDefaultSessions(sessions);
  }

  void dispose() {
    unawaited(_sessionsController.close());
  }

  void _publishDefaultSessions(List<Session> sessions) {
    if (!_sessionsController.isClosed) {
      _sessionsController.add(sessions);
    }
  }

  String _sessionQueryCacheKeyFor(SessionQueryRequest? query) =>
      query == null ? _defaultSessionQueryCacheKey : query.cacheKey;
}
