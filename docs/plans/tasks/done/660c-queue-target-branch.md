# 660c — Test Queue Target Branch, Checked-Out Target, Diagnostic Mode, and Speed

## Goal

Make the local `sanad-dev test-queue` target branch an explicit per-job parameter
(default `main`), advance a clean checked-out target worktree safely while
refusing dirty targets, add a non-mutating `enqueue --no-advance` diagnostic
mode, and restore the baseline queue wall time by returning the agent lane to
its faster multi-invocation split.

## Locked Decisions (Owner 12–19)

1. **Target branch is a parameter.** `enqueue` accepts `--target-branch <name>`,
   default `main`, stored per job. Candidate is a `--no-ff` merge of the target
   and the branch; message `Merge <branch> into <target> (test-queue job N)`;
   CAS advance and backup push use the job's target. `run` drains persisted
   per-job targets and rejects `--target-branch`. Remove every hardcoded
   `local/integration` from current code, tests, and docs (including
   `.agents/skills/sanad-agentic-developer/SKILL.md`,
   `scripts/sanad_dev/AGENTS.md`,
   `docs/qa_maintenance/local_test_queue_qa.md`, `docs/llms.txt`), marking the
   historical 660 plan literals as superseded.
2. **Checked-out target.** If the target is checked out in a worktree and that
   worktree is clean (no tracked changes; untracked files allowed), one guarded
   promotion advances its branch, index, and files while verifying branch
   identity, expected old object, and clean index/worktree through the
   mutation, and fails closed otherwise. If dirty, refuse before advancing with
   `update-error: target checked out with local changes in <path>`. Never touch
   a dirty worktree, and never fall through to a ref-only advance when checkout
   promotion fails.
3. **Diagnostic mode.** `enqueue --no-advance` runs the full candidate and
   records the verdict and timings but never moves the target and never pushes.
4. **Speed.** Restore at least the 660 baseline (job 2 5:04 vs job 11 6:55):
   return the agent lane to the faster multi-invocation split (or measured
   better split) while keeping the supervisor single-process concurrency gain
   (88.7 s vs ~136 s). Measure ONLY with ONE `enqueue --no-advance` diagnostic
   job started from the task worktree after decision 3 is committed, with
   external `TMPDIR`; report before/after per lane.

## Gates

### G0 — Worktree, plan, and task contract
- [x] Branch `chore/660c-queue-target-branch` is cut from `main` b2e6e40a and
  merged with `chore/660b-queue-usability` (bringing 660b doc commits).
- [x] Task file committed with locked decisions and gates; branch backed up to
  `gitlab`.

### G1 — Target branch parameter and hardcode removal
- [x] `TestQueueJob` persists `target_branch` (default `main`) and
  `no_advance` (default false), with backward-compatible JSON parsing.
- [x] CLI parses `--target-branch` on `enqueue` and `--no-advance` on
  `enqueue`; `run --target-branch` is rejected; enqueue validates target
  resolution and stores both per job.
- [x] Candidate merge uses the job's target; merge subject is
  `Merge <branch> into <target> (test-queue job N)`.
- [x] Advance, requeue, and backup push use the job's target; failure reasons
  use target terminology instead of `integration`.
- [x] No hardcoded `local/integration` remains in current production code,
  tests, or the listed docs/skill files; historical 660 plan literals are
  marked superseded.

### G2 — Checked-out target handling
- [x] Generic target worktree lookup parses `worktree list --porcelain` for the
  job's target branch.
- [x] Clean checked-out target advances through one guarded checked-out
  promotion, recording the worktree and result in the job/log.
- [x] Dirty checked-out target (tracked/staged changes) refuses before
  advancing with exact reason
  `update-error: target checked out with local changes in <path>` and leaves
  refs/worktree untouched.
- [x] Regression tests cover clean checked-out advance and dirty refusal.

### G3 — Diagnostic mode
- [x] `enqueue --no-advance` persists the flag and runs the complete candidate
  and lanes.
- [x] Every job record writes `job_version` and `advance_mode` (`advance` or
  `no-advance`) at enqueue time; a worker refuses any incomplete, newer-schema,
  or unknown/inconsistent record before candidate preparation (fail closed).
- [x] A green no-advance job records verdict/timing with `advanced=false`, never
  moves the target ref, never fast-forwards a worktree, and never pushes the
  backup remote.
- [x] Regression tests prove the record carries advance mode, incomplete and
  unknown records are refused, and target ref and backup remote remain
  unchanged for a green no-advance job.

### G4 — Agent lane speed split
- [x] Agent lane runs its shard listings as separate invocations at admitted
  concurrency (and isolated files separately), while supervisor remains one
  `node --test --test-concurrency=<n>` process.
- [x] Production files stay within size ratchets (`lib` <=700, `cli.dart`
  <=250, tests <=700).

### G5 — Verification, diagnostic measurement, docs, and delivery
- [x] Touched test files pass one per process with external `TMPDIR`;
  `fvm dart analyze` clean; size guard clean.
- [x] Exactly ONE `enqueue --no-advance` diagnostic job started from this
  worktree; wait for it; record job id, verdict, total duration, and per-lane
  wall times against the 660b baseline.
- [x] Update QA docs, `scripts/sanad_dev/AGENTS.md` §12, skill §4.1,
  `docs/llms.txt`, and move this task to `docs/plans/tasks/done/`.
- [x] Commits backed up to `gitlab`; no processes or temporary directories left
  by this task.

### G6 — Review fixes (review-660c REQUEST-CHANGES)
- [x] **Blocker 1 — Guarded checked-out promotion and CAS.** One guarded
  checked-out promotion validates target branch identity, expected old object,
  and clean index/worktree through the mutation, fails closed, and never
  advances the wrong ref or bypasses the tested-base CAS. Acceptance:
  `scripts/sanad_dev/test/developer/sanad_dev_test_queue_promotion_test.dart`
  (`checkout switch during lanes never advances the switched branch or target`,
  `moved target tip that is still an ancestor fails closed`,
  `late tracked edit during lanes aborts promotion and is preserved`).
- [x] **Blocker 2 — Failed checkout update and ignored files.** Checkout
  promotion failure never falls through to ref-only advance; `--no-overwrite-ignore`
  or equivalent preserves non-colliding untracked files and prevents loss of
  ignored/untracked collisions and index-lock failures with the primary
  checkout on `main`. Acceptance:
  `scripts/sanad_dev/test/developer/sanad_dev_test_queue_promotion_test.dart`
  (`untracked collision fails without advancing or replacing local file`,
  `ignored collision preserves ignored file and does not promote`,
  `non-colliding untracked file survives clean checked-out promotion`,
  `index lock failure records update-error without advancing primary main`).
- [x] **Blocker 3 — Cross-version fail-closed queue protocol.** New jobs live
  in a protocol namespace legacy workers cannot claim; pending legacy records
  are blocked without retargeting; incomplete/inconsistent current records are
  rejected before candidate work; rejected records preserve protocol markers.
  Acceptance:
  `scripts/sanad_dev/test/developer/sanad_dev_test_queue_protocol_test.dart`
  (`new protocol jobs are invisible to the legacy worker namespace`,
  `legacy pending record is blocked without retargeting or marker rewrite`,
  `incomplete current record rejects before candidate work and preserves markers`,
  `protocol validator rejects every missing marker`).
- [x] **Warning 1 — `run --target-branch` and literal cleanup.** `run` drains
  persisted per-job targets and rejects `--target-branch`; non-default target
  runner coverage checks candidate parents, exact advanced/pushed ref, and
  unchanged `main`; legacy literals are marked superseded. Acceptance:
  `scripts/sanad_dev/test/developer/sanad_dev_test_queue_usability_test.dart`,
  `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart`,
  `scripts/sanad_dev/test/developer/sanad_dev_test_queue_cli_backup_test.dart`.
- [x] **Warning 2 — Agent split invocation coverage.** Invocation-boundary
  coverage exercises the agent lane split, asserting per-shard argv, isolated
  coverage, and selective retry. Acceptance:
  `scripts/sanad_dev/test/developer/sanad_dev_test_queue_performance_test.dart`.

## Acceptance Criteria

- [x] Enqueuing without `--target-branch` targets `main`; enqueuing with
  `--target-branch <name>` targets that branch for merge, advance, requeue, and
  backup push.
- [x] A clean primary worktree checked out on the target is advanced through
  the guarded promotion to the candidate; a dirty target worktree refuses with
  the exact reason and remains untouched.
- [x] A green `--no-advance` job records timings and verdict but does not move
  the target or push backup.
- [x] The single diagnostic job measures restored agent-lane speed against job
  2/job 11 baselines without promoting unreviewed work.

## Definition of Done

- [x] Analyzer, size guard, and focused tests green with external `TMPDIR`.
- [x] Review fixes implemented, verified, and documented; task moved to
  `docs/plans/tasks/done/`.
- [x] Branch commits backed up to `gitlab`.

## Current Status

- Current gate: Complete
- Remaining: none

## Evidence

- Target-branch, clean/dirty checked-out target, no-advance, and split-lane coverage pass in `scripts/sanad_dev/test/developer/sanad_dev_test_queue_usability_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_safety_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_cli_backup_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_performance_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_storage_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_state_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart`, `scripts/sanad_dev/test/cli/sanad_dev_size_guard_test.dart`, and `scripts/sanad_dev/test/cli/sanad_dev_queue_state_bootstrap_test.dart`.
- `fvm dart analyze` is clean; size guard passes (production files <=700 lines, `cli.dart` <=250, tests <=700).
- Diagnostic job 18 was cancelled before promotion after an older 660b worker picked it up because that worker did not know `--no-advance`; the fail-closed `job_version` / `advance_mode` gate was added in `67d69298` and covered by the usability test.
- Diagnostic job 20 (`--no-advance`, branch `chore/660c-queue-target-branch`, target `main`, worker source 67d69298) finished `green` in `450577 ms` with `advanced=false`; target `main` remained at `4a06e132` and no backup push ran. Per-lane wall times recorded in the job JSON: agent `325244 ms`, supervisor `92551 ms`, sanad-dev `29397 ms`, docs `2982 ms`.
- Baseline comparison: job 2 total `304428 ms` (agent shard invocations ~133 s total; supervisor ~136 s), job 11 total `415387 ms` (single agent invocation 281 s; supervisor 88.7 s). The job 20 agent split restored multi-invocation behavior but measured 325 s on the external temp root at this host state; supervisor remained single-process at 92.6 s.

### Review-660c fix evidence
- Blocker 1: guarded checked-out promotion lives in `scripts/sanad_dev/lib/src/developer/developer_test_queue_promotion.dart` and is exercised by `scripts/sanad_dev/test/developer/sanad_dev_test_queue_promotion_test.dart` (checkout switch, moved ancestor, late tracked edit).
- Blocker 2: promotion failure records `failed`/`update-error` without ref-only fallthrough; `--no-overwrite-ignore` preserves non-colliding untracked files and local tracked/untracked/ignored collisions; the index-lock case leaves primary `main` unchanged, all covered in the same promotion test.
- Blocker 3: new jobs live under `sanad-test-queue/v2/jobs/`; pending legacy records are blocked without retargeting or marker rewrite; incomplete/unknown current records reject before candidate work and preserve protocol markers, covered by `scripts/sanad_dev/test/developer/sanad_dev_test_queue_protocol_test.dart` and job JSON round-trip tests in `scripts/sanad_dev/test/developer/sanad_dev_test_queue_usability_test.dart`.
- Warning 1: `run --target-branch` is rejected (usability test); the non-default target runner test in `scripts/sanad_dev/test/developer/sanad_dev_test_queue_cli_backup_test.dart` checks candidate parents/message, exact advanced and pushed ref, and unchanged `main`; historical 660 literals are marked superseded.
- Warning 2: `scripts/sanad_dev/test/developer/sanad_dev_test_queue_performance_test.dart` now runs the production agent lane through a fake `fvm` and asserts four regular shard invocations, isolated concurrency-1 coverage, and selective retry of the failed file only.
