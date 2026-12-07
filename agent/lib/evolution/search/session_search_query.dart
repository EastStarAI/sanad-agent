import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../db/schema/search_projection_schema.dart';
import '../models/session_history_page.dart';
import '../models/session_search.dart';
import '../models/session_state.dart';
import 'search_fallback_reducer.dart';
import 'session_search_projection.dart';

/// The single conversation-search read path.
///
/// It is bound to one SQLite connection and used by three callers: the
/// in-process search inside the daemon, the off-pump worker isolate holding its
/// own read-only connection, and the offline benchmark. Both arms below return
/// the same session columns and the same `(match_rank, order_at, session_id)`
/// ordering, so a session served by either arm keeps the ranking and the cursor
/// contract unchanged.
///
/// Sessions whose projection rows are authoritative (`complete = 1`) are
/// answered from `search_surfaces` alone: no JSON parsing, no terminal
/// classifier subquery, and no Dart normalization callback. Sessions that the
/// backfill has not rebuilt yet keep the pinned legacy statement, restricted to
/// exactly those sessions, so a partially backfilled database returns the same
/// hits as a fully backfilled one at every instant.
class SessionSearchQueryEngine {
  final Database _db;

  SessionSearchQueryEngine(this._db);

  /// Offline phase accounting, or `null` in production.
  ///
  /// The read path is identical with and without it; when unset nothing is
  /// timed and no counter is touched. It exists because the fallback's cost is
  /// an open question that only measurement on a real copy can answer, and a
  /// phase breakdown is what makes that measurement actionable. It records
  /// durations, counts, and aggregate payload bytes only — never a query term,
  /// never a field value.
  SearchPhaseTimings? timings;

  /// Arm and pending count of the most recent read, for the lifecycle line.
  ///
  /// `lastPendingSessions` is the number of sessions the projection has not
  /// completed yet — the unprojected fraction of the database — not the number
  /// of incomplete sessions this query happened to match. It is read from the
  /// same scan the fallback arm already performs, so it costs no extra
  /// statement, and it is the number the readiness curve is plotted against.
  SessionSearchArm lastArm = SessionSearchArm.none;
  int lastPendingSessions = 0;

  SessionSearchResult search(SessionSearchRequest request) {
    final rows = selectRows(request);
    return buildResult(
      rows: rows,
      snippets: snippetSources(rows),
      request: request,
      arm: lastArm,
      pendingSessions: lastPendingSessions,
    );
  }

  /// Returns the merged page, at most `limit + 1` rows.
  ///
  /// Complete sessions are answered by the projection arm in one statement.
  /// Incomplete sessions are answered by [SearchSurfaceDefinition] itself — the
  /// same definition the writer and the backfill build from — so the fallback
  /// cannot drift from the projection, and it performs no SQL JSON extraction,
  /// no correlated successor seek, and no per-row classifier call. Both arms
  /// produce the same row shape, and the page order, keyset cursor, and
  /// `has_more` proof are applied once, in Dart, over the merged set.
  List<Map<String, Object?>> selectRows(SessionSearchRequest request) {
    final cursor = request.cursor == null
        ? null
        : _decodeSearchCursor(request.cursor!, request.fingerprint);
    final projected = _projectedRows(request.query);
    final fallback = _fallbackRows(request.query);
    final rows = <Map<String, Object?>>[...projected, ...fallback];
    lastArm = switch ((projected.isEmpty, fallback.isEmpty)) {
      (true, true) => SessionSearchArm.none,
      (false, true) => SessionSearchArm.projection,
      (true, false) => SessionSearchArm.fallback,
      (_) => SessionSearchArm.mixed,
    };
    final mergeWatch = _startPhase();
    if (cursor != null) {
      rows.removeWhere((row) => !_followsCursor(row, cursor));
    }
    rows.sort(_compareRows);
    final cap = request.limit + 1;
    if (timings != null) {
      timings!
        ..mergeMicros += _elapsed(mergeWatch)
        ..candidateRows += rows.length
        ..queries += 1;
    }
    return rows.length > cap ? rows.sublist(0, cap) : rows;
  }

  /// The projection arm: sessions whose surfaces are complete and contain the
  /// needle. Unordered; the merge owns the page order.
  List<Map<String, Object?>> _projectedRows(String needle) {
    final watch = _startPhase();
    final rows = _db
        .select(_projectedStatement, [needle])
        .map((row) => Map<String, Object?>.from(row))
        .toList(growable: false);
    _endPhase(watch, (timings) => timings.projectionMicros += _elapsed(watch));
    return rows;
  }

  /// The fallback arm: sessions with no complete projection, reduced with the
  /// one surface definition instead of SQL JSON extraction.
  ///
  /// Bounded by the number of incomplete sessions, one indexed message read
  /// each, and it does no work at all once the projection covers every session.
  List<Map<String, Object?>> _fallbackRows(String needle) {
    final scanWatch = _startPhase();
    final sessions = _db.select('''
      SELECT s.*
      FROM sessions s
      LEFT JOIN ${SearchProjectionSchema.stateTable} p
        ON p.session_id = s.session_id
      WHERE p.session_id IS NULL OR p.complete = 0
      ''');
    // Every session this scan returned is pending, whether or not it matches
    // this needle: that is the number the readiness line reports.
    lastPendingSessions = sessions.length;
    if (timings != null) {
      timings!.incompleteSessions += sessions.length;
      timings!.sessionScanMicros += _elapsed(scanWatch);
    }
    if (sessions.isEmpty) return const [];
    final rows = <Map<String, Object?>>[];
    for (final raw in sessions) {
      final session = Map<String, Object?>.from(raw);
      final hit = _fallbackHit(session, needle);
      if (hit == null) continue;
      rows.add({
        ...session,
        'order_at':
            session['last_user_message_at'] ?? session['created_at'] ?? '',
        'match_rank': hit.rank,
        'match_row_id': hit.rowId,
        'match_anchor_kind': hit.kind,
        'match_anchor_ordinal': hit.ordinal,
        'match_source_field': hit.sourceField,
        'match_content': hit.content,
      });
    }
    return rows;
  }

  /// One session's best match, reduced by the shared reducer so the production
  /// path and the offline fanout prototype cannot diverge.
  SearchFallbackHit? _fallbackHit(Map<String, Object?> session, String needle) {
    final reduceWatch = _startPhase();
    final hit = reduceSessionFallback(
      _db,
      session,
      needle,
      onMessagesRead: (count) => timings?.messagesRead += count,
    );
    if (timings != null) timings!.reduceMicros += _elapsed(reduceWatch);
    return hit;
  }

  /// `match_rank ASC, order_at DESC, session_id DESC` — the page order the
  /// statement used to apply in SQL.
  static int _compareRows(Map<String, Object?> a, Map<String, Object?> b) {
    final byRank = (a['match_rank'] as int).compareTo(b['match_rank'] as int);
    if (byRank != 0) return byRank;
    final byOrder = ((b['order_at'] as String?) ?? '').compareTo(
      (a['order_at'] as String?) ?? '',
    );
    if (byOrder != 0) return byOrder;
    return (b['session_id'] as String).compareTo(a['session_id'] as String);
  }

  static bool _followsCursor(
    Map<String, Object?> row,
    ({int rank, String orderAt, String sessionId}) cursor,
  ) {
    final rank = row['match_rank'] as int;
    if (rank != cursor.rank) return rank > cursor.rank;
    final orderAt = (row['order_at'] as String?) ?? '';
    if (orderAt != cursor.orderAt) return orderAt.compareTo(cursor.orderAt) < 0;
    return (row['session_id'] as String).compareTo(cursor.sessionId) < 0;
  }

  /// Raw snippet text for every row, parallel to [rows].
  List<String?> snippetSources(List<Map<String, Object?>> rows) => [
    for (final row in rows) _snippetSource(row),
  ];

  /// Builds the public result from raw rows and their snippet sources.
  ///
  /// Shared by the in-process path and the worker isolate, so both produce the
  /// same hits, the same `has_more`, and the same cursor.
  static SessionSearchResult buildResult({
    required List<Map<String, Object?>> rows,
    required List<String?> snippets,
    required SessionSearchRequest request,
    SessionSearchArm arm = SessionSearchArm.none,
    int pendingSessions = 0,
  }) {
    final hits = <SessionSearchHit>[];
    for (var index = 0; index < rows.length && index < request.limit; index++) {
      final row = rows[index];
      final rank = row['match_rank'] as int;
      final rowId = row['match_row_id'] as int?;
      final anchorKind = row['match_anchor_kind'] as String?;
      final anchorOrdinal = row['match_anchor_ordinal'] as int?;
      hits.add(
        SessionSearchHit(
          session: SessionState.fromMap(row, const []),
          matchKind: switch (rank) {
            0 => SessionSearchMatchKind.titleAndContent,
            1 => SessionSearchMatchKind.title,
            _ => SessionSearchMatchKind.content,
          },
          snippet: _searchSnippet(snippets[index], request.query),
          anchorEventId:
              rowId == null || anchorKind == null || anchorOrdinal == null
              ? null
              : SessionHistoryEventId.canonical(
                  sessionId: row['session_id'].toString(),
                  rowId: rowId,
                  kind: anchorKind,
                  ordinal: anchorOrdinal,
                ),
        ),
      );
    }
    final hasMore = rows.length > request.limit;
    final last = hits.lastOrNull;
    return SessionSearchResult(
      hits: hits,
      arm: arm,
      pendingSessions: pendingSessions,
      hasMore: hasMore,
      nextCursor: hasMore && last != null
          ? _encodeSearchCursor(
              fingerprint: request.fingerprint,
              rank: rows[request.limit - 1]['match_rank'] as int,
              orderAt: rows[request.limit - 1]['order_at'] as String,
              sessionId: last.session.sessionId,
            )
          : null,
    );
  }

  /// Raw surface text for the matched row.
  ///
  /// A projection hit stores only the normalized copy, so the snippet is read
  /// back from the message row it points at, using the surface's source field.
  /// Nothing new is stored at rest and the snippet keeps highlighting the user's
  /// original term exactly as before.
  String? _snippetSource(Map<String, Object?> row) {
    final content = row['match_content'] as String?;
    if (content != null) return content;
    final rowId = row['match_row_id'] as int?;
    final field = row['match_source_field'] as String?;
    if (rowId == null || field == null) return null;
    final source = _db.select('SELECT data FROM messages WHERE id = ?', [
      rowId,
    ]);
    if (source.isEmpty) return null;
    try {
      final decoded = jsonDecode(source.first['data'] as String);
      if (decoded is! Map) return null;
      final value = decoded[field];
      return value is String ? value : null;
    } on Object {
      return null;
    }
  }

  static String? _searchSnippet(String? content, String query) {
    if (content == null || content.trim().isEmpty) return null;
    final display = content.trim().replaceAll(RegExp(r'\s+'), ' ');
    final normalized = SessionSearchRequest.normalize(display);
    final index = normalized.indexOf(query);
    if (index < 0) return null;
    final start = (index - SessionSearchRequest.maxSnippetLength ~/ 2).clamp(
      0,
      display.length,
    );
    final end = (start + SessionSearchRequest.maxSnippetLength).clamp(
      0,
      display.length,
    );
    return '${start > 0 ? '…' : ''}${display.substring(start, end)}${end < display.length ? '…' : ''}';
  }

  ({int rank, String orderAt, String sessionId}) _decodeSearchCursor(
    String cursor,
    String fingerprint,
  ) {
    try {
      final decoded = jsonDecode(utf8.decode(base64Url.decode(cursor)));
      if (decoded is! Map ||
          decoded['v'] != 1 ||
          decoded['q'] != fingerprint ||
          decoded['r'] is! int ||
          decoded['t'] is! String ||
          decoded['s'] is! String) {
        throw const FormatException();
      }
      return (
        rank: decoded['r'] as int,
        orderAt: decoded['t'] as String,
        sessionId: decoded['s'] as String,
      );
    } catch (_) {
      throw ArgumentError('Invalid or stale search cursor');
    }
  }

  static String _encodeSearchCursor({
    required String fingerprint,
    required int rank,
    required String orderAt,
    required String sessionId,
  }) => base64Url.encode(
    utf8.encode(
      jsonEncode({
        'v': 1,
        'q': fingerprint,
        'r': rank,
        't': orderAt,
        's': sessionId,
      }),
    ),
  );


  Stopwatch? _startPhase() => timings == null ? null : (Stopwatch()..start());

  static int _elapsed(Stopwatch? watch) =>
      watch == null ? 0 : watch.elapsedMicroseconds;

  void _endPhase(Stopwatch? watch, void Function(SearchPhaseTimings) add) {
    final sink = timings;
    if (sink == null || watch == null) return;
    add(sink);
  }

  /// The projection arm's complete statement: one needle placeholder, no
  /// ordering, no limit. Ordering and the page boundary belong to the merge.
  static const _projectedStatement = '''
    WITH proj_hits AS (
      SELECT sf.surface_id, sf.session_id, sf.message_row_id,
             sf.surface_kind, sf.anchor_ordinal, sf.candidate_priority,
             sf.source_field
      FROM ${SearchProjectionSchema.surfacesTable} sf
      WHERE instr(sf.normalized_text, ?) > 0
    ),
    proj_message_hits AS (
      SELECT * FROM proj_hits
      WHERE surface_kind != '${SearchProjectionSchema.titleKind}'
    ),
    proj_latest AS (
      SELECT * FROM (
        SELECT ph.*, ROW_NUMBER() OVER (
          PARTITION BY ph.session_id
          ORDER BY ph.message_row_id DESC, ph.candidate_priority ASC,
                   ph.anchor_ordinal ASC, ph.surface_id ASC
        ) AS match_order
        FROM proj_message_hits ph
      ) WHERE match_order = 1
    ),
    proj_titles AS (
      SELECT DISTINCT session_id FROM proj_hits
      WHERE surface_kind = '${SearchProjectionSchema.titleKind}'
    )
    SELECT s.*,
           COALESCE(s.last_user_message_at, s.created_at) AS order_at,
           CASE
             WHEN t.session_id IS NOT NULL AND lm.message_row_id IS NOT NULL
               THEN 0
             WHEN t.session_id IS NOT NULL THEN 1
             ELSE 2
           END AS match_rank,
           lm.message_row_id AS match_row_id,
           lm.surface_kind AS match_anchor_kind,
           lm.anchor_ordinal AS match_anchor_ordinal,
           lm.source_field AS match_source_field,
           CAST(NULL AS TEXT) AS match_content
    FROM sessions s
    JOIN ${SearchProjectionSchema.stateTable} p
      ON p.session_id = s.session_id AND p.complete = 1
    LEFT JOIN proj_latest lm ON lm.session_id = s.session_id
    LEFT JOIN proj_titles t ON t.session_id = s.session_id
    WHERE t.session_id IS NOT NULL OR lm.message_row_id IS NOT NULL
    ''';
}

/// Aggregate phase accounting for one or many reads.
///
/// Durations in microseconds, counts in rows. Nothing here can identify a
/// session, a term, or a field: the only values are totals.
class SearchPhaseTimings {
  int queries = 0;
  int projectionMicros = 0;
  int sessionScanMicros = 0;
  int messageReadMicros = 0;
  int reduceMicros = 0;
  int mergeMicros = 0;
  int incompleteSessions = 0;
  int messagesRead = 0;
  int candidateRows = 0;

  int get totalMicros =>
      projectionMicros +
      sessionScanMicros +
      messageReadMicros +
      reduceMicros +
      mergeMicros;

  Map<String, Object?> toJson() => {
    'queries': queries,
    'projection_ms': projectionMicros / 1000,
    'session_scan_ms': sessionScanMicros / 1000,
    'message_read_ms': messageReadMicros / 1000,
    'reduce_ms': reduceMicros / 1000,
    'merge_ms': mergeMicros / 1000,
    'total_ms': totalMicros / 1000,
    'incomplete_sessions': incompleteSessions,
    'messages_read': messagesRead,
    'candidate_rows': candidateRows,
  };
}
