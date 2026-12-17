import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../../core/models/message.dart';
import 'agent_state_database.dart';
import 'message_history_identity.dart';

/// Typed failure for a malformed row that matched a required lookup candidate.
class SessionHistoryCorruption implements Exception {
  final String sessionId;
  final Object cause;

  const SessionHistoryCorruption(this.sessionId, this.cause);

  @override
  String toString() => 'SessionHistoryCorruption($sessionId): $cause';
}

/// Session-bounded targeted lookup owner for durable messages.
///
/// Queries never read a whole session history: they bound by session id and
/// identity columns first, then guarded legacy JSON metadata only when the
/// column value is absent (column wins). Malformed rows selected as required
/// candidates raise [SessionHistoryCorruption]; malformed unrelated rows are
/// never decoded.
class SessionMessageLookup {
  final Database _db;

  /// Number of candidate rows decoded by the most recent lookup (diagnostics
  /// and bound tests).
  int decodedRows = 0;

  SessionMessageLookup(AgentStateDatabase state) : _db = state.db;

  static const String _activeSql =
      "(history_status = 'active' OR history_status IS NULL)";

  Message? findDurableMessage({
    required String sessionId,
    required MessageRole role,
    String? requestId,
    String? runId,
  }) {
    if ((requestId == null || requestId.isEmpty) &&
        (runId == null || runId.isEmpty)) {
      return null;
    }
    final hasRequest = requestId != null && requestId.isNotEmpty;
    final hasRun = runId != null && runId.isNotEmpty;
    final columnWhere = <String>[];
    final columnArgs = <Object?>[sessionId];
    if (hasRequest) {
      columnWhere.add('request_id = ?');
      columnArgs.add(requestId);
    }
    if (hasRun) {
      columnWhere.add('run_id = ?');
      columnArgs.add(runId);
    }
    final columnRows = _db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ? AND $_activeSql
        AND (${columnWhere.join(' OR ')})
      ORDER BY id DESC
      ''',
      columnArgs,
    );
    final columnMatch = _firstMatching(columnRows, sessionId, role);
    if (columnMatch != null) return columnMatch;

    final legacyConds = <String>[];
    final legacyArgs = <Object?>[sessionId];
    if (hasRequest) {
      legacyConds.add(
        "request_id IS NULL AND CASE WHEN json_valid(data) THEN json_extract(data, '\$.metadata.request_id') END = ?",
      );
      legacyArgs.add(requestId);
    }
    if (hasRun) {
      legacyConds.add(
        "run_id IS NULL AND CASE WHEN json_valid(data) THEN json_extract(data, '\$.metadata.run_id') END = ?",
      );
      legacyArgs.add(runId);
    }
    final legacyRows = _db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ? AND $_activeSql
        AND (${legacyConds.join(' OR ')})
      ORDER BY id DESC
      ''',
      legacyArgs,
    );
    return _firstMatching(legacyRows, sessionId, role);
  }

  String? findLatestDurableTurnId(String sessionId) {
    decodedRows = 0;
    final columnRows = _db.select(
      '''
      SELECT turn_id FROM messages
      WHERE session_id = ? AND $_activeSql
        AND turn_id IS NOT NULL AND turn_id != ''
      ORDER BY id DESC LIMIT 1
      ''',
      [sessionId],
    );
    if (columnRows.isNotEmpty) {
      final value = columnRows.first['turn_id']?.toString();
      if (value != null && value.isNotEmpty) return value;
    }
    final legacyRows = _db.select(
      '''
      SELECT data FROM messages
      WHERE session_id = ? AND $_activeSql AND turn_id IS NULL
        AND json_valid(data)
        AND json_extract(data, '\$.metadata.turn_id') IS NOT NULL
        AND json_extract(data, '\$.metadata.turn_id') != ''
      ORDER BY id DESC LIMIT 1
      ''',
      [sessionId],
    );
    if (legacyRows.isEmpty) return null;
    decodedRows = 1;
    final raw = legacyRows.first['data'];
    if (raw is! String) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final metadata = decoded['metadata'];
      if (metadata is! Map) return null;
      final turnId = metadata['turn_id']?.toString();
      return turnId == null || turnId.isEmpty ? null : turnId;
    } catch (_) {
      return null;
    }
  }

  /// Newest non-tool assistant row owned by [workItemId] or [runId].
  Message? findTerminalAssistant({
    required String sessionId,
    required String workItemId,
    required String runId,
  }) {
    decodedRows = 0;
    final rows = _db.select(
      '''
      SELECT * FROM messages
      WHERE session_id = ? AND $_activeSql
        AND (
          run_id = ?
          OR (
            run_id IS NULL
            AND json_valid(data)
            AND json_extract(data, '\$.metadata.run_id') = ?
          )
          OR (
            json_valid(data)
            AND json_extract(data, '\$.metadata.terminal_work_item_id') = ?
          )
        )
      ORDER BY id DESC
      ''',
      [sessionId, runId, runId, workItemId],
    );
    for (final row in rows) {
      decodedRows++;
      final message = _decode(row, sessionId);
      if (message.role != MessageRole.assistant) continue;
      if (message.toolCalls?.isNotEmpty == true) continue;
      return message;
    }
    return null;
  }

  Message? _firstMatching(List<Row> rows, String sessionId, MessageRole role) {
    decodedRows = 0;
    for (final row in rows) {
      decodedRows++;
      final message = _decode(row, sessionId);
      if (message.role == role) return message;
    }
    return null;
  }

  Message _decode(Row row, String sessionId) {
    try {
      return MessageHistoryIdentity.fromRow(row);
    } catch (error) {
      throw SessionHistoryCorruption(sessionId, error);
    }
  }
}
