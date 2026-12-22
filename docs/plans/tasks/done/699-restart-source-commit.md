---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_time: 60m
estimate_lines: 55
estimate_rationale: "S: one optional lease field, one writer, and reporting call sites; weight 3 for the apply-baseline decision plus focused tests."
---

## Goal

After a restart that ended healthy, `sanad-dev status` and `inventory` report the commit the new Agent
process was started from. A failed restart leaves the recorded commit unchanged, and `sanad-dev apply`
still sees every change the running Client never loaded.

## Evidence and locked decision

- Only `run` writes `source_commit` today (`runtime_run.dart:295-314`). `refresh` schedules
  `restart agent`/`restart client`, and `switch` rewrites the lease with `copyWith` but never touches the
  commit, so after a restart both `status` and `inventory` keep printing the launch commit
  (`runtime_status.dart:94-98`, `runtime_inventory_rows.dart:147-150`).
- `apply` uses that same lease commit as its start commit (`runtime_apply.dart:463-465`) and inspects the
  commit range, the working tree, and the recorded fingerprints. A Client launch profile records no
  commit, and the apply baseline advances only after an apply.
- Therefore one number cannot serve both readers. If an Agent-only restart overwrote `source_commit`, a
  Client change committed after the Client launched and before the Agent restart would be in no
  inspected set on the next apply: the tree is clean, no fingerprint exists, and the range starts after
  it. The Client would keep running code it never loaded.
- **Decision (Round 1, superseded by Round 2):** keep `source_commit` as the runtime launch commit (the apply baseline) and add
  `agent_source_commit`, written only after the replacement Agent is proved healthy. `status`,
  `inventory`, and `reset` report the Agent commit when present; `apply` keeps the launch commit. This is
  the smallest correct form: one optional lease field and one writer, no new file, no second mechanism.
- Scope: the tool-origin restart handoff returns before the health probe, so it records nothing
  (health is unproved).

## Follow-ups

- `switch` restarts both components at its target sources but still leaves `source_commit` and
  `agent_source_commit` untouched; record the target HEAD and clear the Agent commit on success, and
  restore both on rollback.
- `reset`'s summary line still prints the launch commit; reuse `readReportedRuntimeSourceCommit` there.
- A tool-origin Agent restart cannot record its commit because health is only proved after this
  command returns; the supervisor journal or a later `status` has no replacement proof to write.

## Round 2 - rework of the review

Review finding: the lease read-then-write is not compare-and-swap, so a concurrent launcher write can be
lost, and `switch` rewrites its cached record. Coordinator decisions, recorded here:

- The launcher lease is never written by a restart. The `agent_source_commit` lease field and its
  writer are removed; `source_commit` keeps its launch meaning for `apply`.
- A proved-healthy restart writes one sidecar beside the lease,
  `dev/runtime-restart-source-<port>.json`, owned only by the restart command: launcher id, runtime
  nonce, commit. `status` and `inventory` report it only while both identities match the current lease;
  otherwise they report the lease's `source_commit`. A leftover file from another launcher is ignored,
  and it is removed wherever the lease is removed. No lock, no merge logic.
- The commit is read just before the restart request is sent, not after the health probe. The
  remaining window (a checkout between that read and the supervisor's spawn) is accepted and
  documented rather than closed with another lock.
- `sanadDevApplyStartCommit` is dropped; `apply` keeps its original inline start-commit choice.

Round 2 gates:

- [x] Red tests first: matching identity reports the restart commit; another launcher or a missing
      file reports the launch commit; a failed restart writes nothing; the lease file is
      byte-identical before and after a restart.
- [x] Implementation, documentation, and focused verification. 55 added production lines against a
      target of 45 (about 50 net of the replaced lines): the identity match, the fallback, and the
      lease-removal integration are the required behaviors that remain.

## Gates

### G0 - Discovery

- [x] Trace every `source_commit` reader and writer.
- [x] Record the decision and its evidence above.

### G1 - Red test

- [x] Extend `scripts/sanad_dev/test/runtime/ownership/sanad_dev_runtime_ownership_test.dart` with the
      reported-commit and restart-writer cases.
- [x] Extend `scripts/sanad_dev/test/runtime/lifecycle/sanad_dev_runtime_apply_test.dart` with the
      apply-start-commit case.
- [x] Run them and confirm they fail before the implementation.

### G2 - Implementation

- [x] Add the optional `agent_source_commit` lease field with JSON round-trip and `copyWith`.
- [x] Record it after a proved-healthy Agent restart, re-reading the lease and matching launcher
      identity.
- [x] Report it in `status` and `inventory`; keep `apply` on the launch commit.

### G3 - Verification

- [x] Focused tests for the affected files pass.
- [x] `fvm dart analyze` reports no issues.

### G4 - Delivery

- [x] Commit locally with the Sanad identity.
- [x] Merge the latest local `main`, rerun the focused tests.
- [x] Move this file to `docs/plans/tasks/done/`, index it in `docs/llms.txt`, update the owning
      technical document, and run `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.

## Acceptance Criteria

- [x] Given a lease with launch commit C1 and a healthy Agent restart at C2, `status`/`inventory`
      report C2 while the lease still records C1 as `source_commit`.
- [x] A failed or unproved restart writes nothing.
- [x] After the Agent commit is recorded, `apply`'s start commit is still C1.
- [x] A lease without a restart sidecar keeps its old behavior.

## Definition of Done

- [x] Analyzer and focused tests pass with bounded output.
- [x] Owning documentation updated in the same change.
- [x] No secrets, absolute personal paths, attribution lines, or environment dumps in the diff.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 22.1 | 5.1 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-245-restart-source-commit] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.3 | 0.0 | - | route terminal-only |
| reviewer r2 [review-245-restart-source-commit] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 1.7 | 11.7 | seat wait, rework round | route terminal-only; seat wait 1.5m; rework round 10.1m |

Estimate vs actual: time 60m vs 30.8m wall; lines 55 vs 339; weight 3 vs -; review rounds 2
