import 'package:sqlite3/sqlite3.dart';

import '../../../core/models/message.dart';
import '../agent_state_database.dart';
import '../message_history_identity.dart';
import '../session_history_revision_repository.dart';

/// Releases persisted `root_precommitted` markers when their owning promoted
/// work item is cancelled, deleted, or dropped by cleanup.
///
/// Promotion persists root rows before their turns dispatch so later promoted
/// roots stay out of an earlier turn's provider history. Once a work item is
/// no longer non-terminal, its root is ordinary durable history: the marker is
/// cleared in place (preserving chronological row order and ids) and one
/// history-revision bump keeps cached snapshots consistent. History revision
/// bumping also makes any cached `SessionManager` snapshot miss and reload.
class PrecommittedRootRelease {
  const PrecommittedRootRelease();

  static const String _nonTerminalStatesSql =
      "('queued', 'running', 'waiting', 'blocked', 'resuming')";

  /// Whether [requestId] still has a non-terminal work item in [sessionId].
  static bool hasNonTerminalWorkItem(
    Database db,
    String sessionId,
    String? requestId,
  ) {
    final normalized = requestId?.trim();
    if (normalized == null || normalized.isEmpty) return false;
    final rows = db.select(
      '''
      SELECT 1 FROM session_work_items
      WHERE session_id = ? AND request_id = ?
        AND state IN $_nonTerminalStatesSql
      LIMIT 1
      ''',
      [sessionId, normalized],
    );
    return rows.isNotEmpty;
  }

  /// Clears the marker for each request id in [requestIds] that no longer has
  /// a non-terminal work item, inside the caller's existing [transaction].
  ///
  /// Returns true when at least one persisted row changed; a single history
  /// revision bump is applied for the whole transaction in that case.
  static bool releaseInTransaction(
    AgentStateTransaction transaction,
    String sessionId,
    Iterable<String?> requestIds,
  ) {
    final targets = <String>{
      for (final requestId in requestIds)
        if (requestId != null && requestId.trim().isNotEmpty) requestId.trim(),
    };
    if (targets.isEmpty) return false;
    var changed = false;
    for (final requestId in targets) {
      if (hasNonTerminalWorkItem(transaction.db, sessionId, requestId)) {
        continue;
      }
      final rows = transaction.db.select(
        '''
        SELECT * FROM messages
        WHERE session_id = ? AND request_id = ?
          AND COALESCE(history_status, ?) = ?
        ORDER BY id ASC
        ''',
        [
          sessionId,
          requestId,
          MessageHistoryIdentity.active,
          MessageHistoryIdentity.active,
        ],
      );
      for (final row in rows) {
        final message = MessageHistoryIdentity.fromRow(row);
        if (message.role != MessageRole.user ||
            message.metadata?['root_precommitted'] != true) {
          continue;
        }
        final cleared = message.copyWith(
          metadata: {
            ...?message.metadata,
            'root_precommitted': false,
          },
        );
        MessageHistoryIdentity.persist(
          transaction.db,
          sessionId,
          cleared,
          sqliteId: row['id'] as int,
        );
        changed = true;
      }
    }
    if (changed) {
      SessionHistoryRevisionRepository.bumpDatabase(transaction.db, sessionId);
    }
    return changed;
  }
}
