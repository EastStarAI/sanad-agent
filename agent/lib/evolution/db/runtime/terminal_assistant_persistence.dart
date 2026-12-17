import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../../../core/models/message.dart';
import '../agent_state_database.dart';
import '../message_history_identity.dart';
import '../session_history_revision_repository.dart';

const _uuid = Uuid();

/// Persists or stamps the durable terminal assistant row for [workItemId].
class TerminalAssistantWrite {
  final Message message;
  final bool inserted;
  final bool changed;
  final int baseRevision;
  final int committedRevision;
  final String? targetMessageId;

  const TerminalAssistantWrite({
    required this.message,
    required this.inserted,
    required this.changed,
    required this.baseRevision,
    required this.committedRevision,
    required this.targetMessageId,
  });
}

TerminalAssistantWrite persistTerminalAssistantResult(
  AgentStateTransaction transaction, {
  required String sessionId,
  required String workItemId,
  required String runId,
  required int generation,
  required Message assistantResult,
}) {
  final revisionRows = transaction.db.select(
    'SELECT history_revision FROM sessions WHERE session_id = ? LIMIT 1',
    [sessionId],
  );
  final baseRevision = revisionRows.isEmpty
      ? 0
      : (revisionRows.first['history_revision'] as num?)?.toInt() ?? 0;
  final rows = transaction.db.select(
    '''
    SELECT id, data, message_id, turn_id, history_status, input_kind,
           request_id, run_id, superseded_by_turn_id, origin_message_id
    FROM messages
    WHERE session_id = ?
      AND (history_status = 'active' OR history_status IS NULL)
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
  int? matchingMessageId;
  Message? matchingMessage;
  for (final row in rows) {
    final message = MessageHistoryIdentity.fromRow(row);
    if (message.role != MessageRole.assistant) continue;
    // A tool-carrying final assistant is never overwritten or stamped, and an
    // older assistant row is not stamped in its place: insert a new row.
    if (message.toolCalls?.isNotEmpty == true) break;
    final metadata = message.metadata;
    if (metadata?['terminal_work_item_id'] == workItemId ||
        metadata?['run_id'] == runId) {
      matchingMessageId = row['id'] as int;
      matchingMessage = message;
      break;
    }
  }

  final durableResult = (matchingMessage ?? assistantResult).copyWith(
    content: assistantResult.content,
    metadata: {
      ...?matchingMessage?.metadata,
      ...?assistantResult.metadata,
      'run_id': runId,
      'terminal_work_item_id': workItemId,
      'terminal_generation': generation,
    },
  );
  final unchanged =
      matchingMessage != null &&
      jsonEncode(_canonicalValue(matchingMessage.toJson())) ==
          jsonEncode(_canonicalValue(durableResult.toJson()));
  final persisted = unchanged
      ? matchingMessage
      : MessageHistoryIdentity.persist(
          transaction.db,
          sessionId,
          durableResult,
          sqliteId: matchingMessageId,
        );
  if (!unchanged) {
    SessionHistoryRevisionRepository.bumpDatabase(transaction.db, sessionId);
  }
  return TerminalAssistantWrite(
    message: persisted,
    inserted: matchingMessageId == null,
    changed: !unchanged,
    baseRevision: baseRevision,
    committedRevision: unchanged ? baseRevision : baseRevision + 1,
    targetMessageId: matchingMessageId == null
        ? null
        : MessageHistoryIdentity.read(persisted).messageId,
  );
}

Object? _canonicalValue(Object? value) {
  if (value is Map) {
    final entries = value.entries.toList()
      ..sort(
        (left, right) =>
            left.key.toString().compareTo(right.key.toString()),
      );
    return {
      for (final entry in entries)
        entry.key.toString(): _canonicalValue(entry.value),
    };
  }
  if (value is List) return [for (final entry in value) _canonicalValue(entry)];
  return value;
}

/// Persists one durable presentation-only failure answer row.
///
/// The row owns a fresh stable `message_id`, keeps the originating request and
/// turn identity, and separately references the originating root message id.
/// Its content is a safe typed failure text; no provider body is retained.
Message persistTurnFailureAnswer(
  AgentStateTransaction transaction, {
  required String sessionId,
  required String runId,
  required String requestId,
  required String rootMessageId,
  required String rootTurnId,
  required String errorCode,
  required String content,
  Map<String, dynamic>? metadata,
}) {
  final message = Message(
    role: MessageRole.assistant,
    content: content,
    metadata: {
      ...?metadata,
      'message_id': _uuid.v4(),
      'turn_id': rootTurnId,
      'history_status': MessageHistoryIdentity.active,
      'request_id': requestId,
      'origin_message_id': rootMessageId,
      'failure_answer': true,
      'error_code': errorCode,
      'run_id': runId,
    },
  );
  final persisted = MessageHistoryIdentity.persist(
    transaction.db,
    sessionId,
    message,
  );
  SessionHistoryRevisionRepository.bumpDatabase(transaction.db, sessionId);
  return persisted;
}

/// Reads the exact active assistant row for [workItemId]/[runId], if any.
Row? findTerminalAssistantRow(
  Database db,
  String sessionId, {
  required String workItemId,
  required String runId,
}) {
  final rows = db.select(
    '''
    SELECT * FROM messages
    WHERE session_id = ?
      AND (history_status = 'active' OR history_status IS NULL)
      AND json_extract(data, '\$.role') = 'assistant'
      AND (
        json_extract(data, '\$.metadata.terminal_work_item_id') = ?
        OR json_extract(data, '\$.metadata.run_id') = ?
      )
    ORDER BY id DESC
    LIMIT 1
    ''',
    [sessionId, workItemId, runId],
  );
  return rows.isEmpty ? null : rows.first;
}
