import 'package:sqlite3/sqlite3.dart';

import '../../core/models/message.dart';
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
    final message = decodeStoredMessage(messages[index]);
    // An undecodable stored row contributes no surface of its own, exactly as
    // the pinned statement's `json_extract` yields NULL for it. It still counts
    // as the successor of the row before it, and an unknown role can never be a
    // root user input, so the same rule keeps that predecessor non-terminal.
    if (message == null) continue;
    final next = _nextRow(messages, index);
    final surfaces = SearchSurfaceDefinition.forMessage(
      message,
      next: next,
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

/// The successor of `messages[index]` for terminality, or null at the end.
///
/// A row that cannot be decoded is opaque: it is not a root user input, so it
/// behaves like the pinned statement's NULL role and leaves its predecessor
/// non-terminal.
SearchNextRow? _nextRow(List<Row> messages, int index) {
  if (index + 1 >= messages.length) return null;
  final next = decodeStoredMessage(messages[index + 1]);
  if (next == null) {
    return const SearchNextRow(role: MessageRole.assistant, steer: false);
  }
  return SearchNextRow(
    role: next.role,
    steer: MessageHistoryIdentity.isSteer(next),
    machineOrigin: MessageHistoryIdentity.isMachineOrigin(next),
  );
}
