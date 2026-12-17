import '../../engine/compaction/compaction.dart';
import 'agent_state_database.dart';

/// Sole SQL owner for soft-rewind supersession of terminal compaction
/// operations (`session_compaction_operations.superseded_by_turn_id`).
///
/// The marker is separate from `completed`/`failed` so a retained operation
/// stays available for diagnostics while leaving active boundary reads,
/// lifecycle hydration, and fork cloning.
class CompactionRewindSupersessionRepository {
  final AgentStateDatabase _state;

  CompactionRewindSupersessionRepository(this._state);

  /// Marks terminal compaction operations whose retained tail ends at or after
  /// the soft-rewind target row superseded. Records stay stored for diagnostics
  /// but leave active projection, lifecycle hydration, and fork cloning.
  /// Callers own the surrounding transaction.
  int markTerminalSupersededAtOrAfterMessageRow({
    required String sessionId,
    required int targetRowId,
    required String supersededByTurnId,
  }) {
    _state.db.execute(
      '''
      UPDATE session_compaction_operations
      SET superseded_by_turn_id = ?
      WHERE session_id = ?
        AND status != ?
        AND tail_end_message_id >= ?
        AND superseded_by_turn_id IS NULL
      ''',
      [
        supersededByTurnId,
        sessionId,
        CompactionStatus.started.wireValue,
        targetRowId,
      ],
    );
    return _state.db.updatedRows;
  }
}
