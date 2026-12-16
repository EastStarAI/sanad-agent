---
title: "Client pending-steer projection mirrors daemon authority across hydration"
status: done
current_gate: G4
remaining: ""
---

# Client pending-steer projection mirrors daemon authority across hydration

## Goal

A pending-steer row in the Client is a temporary mirror of the daemon's
authoritative pending list. Returning to a conversation whose history hydration
no longer reports a steer removes that steer's local record and view row at
once, in any lifecycle state, so a delivered steer appears exactly once as its
durable history row and never as a stale pending copy.

## Problem

Issue #621: a steer sent while the agent is working stays stuck as a duplicate
row after switching away and back. `PendingSteerProjection` keeps
`_pendingSteersBySessionId` in memory. `applyPendingSteer` stores lifecycle
updates for a non-current session without reconciling them.
`hydratePendingSteers` removes only the view row of records absent from the
snapshot **and** in state `pending`, leaves the map record intact, and never
removes a record last seen as `delivering`. Later
`reconcileCurrentPendingSteerProjections` / `moveCurrentPendingSteersToTail`
re-project the stale record from the map. A restart clears memory, which is
why restarting "fixes" it.

## Locked decisions and scope

Owner decisions (2026-12-17):

- The Client never owns pending steers independently; its pending-steer view
  mirrors the daemon's authoritative list for the session.
- Every authoritative hydration (history load / reconnect) **replaces** the
  session's local pending set: records absent from the snapshot are removed
  from the map and from the view, whatever their local state.
- A local transient row exists only between pressing send and the daemon's
  first pending-steer event.

Scope:

- `client/lib/features/conversations/domain/stores/pending_steer_projection.dart`
  and its hydration path (called from
  `client/lib/features/conversations/data/transport/conversation_history_commands.dart`).
- Keep present-record revision ordering and the stop-recovery suppression
  behavior intact.
- Do not touch composer/command steer-attachment files (another writer owns
  them).
- Multi-client and reconnect paths remain unchanged otherwise.

## Gates

### G1 — Task plan
- [x] Write this task plan in `docs/plans/tasks/621-pending-steer-hydration-authority.md`
- [x] Confirm task number 621 is free on main and in open PRs
- [x] Commit the task plan on `fix/621-stale-pending-steer`

### G2 — Red-first regression test
- [x] Add a focused test covering: pending steer in X → switch to Y → daemon
      delivers it (event while X is not current, and missed-event case) →
      return to X with a history snapshot that no longer lists it → exactly one
      user row (the durable one), no transient copy, and still one row after a
      later reconcile.
- [x] Cover a `delivering` record absent from the hydration snapshot.
- [x] Run the focused test file alone and record the red failure line.
      Red: `Expected: null / Actual: {'steer-1': PendingSteerRecord(..., PendingSteerState.delivered, ...)}` (3 tests failed).

### G3 — Authoritative hydration replacement
- [x] In `hydratePendingSteers`, remove every record absent from the incoming
      snapshot for the session from `_pendingSteersBySessionId` and remove its
      transient projection from the timeline regardless of lifecycle state.
- [x] Keep incoming snapshot records applied with existing revision ordering
      and stop-recovery suppression.
- [x] Focused test passes; run analyzer for the changed Client code.
      Evidence: `pending_steer_projection_test.dart` 4/4 passed; analyzer no issues.

### G4 — Contracts, docs, and verification
- [x] Update the owning documentation
      (`docs/technical/client_conversation_cache_schema.md` pending-input
      projection boundary) to record that hydration replaces the session's
      local pending set, and update the owning `client/AGENTS.md` conversation
      ownership law.
- [x] Verify the changed Client files stay within the file-size ratchet
      (`pending_steer_projection.dart` 391 lines) and graph maintenance is not
      applicable (no `graphify-out/graph.json` in this worktree).
- [x] Run the focused test file alone with bounded output and record the result.
      Evidence: `pending_steer_projection_test.dart` 4/4 passed; related
      `device_conversation_commands_test.dart` 75/75 and
      `device_conversation_event_handler_test.dart` 45/45 passed.

## Acceptance Criteria

- [x] Given a pending steer in conversation X, a switch to Y, a daemon delivery
      event while away, and a return to X whose history snapshot no longer
      lists the steer, then the timeline has exactly one user row for it (the
      durable one) and no transient copy.
- [x] Given a pending steer in X, a switch to Y, a missed delivery event, and a
      return to X whose history snapshot no longer lists the steer, then the
      stale record is absent from `snapshot.pendingSteers` and a later reconcile
      does not resurrect it.
- [x] Hydration removes absent records in any state (`pending`, `delivering`,
      `delivered`, `cancelled`, `recovered`) from the map and the view.
- [x] Hydration that still lists a pending/delivering steer continues to
      project it and multi-client/reconnect behavior is unchanged.

## Definition of Done

- [x] Focused test file passes; analyzer passes for touched Client code.
- [x] Task checkboxes, current gate, and remaining status are updated on each
      closed gate and committed with that gate.
- [x] Documentation updated in the same session as the code change.
- [x] No unrelated files or steer-attachment composer/command files changed.
- [x] Draft PR opened after G1 with `Closes #621` and labels `type/bug`,
      `comp/client`, `size/*`.

## Follow-ups

- None in scope. Any adjacent pending-steer projection cleanup outside the
  hydration replacement stays out of this change and becomes a follow-up.
