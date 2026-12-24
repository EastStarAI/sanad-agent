import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../../core/models/message.dart';
import '../models/compaction_operation_record.dart';

/// Locates the semantic anchor of one retained-tail endpoint.
///
/// The boundary writer stores the anchor when it completes an operation, and
/// the fork endpoint repair stores it again when it corrects a cloned tail end.
/// Both callers must derive the fingerprint and occurrence from the same stored
/// rows, so the rule lives here once instead of in each caller.
abstract final class CompactionMessageAnchorLocator {
  CompactionMessageAnchorLocator._();

  /// Returns the fingerprint of [targetRowId] and its occurrence among the
  /// session rows at or before it, or null when the row is absent.
  static ({String fingerprint, int occurrence})? locate(
    Database db,
    String sessionId,
    int targetRowId,
  ) {
    final rows = db.select(
      'SELECT id, data FROM messages WHERE session_id = ? AND id <= ? ORDER BY id ASC',
      [sessionId, targetRowId],
    );
    final targetRows = rows.where((row) => row['id'] == targetRowId);
    if (targetRows.isEmpty) return null;
    final targetMessage = _decodeRow(targetRows.first);
    final targetFingerprint = CompactionMessageAnchor.fingerprint(
      targetMessage,
    );
    var occurrence = 0;
    for (final row in rows) {
      final message = _decodeRow(row);
      if (CompactionMessageAnchor.fingerprint(message) == targetFingerprint) {
        occurrence++;
      }
    }
    if (occurrence == 0) return null;
    return (fingerprint: targetFingerprint, occurrence: occurrence);
  }

  /// Decodes one stored message row, normalizing shape/decode errors to a
  /// content-free [FormatException] so callers can skip unreadable legacy rows
  /// without leaking stored JSON.
  static Message _decodeRow(Row row) {
    final data = row['data'];
    if (data is! String) {
      throw const FormatException('message row data is not a string');
    }
    final decoded = jsonDecode(data);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('message row data is not a JSON object');
    }
    try {
      return Message.fromJson(decoded);
    } on FormatException {
      rethrow;
    } on Object catch (error) {
      if (error is TypeError || error is ArgumentError) {
        throw const FormatException('message row failed schema decode');
      }
      rethrow;
    }
  }
}
