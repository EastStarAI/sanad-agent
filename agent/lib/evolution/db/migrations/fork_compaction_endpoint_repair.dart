import 'package:logging/logging.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../../engine/compaction/compaction.dart';
import '../compaction_message_anchor_locator.dart';
import '../schema/compaction_schema.dart';
import '../schema/schema_migration_support.dart';
import '../sqlite_transaction.dart';

/// Repairs compaction endpoints cloned into children forked before the fork
/// row-id map was fixed (Task 748).
///
/// The old fork map recorded the row after each copied message, so every
/// cloned boundary could name the wrong source start, source end, tail start,
/// and tail end. A wrong tail start drops the first retained message from the
/// model projection; a wrong source end makes the next compaction skip it.
///
/// The repair never guesses. A cloned operation is matched to exactly one
/// source operation in its parent, each endpoint is resolved through the
/// child's unique `origin_message_id`, and the four mapped rows must keep the
/// boundary ordering. Anything unprovable is invalidated by setting
/// `superseded_by_turn_id`, which removes only that projection from active
/// reads and keeps the summary for diagnostics. Message rows, operations the
/// child ran itself, and clones that are already correct are never written.
///
/// Runs on every database open and is idempotent: a repaired clone maps to
/// itself and takes no write. Cost is one join over terminal operations when
/// nothing is pending, plus one prefix scan per corrected tail end.
///
/// A copy is examined at most once. `fork_copy_verified` records a copy that
/// the fork created correctly or that this repair proved sound, and a marked
/// copy is skipped by the pending select, so it is never checked again and is
/// never invalidated when its parent conversation is deleted. A wrong copy is
/// still repaired or invalidated once; the mark is written with the repair.
class ForkCompactionEndpointRepair {
  const ForkCompactionEndpointRepair._();

  static final Logger _logger = Logger('ForkCompactionEndpointRepair');

  /// Value stored in `superseded_by_turn_id` when a clone cannot be proven.
  /// Readers test that column only for null, so the marker keeps the row out
  /// of projection and lifecycle reads without pretending to be a turn.
  static const String invalidationMarker = 'fork-endpoint-repair';

  /// Value of `fork_copy_verified` for a copy that is known sound.
  static const int verifiedMarker = CompactionSchema.forkCopyVerified;

  static void apply(Database db) {
    if (!tableExists(db, 'session_compaction_operations') ||
        !columnExists(db, 'sessions', 'parent_session_id') ||
        !columnExists(db, 'messages', 'origin_message_id') ||
        !columnExists(
          db,
          'session_compaction_operations',
          'superseded_by_turn_id',
        ) ||
        !columnExists(
          db,
          'session_compaction_operations',
          'fork_copy_verified',
        )) {
      return;
    }
    if (_pendingClones(db).isEmpty) return;
    SqliteTransaction.runVoid(db, () {
      final bySession = <String, List<_ClonedOperation>>{};
      for (final clone in _pendingClones(db)) {
        bySession.putIfAbsent(clone.childSessionId, () => []).add(clone);
      }
      for (final entry in bySession.entries) {
        db.execute('SAVEPOINT fork_endpoint_repair_session');
        try {
          for (final clone in entry.value) {
            _repairClone(db, clone);
          }
          db.execute('RELEASE SAVEPOINT fork_endpoint_repair_session');
        } on FormatException {
          // One unreadable legacy row must never stop startup; roll back every
          // write for this conversation and keep its rows unchanged.
          SqliteTransaction.rollbackSavepointQuietly(
            db,
            'fork_endpoint_repair_session',
          );
          _logger.warning(
            'Skipping fork compaction endpoint repair for session '
            '${entry.key}: unreadable message row.',
          );
        }
      }
    });
  }

  /// Completed boundaries in child sessions whose operation began before the
  /// child session row existed. A session's own operation always starts after
  /// its creation, so this selects only cloned operations while excluding
  /// every operation the child ran itself.
  ///
  /// The time comparison parses both stored UTC timestamps instead of
  /// comparing their text, so a value without a fractional part cannot sort
  /// after a value from the same second that has one.
  static List<_ClonedOperation> _pendingClones(Database db) {
    // A deleted parent nulls parent_session_id; a forked child keeps its
    // lineage markers, so its clone stays visible and can be invalidated.
    final rows = db.select(
      '''
      SELECT o.compaction_id, o.session_id, o.source_start_message_id,
             o.source_end_message_id, o.tail_start_message_id,
             o.tail_end_message_id, o.started_at, o.completed_at,
             o.status, o.trigger, s.parent_session_id, s.created_at
      FROM session_compaction_operations o
      JOIN sessions s ON s.session_id = o.session_id
      WHERE (s.parent_session_id IS NOT NULL
             OR s.fork_sequence > 0
             OR s.forked_from_message_id IS NOT NULL)
        AND o.status = ?
        AND o.superseded_by_turn_id IS NULL
        AND o.fork_copy_verified = 0
        AND o.started_at IS NOT NULL
      ORDER BY s.created_at ASC, o.started_at ASC
      ''',
      [CompactionStatus.completed.wireValue],
    );
    final clones = <_ClonedOperation>[];
    for (final row in rows) {
      final startedAt = DateTime.tryParse(row['started_at'] as String);
      final createdAt = DateTime.tryParse(row['created_at'] as String);
      if (startedAt == null || createdAt == null) continue;
      if (!startedAt.isBefore(createdAt)) continue;
      clones.add(_ClonedOperation.fromRow(row));
    }
    return clones;
  }

  static void _repairClone(Database db, _ClonedOperation clone) {
    final parentSessionId = clone.parentSessionId;
    final source = parentSessionId == null
        ? null
        : _sourceOperation(db, clone, parentSessionId);
    if (parentSessionId == null ||
        source == null ||
        source['superseded_by_turn_id'] != null) {
      _invalidate(db, clone);
      return;
    }
    final sourceStart = source['source_start_message_id'] as int?;
    final sourceEnd = source['source_end_message_id'] as int?;
    final tailStart = source['tail_start_message_id'] as int?;
    final tailEnd = source['tail_end_message_id'] as int?;
    if (sourceStart == null ||
        sourceEnd == null ||
        tailStart == null ||
        tailEnd == null) {
      _invalidate(db, clone);
      return;
    }

    final mapped = <int>[];
    for (final sourceRowId in [sourceStart, sourceEnd, tailStart, tailEnd]) {
      final childRowId = _childRowId(
        db,
        parentSessionId: parentSessionId,
        childSessionId: clone.childSessionId,
        sourceRowId: sourceRowId,
      );
      if (childRowId == null) {
        _invalidate(db, clone);
        return;
      }
      mapped.add(childRowId);
    }
    final ordered =
        mapped[0] <= mapped[1] && mapped[1] < mapped[2] && mapped[2] <= mapped[3];
    if (!ordered) {
      _invalidate(db, clone);
      return;
    }
    if (clone.stores(mapped)) {
      _markVerified(db, clone);
      return;
    }

    final anchor = CompactionMessageAnchorLocator.locate(
      db,
      clone.childSessionId,
      mapped[3],
    );
    db.execute(
      '''
      UPDATE session_compaction_operations
      SET source_start_message_id = ?, source_end_message_id = ?,
          tail_start_message_id = ?, tail_end_message_id = ?,
          tail_end_anchor_fingerprint = ?, tail_end_anchor_ordinal = ?,
          fork_copy_verified = 1
      WHERE compaction_id = ?
      ''',
      [
        mapped[0],
        mapped[1],
        mapped[2],
        mapped[3],
        anchor?.fingerprint,
        anchor?.occurrence,
        clone.compactionId,
      ],
    );
  }

  /// The one operation in the parent that produced [clone], or null when the
  /// match is absent or ambiguous. Cloning copies the lifecycle identity, so
  /// started/completed time, status, and trigger still agree afterwards.
  static Row? _sourceOperation(
    Database db,
    _ClonedOperation clone,
    String parentSessionId,
  ) {
    final rows = db.select(
      '''
      SELECT * FROM session_compaction_operations
      WHERE session_id = ?
        AND started_at = ?
        AND status = ?
        AND completed_at IS ?
        AND trigger = ?
      ''',
      [
        parentSessionId,
        clone.startedAt,
        clone.status,
        clone.completedAt,
        clone.trigger,
      ],
    );
    return rows.length == 1 ? rows.single : null;
  }

  /// The child row that copied the parent row [sourceRowId], or null when the
  /// parent row or a single copy cannot be proven.
  static int? _childRowId(
    Database db, {
    required String parentSessionId,
    required String childSessionId,
    required int sourceRowId,
  }) {
    final source = db.select(
      'SELECT message_id FROM messages WHERE session_id = ? AND id = ?',
      [parentSessionId, sourceRowId],
    );
    if (source.isEmpty) return null;
    final messageId = source.single['message_id']?.toString();
    if (messageId == null || messageId.isEmpty) return null;
    final copies = db.select(
      'SELECT id FROM messages WHERE session_id = ? AND origin_message_id = ?',
      [childSessionId, messageId],
    );
    return copies.length == 1 ? copies.single['id'] as int : null;
  }

  static void _markVerified(Database db, _ClonedOperation clone) {
    db.execute(
      'UPDATE session_compaction_operations SET fork_copy_verified = ? '
      'WHERE compaction_id = ? AND fork_copy_verified = 0',
      [verifiedMarker, clone.compactionId],
    );
  }

  static void _invalidate(Database db, _ClonedOperation clone) {
    db.execute(
      'UPDATE session_compaction_operations SET superseded_by_turn_id = ? '
      'WHERE compaction_id = ? AND superseded_by_turn_id IS NULL',
      [invalidationMarker, clone.compactionId],
    );
  }
}

/// One cloned boundary read from a child session.
class _ClonedOperation {
  final String compactionId;
  final String childSessionId;
  final String? parentSessionId;
  final int? sourceStart;
  final int? sourceEnd;
  final int? tailStart;
  final int? tailEnd;
  final String startedAt;
  final String? completedAt;
  final String status;
  final String trigger;

  const _ClonedOperation({
    required this.compactionId,
    required this.childSessionId,
    required this.parentSessionId,
    required this.sourceStart,
    required this.sourceEnd,
    required this.tailStart,
    required this.tailEnd,
    required this.startedAt,
    required this.completedAt,
    required this.status,
    required this.trigger,
  });

  factory _ClonedOperation.fromRow(Row row) => _ClonedOperation(
    compactionId: row['compaction_id'] as String,
    childSessionId: row['session_id'] as String,
    parentSessionId: row['parent_session_id'] as String?,
    sourceStart: row['source_start_message_id'] as int?,
    sourceEnd: row['source_end_message_id'] as int?,
    tailStart: row['tail_start_message_id'] as int?,
    tailEnd: row['tail_end_message_id'] as int?,
    startedAt: row['started_at'] as String,
    completedAt: row['completed_at'] as String?,
    status: row['status'] as String,
    trigger: row['trigger'] as String,
  );

  /// True when the stored endpoints already are the mapped ones, so the row
  /// stays byte-identical.
  bool stores(List<int> mapped) =>
      sourceStart == mapped[0] &&
      sourceEnd == mapped[1] &&
      tailStart == mapped[2] &&
      tailEnd == mapped[3];
}
