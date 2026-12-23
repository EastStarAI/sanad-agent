---
title: "252f: restart reconciliation per tool kind"
status: "todo"
current_gate: "G1"
remaining_estimate: "100%"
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
- [ ] **Red:** a running record with a fingerprint is terminated and gets one interrupted entry; a second start is a no-op.
- [ ] **Implement:** the sweep.
- [ ] **Green:** the recovery test.
- [ ] **Commit:** `feat(252f): reconcile background records at startup`.

### G2 - Per-kind matrix
- [ ] **Red:** command, waiting card, replay-safe call each land in exactly their expected outcome; no adoption is attempted.
- [ ] **Implement:** the per-kind branches.
- [ ] **Green:** the matrix test.
- [ ] **Commit:** `feat(252f): settle every tool kind`.

### G3 - No duplicate delivery
- [ ] **Red:** a crash after append but before delivered delivers once; a delivered record is skipped.
- [ ] **Implement:** the idempotent delivery check.
- [ ] **Green:** the crash test.
- [ ] **Commit:** `fix(252f): deliver undelivered results once`.

### G4 - Verification and archive
- [ ] Analyzer and focused files through `sanad-dev test`; archive.
- [ ] **Commit:** `docs(252f): archive the task`.

## Acceptance criteria

- [ ] After a restart no background process survives.
- [ ] A card pending before the restart is still answerable after it.
- [ ] No result is delivered twice.
- [ ] No process is adopted.
