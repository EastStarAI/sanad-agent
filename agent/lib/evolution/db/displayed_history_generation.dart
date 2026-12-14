import 'package:sqlite3/sqlite3.dart';

/// Reads and bumps the durable displayed-history generation of a session.
///
/// The generation moves only when persisted rows a Client can already display
/// change non-append-wise:
///
/// - a row that is not the newest displayed row is rewritten in place (a middle
///   rewrite, a healed tool pair, or any content transform that changes history
///   the user has already seen);
/// - displayed rows are deleted; or
/// - displayed rows leave the visible set as `superseded` (a soft rewind).
///
/// A visible compaction rewrite is covered by the first two rules because it
/// rewrites and drops durable rows. Pure appends never move it, including the
/// terminal stamping and rich tool-result projection of the newest row, and the
/// ephemeral provider-facing model projection never writes rows at all, so it
/// never moves it either.
///
/// It is deliberately independent of `sessions.history_revision`: that column
/// moves on every durable append and is a compaction compare-and-swap input, so
/// it cannot separate an append from a rewrite.
///
/// The value is monotonic and opaque to Clients; its only Client-visible
/// meaning is "the rows I hold were read at exactly this generation".
class DisplayedHistoryGeneration {
  const DisplayedHistoryGeneration._();

  /// The current generation, or `null` when the session row is absent.
  static int? read(Database db, String sessionId) {
    final rows = db.select(
      'SELECT displayed_history_generation FROM sessions WHERE session_id = ?',
      [sessionId],
    );
    if (rows.isEmpty) return null;
    return (rows.first['displayed_history_generation'] as num?)?.toInt() ?? 0;
  }

  /// Advances the generation after a proven non-append mutation.
  static void bump(Database db, String sessionId) {
    db.execute(
      '''
      UPDATE sessions
      SET displayed_history_generation = displayed_history_generation + 1,
          updated_at = ?
      WHERE session_id = ?
      ''',
      [DateTime.now().toUtc().toIso8601String(), sessionId],
    );
  }
}
