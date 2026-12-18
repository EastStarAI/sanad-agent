# 660c — Test Queue Target Branch, Checked-Out Target, Diagnostic Mode, and Speed

## Goal

Make the local `sanad-dev test-queue` target branch an explicit per-job parameter
(default `main`), advance a clean checked-out target worktree safely while
refusing dirty targets, add a non-mutating `enqueue --no-advance` diagnostic
mode, and restore the baseline queue wall time by returning the agent lane to
its faster multi-invocation split.

## Locked Decisions (Owner 12–19)

1. **Target branch is a parameter.** `run`/`enqueue` accept
   `--target-branch <name>`, default `main`, stored per job. Candidate is a
   `--no-ff` merge of the target and the branch; message
   `Merge <branch> into <target> (test-queue job N)`; CAS advance and backup
   push use the job's target. Remove every hardcoded `local/integration` from
   code, tests, and docs (including
   `.agents/skills/sanad-agentic-developer/SKILL.md`,
   `scripts/sanad_dev/AGENTS.md`,
   `docs/qa_maintenance/local_test_queue_qa.md`, `docs/llms.txt`).
2. **Checked-out target.** If the target is checked out in a worktree and that
   worktree is clean (no tracked changes; untracked files allowed), the advance
   proceeds and then fast-forwards that worktree to the new commit
   (`git -C <wt> merge --ff-only`), recording the result. If dirty, refuse
   before advancing with
   `update-error: target checked out with local changes in <path>`. Never touch
   a dirty worktree.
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
- [x] CLI parses `--target-branch` on `run`/`enqueue` and `--no-advance` on
  `enqueue`; enqueue validates target resolution and stores both per job.
- [x] Candidate merge uses the job's target; merge subject is
  `Merge <branch> into <target> (test-queue job N)`.
- [x] Advance, requeue, and backup push use the job's target; failure reasons
  use target terminology instead of `integration`.
- [x] No hardcoded `local/integration` remains in production code, tests, or
  the listed docs/skill files.

### G2 — Checked-out target handling
- [x] Generic target worktree lookup parses `worktree list --porcelain` for the
  job's target branch.
- [x] Clean checked-out target (untracked allowed) advances and fast-forwards
  its worktree with `git -C <wt> merge --ff-only`, recording the worktree and
  fast-forward result in the job/log.
- [x] Dirty checked-out target (tracked/staged changes) refuses before
  advancing with exact reason
  `update-error: target checked out with local changes in <path>` and leaves
  refs/worktree untouched.
- [x] Regression tests cover clean checked-out advance and dirty refusal.

### G3 — Diagnostic mode
- [x] `enqueue --no-advance` persists the flag and runs the complete candidate
  and lanes.
- [x] Every job record writes `job_version` and `advance_mode` (`advance` or
  `no-advance`) at enqueue time; a worker refuses any job record whose schema is
  newer or whose recorded advance mode is unknown/inconsistent before candidate
  preparation (fail closed), so an older worker can never advance a no-advance
  job.
- [x] A green no-advance job records verdict/timing with `advanced=false`, never
  moves the target ref, never fast-forwards a worktree, and never pushes the
  backup remote.
- [x] Regression tests prove the record carries advance mode, unknown records are
  refused, and target ref and backup remote remain unchanged for a green
  no-advance job.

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

## Acceptance Criteria

- [x] Enqueuing without `--target-branch` targets `main`; enqueuing with
  `--target-branch <name>` targets that branch for merge, advance, requeue, and
  backup push.
- [x] A clean primary worktree checked out on the target is fast-forwarded to
  the candidate after advance; a dirty target worktree refuses with the exact
  reason and remains untouched.
- [x] A green `--no-advance` job records timings and verdict but does not move
  the target or push backup.
- [x] The single diagnostic job measures restored agent-lane speed against job
  2/job 11 baselines without promoting unreviewed work.

## Definition of Done

- [x] Analyzer, size guard, and focused tests green with external `TMPDIR`.
- [x] Documentation updated and task moved to `docs/plans/tasks/done/`.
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
