---
title: "252f: restart reconciliation per tool kind"
status: "in_progress"
current_gate: "G3"
remaining_estimate: "40%"
priority: "normal"
parent_plan: "../252-background-tools.md"
depends_on: "252cd"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: M
weight: 5
estimate_time: "3h"
estimate_lines: 240
estimate_rationale: "M by files; weight 5 because a wrong reconciliation could kill a live process, adopt a stale one, or deliver a duplicate result after a crash."
---

# 252f - Restart reconciliation

## Goal

After a daemon restart every background record settles honestly: process tasks are interrupted and their trees terminated, interactive waits are preserved, replay-safe calls are replayed, undelivered results are delivered once, and nothing is ever adopted.

## Locked decisions and scope

- The registry is empty on start; the durable records are the only truth.
- A `running` command task: terminate the tree from the stored fingerprint through the existing resolver, then deliver exactly one interrupted second entry.
- An `awaiting_user` task: preserve the interactive wait through the existing preservation path and keep the card; a `timeout_ms` given by the model still applies.
- A replay-safe call: replayed through the existing replay owner, never both replayed and delivered.
- A terminal but undelivered record: delivered once by message id.
- No process adoption, no reattachment, in any case.
- The reconciliation runs before the session accepts new work and is idempotent if it crashes halfway.
- `delegate_task` is not background-capable in v1, so no sub-session is promised.

## Reference map at head (repository-relative)

- `agent/lib/interfaces/runtime/session_recovery_restorer.dart:656,846` - interactive preserve, shell terminalize.
- `agent/lib/interfaces/runtime/interrupted_tool_resolver.dart:75,88` - prepare, shell only.
- `agent/lib/capabilities/tools/system/process_tree_controller.dart:12-58,111` - fingerprint and terminate.
- `agent/lib/interfaces/runtime/suspended_resume_service.dart` - card restore.
- `agent/lib/interfaces/runtime/session_stop_coordinator.dart:637-685` - interactive-wait preservation.
- `agent/lib/evolution/db/background_tool_task_repository.dart` - the record owner.

## Gates

### G1 - Startup sweep
- [x] **Red:** a running record with a fingerprint is terminated and gets one interrupted entry; a second start is a no-op.
- [x] **Implement:** the sweep.
- [x] **Green:** the recovery test.
- [x] **Commit:** `feat(252f): reconcile background records at startup`.

### G2 - Per-kind matrix
- [x] **Red:** command, waiting card, replay-safe call each land in exactly their expected outcome; no adoption is attempted.
- [x] **Implement:** the per-kind branches.
- [x] **Green:** the matrix test.
- [x] **Commit:** `feat(252f): settle every tool kind`.

### G3 - No duplicate delivery
- [ ] **Red:** a crash after append but before delivered delivers once; a delivered record is skipped.
- [ ] **Implement:** the idempotent delivery check.
- [ ] **Green:** the crash test.
- [x] **Commit:** `fix(252f): deliver undelivered results once` (reopened by review round 1).

### G4 - Verification and archive
- [ ] Analyzer and focused files through `sanad-dev test`; archive.
- [x] **Commit:** `docs(252f): archive the task` (reopened by review round 1).

## Review round 1 (card 274)

Reviewer commit kept: `c32aacce1`. Blockers 1 and 2 are repaired with new
tests; blocker 3 is a documented STOP.

- **Blocker 1 - a real entry was rewritten.** A terminal record whose entry is
already in history was handed to the delivery owner, which replaces an existing
`background:<taskId>` row when its payload differs, so the real output was lost
and a synthetic text was stored. Now `background_task_restart_reconciler.dart`
keeps the row untouched and marks the record `delivered` with that message id;
the crash test asserts the real output text survives. `_recoveredResult` also
names the cleanup outcome instead of always claiming a termination.
- **Blocker 2 - startup waited for a delivery round and a model turn.**
`deliverSettled` awaited `BackgroundResultDeliveryService.retry`, which awaits
the wake and its whole model turn, before the gateway started. The delivery and
the wake are now started without being awaited, and `agent/bin/daemon.dart`
triggers them after `gatewayManager.start()`. A test with a serializer that
never completes proves `deliverSettled` returns. A session is woken only when
its existing entry was never processed (no later assistant message) and it is
idle with no queued events.
- **Blocker 3 - STOP: a preserved background card cannot be answered after a
restart.** The answer goes through the existing suspended resume owner, which
requires an active `waiting`/`blocked` work item whose
`currently_executing_tools` contains the card
(`agent/lib/evolution/db/runtime/session_execution_state_coordinator.dart:373-382`).
A moved call was cleared from that list
(`agent/lib/engine/runtime/tool_execution_coordinator.dart:557`) and its turn is
gone, and `markAwaitingUser` deliberately releases the queue hold
(`agent/lib/engine/runtime/tool_background_registry.dart:176-186`), so the claim
fails at `agent/lib/interfaces/runtime/suspended_resume_service.dart:148-156`
and the bridge reports `already_resolved`
(`agent/lib/interfaces/runtime/platform_runtime_bridge.dart:697-704`).
Answering it needs the per-call approval owner of task 738 G4
(`docs/plans/tasks/738-timers-deadline-and-per-call-approvals.md`); creating a
waiting work item here would re-hold the queue and be a substitute owner. Not
built.

Repair commits are not made yet: this round's changes are uncommitted in the
worktree.

## Acceptance criteria

- [x] After a restart no background process survives.
- [ ] A card pending before the restart is still answerable after it - STOP: needs task 738's per-call approval owner (see Review round 1).
- [x] No result is delivered twice.
- [x] No process is adopted.
