import 'package:sqlite3/sqlite3.dart';

import 'schema_migration_support.dart';

/// Durable run state: suspended work, queued input, runtime notices, work
/// items, pending steers, stop-recovery outcomes, execution snapshots, and the
/// route-transition audit.
///
/// `AgentStateDatabase` calls [applySuspendedCheckpoints] and later [apply] at
/// the pinned positions this module occupied before the SRP 138-11 split. The
/// two entry points exist because the Plan 29 provider tables are created
/// between them today; neither may be reordered.
class RuntimeWorkSchema {
  const RuntimeWorkSchema._();

  /// Creates `suspended_checkpoints` and adds its decision column.
  static void applySuspendedCheckpoints(Database db) {
    // ── suspended_checkpoints ─────────────────────────────────────────────
    db.execute('''
      CREATE TABLE IF NOT EXISTS suspended_checkpoints (
        checkpoint_id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        request_id TEXT NOT NULL UNIQUE,
        tool_call_id TEXT NOT NULL,
        tool_name TEXT NOT NULL,
        status TEXT NOT NULL,
        tool_arguments TEXT NOT NULL,
        permission_payload TEXT NOT NULL,
        resolved_decision TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      );
    ''');
    safeAddColumn(
      db,
      'ALTER TABLE suspended_checkpoints ADD COLUMN resolved_decision TEXT',
    );
  }

  /// Creates the persisted runtime-state, work-item, steer, and execution-state
  /// tables with their additive columns and indexes.
  static void apply(Database db) {
    // ── Persisted Runtime State (post-Plan 30) ───────────────────────────
    // Mirrors the in-memory `_suspendedEvents`, `_pendingEvents`, and active
    // `RuntimeNotice` maps of `SessionRunOrchestrator`/`RuntimeRecoveryService`
    // so that restarting the daemon restores suspended work, queued messages,
    // and the runtime notice banner across reconnects.
    db.execute('''
      CREATE TABLE IF NOT EXISTS session_suspended_runs (
        session_id TEXT PRIMARY KEY,
        request_id TEXT,
        run_id TEXT,
        message TEXT,
        event_metadata TEXT NOT NULL DEFAULT '{}',
        workspace_id TEXT,
        provider_instance_id TEXT,
        model_id TEXT,
        thinking_mode TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      );
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS session_pending_runs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        session_id TEXT NOT NULL,
        request_id TEXT,
        message TEXT,
        event_metadata TEXT NOT NULL DEFAULT '{}',
        workspace_id TEXT,
        provider_instance_id TEXT,
        model_id TEXT,
        thinking_mode TEXT,
        run_id TEXT,
        event_type TEXT NOT NULL DEFAULT 'message',
        seq INTEGER NOT NULL,
        created_at TEXT NOT NULL
      );
    ''');
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_session_pending_runs_session
      ON session_pending_runs(session_id, seq);
    ''');
    db.execute('''
      CREATE TABLE IF NOT EXISTS session_runtime_notices (
        session_id TEXT PRIMARY KEY,
        request_id TEXT,
        run_id TEXT,
        status TEXT NOT NULL,
        reason TEXT NOT NULL,
        severity TEXT NOT NULL DEFAULT 'warning',
        title TEXT NOT NULL,
        message TEXT NOT NULL,
        provider_instance_id TEXT,
        provider_display_name TEXT,
        retry_after_ms INTEGER,
        resume_at TEXT,
        limit_rpm INTEGER,
        actions TEXT NOT NULL DEFAULT '[]',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      );
    ''');
    // The attempt counters the daemon publishes as `retry_attempt` /
    // `retry_budget`. Additive and nullable: an older row has no counter, which
    // is exactly "unknown budget" and today's behaviour, so no backfill and no
    // rewrite of surviving rows.
    safeAddColumn(
      db,
      'ALTER TABLE session_runtime_notices ADD COLUMN retry_attempt INTEGER',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_runtime_notices ADD COLUMN retry_budget INTEGER',
    );
    // Issue 442: how a deadline is meant to be read. Additive and nullable, so
    // an older row is an ordinary wait and nothing is backfilled.
    safeAddColumn(
      db,
      'ALTER TABLE session_runtime_notices ADD COLUMN wait_kind TEXT',
    );
    // The card body without the English retry sentence, so a Client can write
    // that sentence in the interface language. Additive and nullable: an older
    // row keeps only `message`, which is what an old Client reads anyway.
    safeAddColumn(
      db,
      'ALTER TABLE session_runtime_notices ADD COLUMN provider_message TEXT',
    );

    // ── session_work_items (Gate C.1) ─────────────────────────────────────
    db.execute('''
      CREATE TABLE IF NOT EXISTS session_work_items (
        work_item_id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        request_id TEXT,
        sequence INTEGER NOT NULL,
        provider_instance_id TEXT,
        model_id TEXT,
        workspace_id TEXT,
        payload_json TEXT NOT NULL DEFAULT '{}',
        attempt INTEGER NOT NULL DEFAULT 0,
        state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'waiting', 'blocked', 'resuming', 'completed', 'cancelled')),
        continuation_metadata TEXT NOT NULL DEFAULT '{}',
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE,
        UNIQUE (session_id, request_id)
      );
    ''');

    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_session_work_items_seq
      ON session_work_items(session_id, sequence);
    ''');

    // Enforce at most ONE active (non-terminal) work item per session (Gate C.1)
    db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_session_active_work_item
      ON session_work_items(session_id)
      WHERE state IN ('running', 'resuming', 'waiting', 'blocked');
    ''');

    // ── Task 36: durable pending steer lifecycle ────────────────────────
    db.execute('''
      CREATE TABLE IF NOT EXISTS session_pending_steers (
        session_id TEXT NOT NULL,
        request_id TEXT NOT NULL,
        run_id TEXT NOT NULL,
        generation INTEGER NOT NULL,
        text TEXT NOT NULL,
        received_at TEXT NOT NULL,
        state TEXT NOT NULL CHECK (state IN ('pending', 'delivering', 'delivered', 'cancelled', 'recovered')),
        revision INTEGER NOT NULL CHECK (revision > 0),
        updated_at TEXT NOT NULL,
        PRIMARY KEY (session_id, request_id),
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE
      );
    ''');
    safeAddColumn(
      db,
      'ALTER TABLE session_pending_steers ADD COLUMN message_id TEXT',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_pending_steers ADD COLUMN turn_id TEXT',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_pending_steers ADD COLUMN anchor_message_id TEXT',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_pending_steers ADD COLUMN anchor_tool_call_id TEXT',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_pending_steers ADD COLUMN history_revision INTEGER',
    );
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_session_pending_steers_active
      ON session_pending_steers(session_id, state, received_at);
    ''');
    // Plan 566: additive promotion identity. Promoted rows keep state
    // 'delivered' and record how they were delivered plus the command request
    // id that promoted them; legacy rows keep delivery_mode NULL.
    safeAddColumn(
      db,
      'ALTER TABLE session_pending_steers ADD COLUMN delivery_mode TEXT',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_pending_steers ADD COLUMN send_now_request_id TEXT',
    );
    // Plan 621: ordered admitted attachment ids linked by the steer request id
    // (which is also the attachment admission id). Null/absent for text-only
    // and legacy rows.
    safeAddColumn(
      db,
      'ALTER TABLE session_pending_steers ADD COLUMN attachment_ids TEXT',
    );
    // Task 805: the request's own foreground-only marker survives until a
    // Send now promotion turns this pending steer into a fresh turn.
    safeAddColumn(
      db,
      'ALTER TABLE session_pending_steers ADD COLUMN run_command INTEGER NOT NULL DEFAULT 0',
    );
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_session_pending_steers_message
      ON session_pending_steers(session_id, message_id);
    ''');

    // Plan 566: durable idempotency receipt for atomic pending-steer send-now
    // promotion, keyed by the command request id and retained with the session.
    db.execute('''
      CREATE TABLE IF NOT EXISTS session_pending_steer_send_now_receipts (
        session_id TEXT NOT NULL,
        request_id TEXT NOT NULL,
        target_message_id TEXT NOT NULL,
        outcome TEXT NOT NULL,
        interrupted_turn_id TEXT,
        stopped_tool_call_ids TEXT NOT NULL DEFAULT '[]',
        promoted_json TEXT NOT NULL DEFAULT '[]',
        error_code TEXT,
        error_message TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (session_id, request_id),
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE
      );
    ''');

    // Stop recovery remains durable until the initiating client confirms
    // that it persisted the recovered input into its session draft.
    db.execute('''
      CREATE TABLE IF NOT EXISTS session_stop_recovery_outcomes (
        stop_request_id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        items_json TEXT NOT NULL DEFAULT '[]',
        created_at TEXT NOT NULL,
        acknowledged_at TEXT,
        recovery_reason TEXT NOT NULL DEFAULT 'user_stop',
        claim_required INTEGER NOT NULL DEFAULT 0,
        claimed_by TEXT,
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE
      );
    ''');
    safeAddColumn(
      db,
      "ALTER TABLE session_stop_recovery_outcomes ADD COLUMN recovery_reason TEXT NOT NULL DEFAULT 'user_stop'",
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_stop_recovery_outcomes ADD COLUMN claim_required INTEGER NOT NULL DEFAULT 0',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_stop_recovery_outcomes ADD COLUMN claimed_by TEXT',
    );
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_session_stop_recovery_unacknowledged
      ON session_stop_recovery_outcomes(session_id, created_at)
      WHERE acknowledged_at IS NULL;
    ''');

    // ── Task 31: authoritative session execution state ───────────────────
    db.execute('''
      CREATE TABLE IF NOT EXISTS session_execution_snapshots (
        session_id TEXT PRIMARY KEY,
        state TEXT NOT NULL CHECK (state IN ('idle', 'queued', 'running', 'waiting', 'blocked', 'resuming', 'stopping')),
        work_item_id TEXT,
        request_id TEXT,
        revision INTEGER NOT NULL CHECK (revision > 0),
        updated_at TEXT NOT NULL,
        turn_started_at TEXT,
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE
      );
    ''');
    safeAddColumn(
      db,
      'ALTER TABLE session_execution_snapshots ADD COLUMN turn_started_at TEXT',
    );
    db.execute('''
      UPDATE session_execution_snapshots
      SET turn_started_at = (
        SELECT created_at FROM session_work_items
        WHERE session_work_items.work_item_id = session_execution_snapshots.work_item_id
      )
      WHERE turn_started_at IS NULL AND work_item_id IS NOT NULL;
    ''');

    // ── Task 31: durable route transition audit ─────────────────────────
    db.execute('''
      CREATE TABLE IF NOT EXISTS session_route_transitions (
        session_id TEXT NOT NULL,
        route_revision INTEGER NOT NULL CHECK (route_revision > 0),
        event_id TEXT NOT NULL UNIQUE,
        source TEXT NOT NULL CHECK (source IN ('user', 'recovery', 'auto_failover')),
        previous_provider_instance_id TEXT,
        provider_instance_id TEXT NOT NULL,
        previous_provider_display_name TEXT,
        provider_display_name TEXT,
        model TEXT NOT NULL,
        reason TEXT,
        request_id TEXT,
        created_at TEXT NOT NULL,
        PRIMARY KEY (session_id, route_revision),
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE
      );
    ''');
    safeAddColumn(
      db,
      'ALTER TABLE session_route_transitions '
      'ADD COLUMN previous_provider_display_name TEXT',
    );
    safeAddColumn(
      db,
      'ALTER TABLE session_route_transitions '
      'ADD COLUMN provider_display_name TEXT',
    );
    // Task 78: causal history anchor for automatic-failover notices.
    safeAddColumn(
      db,
      'ALTER TABLE session_route_transitions '
      'ADD COLUMN anchor_message_id TEXT',
    );
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_session_route_transitions_created
      ON session_route_transitions(session_id, created_at);
    ''');

    // ── Plan 252ab: durable background tool tasks ───────────────────────
    // A background tool call outlives its turn, so its record belongs to the
    // session and never to the run or the work item. Additive only: no
    // existing table changes, so an older Agent opens this database as an
    // ordinary unknown-table no-op and a newer Agent creates a missing table.
    // No result column: the second entry is the message row
    // `result_message_id` names. `status` has no SQL CHECK because the
    // vocabulary is owned by `BackgroundToolTaskRepository`'s transition
    // graph; a CHECK would turn a later added state into a table rebuild.
    db.execute('''
      CREATE TABLE IF NOT EXISTS background_tool_tasks (
        task_id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        tool_call_id TEXT NOT NULL,
        tool_name TEXT NOT NULL,
        run_id TEXT NOT NULL,
        generation INTEGER NOT NULL,
        status TEXT NOT NULL,
        moved_at TEXT,
        deadline_at TEXT,
        process_fingerprint TEXT,
        result_message_id TEXT,
        cancel_reason TEXT,
        work_attribution TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL,
        FOREIGN KEY (session_id) REFERENCES sessions (session_id) ON DELETE CASCADE
      );
    ''');
    // Who stopped a cancelled task (engine cancellation-reason name), so the
    // delivery owner still knows after a restart and writes no wake for a
    // user stop.
    safeAddColumn(
      db,
      'ALTER TABLE background_tool_tasks ADD COLUMN cancel_reason TEXT',
    );
    // The originating work's attribution (JSON: origin, schedule identity,
    // notify eligibility), so settlement, wake, and restart keep the CLI or
    // schedule exclusion instead of losing it across the move.
    safeAddColumn(
      db,
      'ALTER TABLE background_tool_tasks ADD COLUMN work_attribution TEXT',
    );
    db.execute('''
      CREATE INDEX IF NOT EXISTS idx_background_tool_tasks_session
      ON background_tool_tasks(session_id, status);
    ''');
  }
}
