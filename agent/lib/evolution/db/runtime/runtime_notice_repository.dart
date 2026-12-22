import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import '../agent_state_database.dart';
import '../persisted_runtime_state_repository.dart';
import '../sqlite_transaction.dart';

/// Notice persistence and hydration for the
/// `session_runtime_notices` table — the durable mirror of the active
/// `RuntimeNotice` from `RuntimeRecoveryService`.
///
/// Secrets never live here: only message text, request ids, provider/model
/// route ids, and the already-redacted notice message.
class RuntimeNoticeRepository {
  final Database _db;

  RuntimeNoticeRepository(Database db) : _db = db;

  /// Inserts or replaces the active runtime notice for [sessionId].
  void upsertNotice({
    required String sessionId,
    String? requestId,
    String? runId,
    required String status,
    required String reason,
    String severity = 'warning',
    required String title,
    required String message,
    String? providerMessage,
    String? providerInstanceId,
    String? providerDisplayName,
    int? retryAfterMs,
    String? resumeAt,
    int? limitRpm,
    int? retryAttempt,
    int? retryBudget,
    String? waitKind,
    List<String> actions = const [],
    DateTime? createdAt,
  }) {
    final now = DateTime.now().toUtc().toIso8601String();
    // Joins an aggregate transaction when one is open; otherwise this is a
    // write boundary of its own with the shared bounded BEGIN retry.
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
      '''
      INSERT INTO session_runtime_notices (
        session_id, request_id, run_id, status, reason, severity,
        title, message, provider_message, provider_instance_id, provider_display_name,
        retry_after_ms, resume_at, limit_rpm, retry_attempt, retry_budget,
        wait_kind, actions, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(session_id) DO UPDATE SET
        request_id = excluded.request_id,
        run_id = excluded.run_id,
        status = excluded.status,
        reason = excluded.reason,
        severity = excluded.severity,
        title = excluded.title,
        message = excluded.message,
        provider_message = excluded.provider_message,
        provider_instance_id = excluded.provider_instance_id,
        provider_display_name = excluded.provider_display_name,
        retry_after_ms = excluded.retry_after_ms,
        resume_at = excluded.resume_at,
        limit_rpm = excluded.limit_rpm,
        retry_attempt = excluded.retry_attempt,
        retry_budget = excluded.retry_budget,
        wait_kind = excluded.wait_kind,
        actions = excluded.actions,
        updated_at = excluded.updated_at
      ''',
      [
        sessionId,
        requestId,
        runId,
        status,
        reason,
        severity,
        title,
        message,
        providerMessage,
        providerInstanceId,
        providerDisplayName,
        retryAfterMs,
        resumeAt,
        limitRpm,
        retryAttempt,
        retryBudget,
        waitKind,
        jsonEncode(actions),
        createdAt?.toUtc().toIso8601String() ?? now,
        now,
      ]);
    });
  }

  PersistedRuntimeNotice? findNotice(
    String sessionId, {
    AgentStateTransaction? transaction,
  }) {
    final rows = (transaction?.db ?? _db).select(
      'SELECT * FROM session_runtime_notices WHERE session_id = ?',
      [sessionId],
    );
    if (rows.isEmpty) return null;
    return PersistedRuntimeNotice.fromRow(rows.first);
  }

  Map<String, PersistedRuntimeNotice> findAllNotices() {
    final rows = _db.select('SELECT * FROM session_runtime_notices');
    final result = <String, PersistedRuntimeNotice>{};
    for (final row in rows) {
      final notice = PersistedRuntimeNotice.fromRow(row);
      result[notice.sessionId] = notice;
    }
    return result;
  }

  /// Deletes the active notice for [sessionId].
  void deleteNotice(String sessionId) {
    SqliteTransaction.joinOrRun(_db, () {
      _db.execute(
        'DELETE FROM session_runtime_notices WHERE session_id = ?',
        [sessionId],
      );
    });
  }
}
