---
title: "840: A restored answer withdraws the notification with its real kind"
status: "completed"
current_gate: "G3"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: S
weight: 2
estimate_time: "40m"
estimate_lines: 90
estimate_rationale: "S by one notification glue extraction, one kind argument, and one lookup containment; weight 2 because three request kinds and one database error need tests and the bridge sits at the size ratchet."
---

# 840 - A restored answer withdraws the notification with its real kind

## Goal

A question, permission, or secret request answered or resolved after an Agent
restart withdraws its notification with the request's real kind
(`user_question` for a question or secret, `permission_request` for a
permission), so a phone notification that matches the kind is removed. A
database error while `NotificationDispatcher.onSessionTerminal` checks whether
a request is still open logs one line and keeps the notification instead of
surfacing an unhandled error in the snapshot listener.

Card 521 finding (review 834, "After the merge", lines 1 and 2).

## Root cause (file:line)

`PlatformRuntimeBridge._emitPermissionResolution` called
`NotificationDispatcher.onAskResolved` without a kind, so the restored-answer
path (the dispatcher has no live pending ask after a restart) fell back to the
default `permission_request`. `NotificationDispatcher._withdrawSession` called
the injected SQLite open-request lookup with no guard inside the gateway
snapshot listener.

## Locked decisions and scope

- `PendingPermissionEntry.notificationKindForToolName` stays the single owner
  of the kind from a tool name (repaired for restored cancel in task 834).
- The notification glue moves out of `platform_runtime_bridge.dart` into
  `PermissionNotificationBridge`; the bridge stays under its 1000-line ratchet.
- The bridge passes the checkpoint's tool name for the restored answer path and
  the pending entry's tool name on live paths.
- A failed open-request lookup is treated as "still open": one warning line,
  the ask and its timer stay, and the stream listener does not see the error.
- No Client change: Clients already withdraw by request id and kind; only the
  Agent's withdrawal kind was wrong.
- No runtime, Test Home, or environment was started; live proof is listed for
  the live test.

## Gates

### G0 - Cause and task file
- [x] Red tests for the three restored kinds and the failing lookup written
  and observed failing before the fix.

### G1 - Agent withdrawal kind and lookup containment
- [x] `PermissionNotificationBridge` owns the bridge's ask creation and
  withdrawal, naming the withdrawal kind from the tool name.
- [x] `_emitPermissionResolution` forwards the request's tool name; the
  restored resume path passes its checkpoint tool name.
- [x] `NotificationDispatcher` keeps the ask and logs one line when the
  open-request lookup throws.

### G2 - Verification, docs and delivery
- [x] Focused Agent suites pass with recorded durations.
- [x] `fvm dart analyze` in `agent/` reports no issues.
- [x] `agent/test/guards` passes.
- [x] Owning docs updated: `agent/AGENTS.md`,
  `agent/lib/interfaces/runtime/AGENTS.md`,
  `docs/technical/communication_protocols.md` §7.5, and `docs/llms.txt`.
- [x] Task file archived to `docs/plans/tasks/done/`; local commit only.

## Acceptance Criteria
- [x] After an Agent restart, answering a question, permission, or secret
  withdraws its notification with that request's real kind.
- [x] A database error during the open-request lookup logs one line, keeps the
  notification, and never breaks the snapshot stream.
- [x] Agent analyzer, focused suites, guard suite, plan-number and done-gate
  checks pass.

## Definition of Done
- [x] Analyzer and focused tests above.
- [x] Owning documentation updated where behavior changed.
- [x] Commit in the worktree; no push, no PR.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 9.6 | 0.0 | - | route terminal-only |
| reviewer r1 [review-840-withdraw-kind] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 6.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 40m vs 16.8m wall; lines 90 vs 352; weight 2 vs -; review rounds 1
