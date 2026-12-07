import 'package:sqlite3/sqlite3.dart';

import '../db/message_history_identity.dart';
import 'session_search_projection.dart';

/// One session's fallback reduction, in the projection arm's column shape.
///
/// Pure with respect to the database: it reads the session's active history and
/// nothing else, so the production read path and the offline fanout prototype
/// reduce a session through the same code instead of two copies that can drift.
///
/// The reduction is the projection's own rule: the newest matching row wins, and
/// within that row the lowest candidate priority, then the lowest anchor
/// ordinal.
class SearchFallbackHit {
  final int rank;
  final int? rowId;
  final String? kind;
  final int? ordinal;
  final String? sourceField;
  final String? content;

  const SearchFallbackHit({
    required this.rank,
    this.rowId,
    this.kind,
    this.ordinal,
    this.sourceField,
    this.content,
  });
}

SearchFallbackHit? reduceSessionFallback(
  Database db,
  Map<String, Object?> session,
  String needle, {
  void Function(int count)? onMessagesRead,
}) {
  final title = SearchSurfaceDefinition.forTitle(session['title'] as String?);
  final titleMatches = title != null && title.normalizedText.contains(needle);
  final messages = db.select(
    '''
    SELECT * FROM messages
    WHERE session_id = ?
      AND (history_status = 'active' OR history_status IS NULL)
    ORDER BY id
    ''',
    [session['session_id']],
  );
  onMessagesRead?.call(messages.length);
  int? matchRowId;
  SearchSurface? matchSurface;
  for (var index = messages.length - 1; index >= 0 && matchSurface == null; index--) {
    final message = MessageHistoryIdentity.fromRow(messages[index]);
    final next = index + 1 < messages.length
        ? MessageHistoryIdentity.fromRow(messages[index + 1])
        : null;
    final surfaces = SearchSurfaceDefinition.forMessage(
      message,
      next: next == null
          ? null
          : SearchNextRow(
              role: next.role,
              steer: MessageHistoryIdentity.isSteer(next),
            ),
    );
    for (final surface in surfaces) {
      if (!surface.normalizedText.contains(needle)) continue;
      if (matchSurface == null ||
          surface.candidatePriority < matchSurface.candidatePriority ||
          (surface.candidatePriority == matchSurface.candidatePriority &&
              surface.anchorOrdinal < matchSurface.anchorOrdinal)) {
        matchSurface = surface;
        matchRowId = messages[index]['id'] as int;
      }
    }
  }
  if (!titleMatches && matchSurface == null) return null;
  return SearchFallbackHit(
    rank: titleMatches && matchSurface != null ? 0 : (titleMatches ? 1 : 2),
    rowId: matchRowId,
    kind: matchSurface?.kind,
    ordinal: matchSurface?.anchorOrdinal,
    sourceField: matchSurface?.sourceField,
    content: matchSurface?.rawText,
  );
}
