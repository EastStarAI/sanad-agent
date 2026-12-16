import 'package:sqlite3/sqlite3.dart';

import '../../../core/models/message.dart';
import '../agent_state_database.dart';
import '../message_history_identity.dart';
import '../session_history_revision_repository.dart';

/// Releases persisted `root_precommitted` markers when their owning promoted
/// work item is cancelled, deleted, or dropped by cleanup.
///
/// Promotion persists every root of one send-now batch before its turn
/// dispatches with `root_precommitted: true` and one shared batch `turn_id`;
/// the first receipt-order row (the anchor) owns the single promoted work item.
/// The shared membership rule below identifies that batch: an active user row
/// carrying the flag whose non-empty `turn_id` names the batch. Ordinary
/// history rows that merely share a committed `turn_id` (for example delivered
/// steer inputs) never carry the flag and are never collected. Legacy promoted
/// rows without a batch turn id keep singleton behavior keyed by their own
/// request id, with no data rewrite.
///
/// A batch is released as one group: while any member request id still has a
/// non-terminal work item, no member marker is cleared; once terminal, every
/// flagged row of the group is cleared in place (preserving chronological row
/// order and ids) with one history-revision bump per release pass. History
/// revision bumping also makes any cached `SessionManager` snapshot miss and
/// reload.
class PrecommittedRootRelease {
  const PrecommittedRootRelease();

  static const String _nonTerminalStatesSql =
      "('queued', 'running', 'waiting', 'blocked', 'resuming')";

  /// Whether [message] is an active promoted user root awaiting dispatch.
  static bool isPrecommittedRoot(Message message) =>
      message.role == MessageRole.user &&
      message.metadata?['root_precommitted'] == true;

  /// The shared batch discriminator for [message], or null when the row is not
  /// a flagged promoted root or carries no batch turn id (legacy singleton).
  ///
  /// Membership requires the flag, so arbitrary rows sharing a turn id are
  /// never treated as one batch.
  static String? batchTurnIdOf(Message message) {
    if (!isPrecommittedRoot(message)) return null;
    final turnId = (message.metadata?['turn_id']?.toString() ?? '').trim();
    return turnId.isEmpty ? null : turnId;
  }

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

  /// Releases every group addressed by [requestIds] inside the caller's
  /// existing [transaction].
  ///
  /// Each supplied request id resolves to the batch turn id of its flagged
  /// active root row, or to a legacy singleton group when the row has no batch
  /// turn id. A group is cleared only while none of its member request ids has
  /// a non-terminal work item, and every member marker clears together. Returns
  /// true when at least one persisted row changed; a single history revision
  /// bump is applied for the whole transaction in that case.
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

    final batchTurnIds = <String>{};
    final singletonRequestIds = <String>{};
    for (final requestId in targets) {
      for (final row in _activeRowsByRequest(
        transaction.db,
        sessionId,
        requestId,
      )) {
        final message = MessageHistoryIdentity.fromRow(row);
        if (!isPrecommittedRoot(message)) continue;
        final batchTurnId = batchTurnIdOf(message);
        if (batchTurnId == null) {
          singletonRequestIds.add(requestId);
        } else {
          batchTurnIds.add(batchTurnId);
        }
      }
    }

    var changed = false;
    for (final batchTurnId in batchTurnIds) {
      final members = <_FlaggedRow>[];
      for (final row in _activeRowsByTurnId(
        transaction.db,
        sessionId,
        batchTurnId,
      )) {
        final message = MessageHistoryIdentity.fromRow(row);
        if (batchTurnIdOf(message) != batchTurnId) continue;
        members.add(_FlaggedRow(row['id'] as int, message));
      }
      if (members.isEmpty) continue;
      if (_hasNonTerminalMember(transaction.db, sessionId, members)) continue;
      changed |= _clearMembers(transaction.db, sessionId, members);
    }
    for (final requestId in singletonRequestIds) {
      final members = <_FlaggedRow>[];
      for (final row in _activeRowsByRequest(
        transaction.db,
        sessionId,
        requestId,
      )) {
        final message = MessageHistoryIdentity.fromRow(row);
        if (batchTurnIdOf(message) != null) continue;
        members.add(_FlaggedRow(row['id'] as int, message));
      }
      if (members.isEmpty) continue;
      if (_hasNonTerminalMember(transaction.db, sessionId, members)) continue;
      changed |= _clearMembers(transaction.db, sessionId, members);
    }
    if (changed) {
      SessionHistoryRevisionRepository.bumpDatabase(transaction.db, sessionId);
    }
    return changed;
  }

  static List<Row> _activeRowsByRequest(
    Database db,
    String sessionId,
    String requestId,
  ) {
    return db.select(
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
  }

  static List<Row> _activeRowsByTurnId(
    Database db,
    String sessionId,
    String turnId,
  ) {
    return db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ? AND turn_id = ?
        AND COALESCE(history_status, ?) = ?
      ORDER BY id ASC
      ''',
      [
        sessionId,
        turnId,
        MessageHistoryIdentity.active,
        MessageHistoryIdentity.active,
      ],
    );
  }

  static bool _hasNonTerminalMember(
    Database db,
    String sessionId,
    List<_FlaggedRow> members,
  ) {
    for (final member in members) {
      final requestId = MessageHistoryIdentity.requestIdOf(member.message);
      if (requestId != null &&
          hasNonTerminalWorkItem(db, sessionId, requestId)) {
        return true;
      }
    }
    return false;
  }

  static bool _clearMembers(
    Database db,
    String sessionId,
    List<_FlaggedRow> members,
  ) {
    var changed = false;
    for (final member in members) {
      final cleared = member.message.copyWith(
        metadata: {
          ...?member.message.metadata,
          'root_precommitted': false,
        },
      );
      MessageHistoryIdentity.persist(
        db,
        sessionId,
        cleared,
        sqliteId: member.rowId,
      );
      changed = true;
    }
    return changed;
  }
}

class _FlaggedRow {
  final int rowId;
  final Message message;

  const _FlaggedRow(this.rowId, this.message);
}
