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
- [ ] Branch `chore/660c-queue-target-branch` is cut from `main` b2e6e40a and
  merged with `chore/660b-queue-usability` (bringing 660b doc commits).
- [ ] Task file committed with locked decisions and gates; branch backed up to
  `gitlab`.

### G1 — Target branch parameter and hardcode removal
- [ ] `TestQueueJob` persists `target_branch` (default `main`) and
  `no_advance` (default false), with backward-compatible JSON parsing.
- [ ] CLI parses `--target-branch` on `run`/`enqueue` and `--no-advance` on
  `enqueue`; enqueue validates target resolution and stores both per job.
- [ ] Candidate merge uses the job's target; merge subject is
  `Merge <branch> into <target> (test-queue job N)`.
- [ ] Advance, requeue, and backup push use the job's target; failure reasons
  use target terminology instead of `integration`.
- [ ] No hardcoded `local/integration` remains in production code, tests, or
  the listed docs/skill files.

### G2 — Checked-out target handling
- [ ] Generic target worktree lookup parses `worktree list --porcelain` for the
  job's target branch.
- [ ] Clean checked-out target (untracked allowed) advances and fast-forwards
  its worktree with `git -C <wt> merge --ff-only`, recording the worktree and
  fast-forward result in the job/log.
- [ ] Dirty checked-out target (tracked/staged changes) refuses before
  advancing with exact reason
  `update-error: target checked out with local changes in <path>` and leaves
  refs/worktree untouched.
- [ ] Regression tests cover clean checked-out advance and dirty refusal.

### G3 — Diagnostic mode
- [ ] `enqueue --no-advance` persists the flag and runs the complete candidate
  and lanes.
- [ ] Every job record writes `job_version` and `advance_mode` (`advance` or
  `no-advance`) at enqueue time; a worker refuses any job record whose schema is
  newer or whose recorded advance mode is unknown/inconsistent before candidate
  preparation (fail closed), so an older worker can never advance a no-advance
  job.
- [ ] A green no-advance job records verdict/timing with `advanced=false`, never
  moves the target ref, never fast-forwards a worktree, and never pushes the
  backup remote.
- [ ] Regression tests prove the record carries advance mode, unknown records are
  refused, and target ref and backup remote remain unchanged for a green
  no-advance job.

### G4 — Agent lane speed split
- [ ] Agent lane runs its shard listings as separate invocations at admitted
  concurrency (and isolated files separately), while supervisor remains one
  `node --test --test-concurrency=<n>` process.
- [ ] Production files stay within size ratchets (`lib` <=700, `cli.dart`
  <=250, tests <=700).

### G5 — Verification, diagnostic measurement, docs, and delivery
- [ ] Touched test files pass one per process with external `TMPDIR`;
  `fvm dart analyze` clean; size guard clean.
- [ ] Exactly ONE `enqueue --no-advance` diagnostic job started from this
  worktree; wait for it; record job id, verdict, total duration, and per-lane
  wall times against the 660b baseline.
- [ ] Update QA docs, `scripts/sanad_dev/AGENTS.md` §12, skill §4.1,
  `docs/llms.txt`, and move this task to `docs/plans/tasks/done/`.
- [ ] Commits backed up to `gitlab`; no processes or temporary directories left
  by this task.

## Acceptance Criteria

- [ ] Enqueuing without `--target-branch` targets `main`; enqueuing with
  `--target-branch <name>` targets that branch for merge, advance, requeue, and
  backup push.
- [ ] A clean primary worktree checked out on the target is fast-forwarded to
  the candidate after advance; a dirty target worktree refuses with the exact
  reason and remains untouched.
- [ ] A green `--no-advance` job records timings and verdict but does not move
  the target or push backup.
- [ ] The single diagnostic job measures restored agent-lane speed against job
  2/job 11 baselines without promoting unreviewed work.

## Definition of Done

- [ ] Analyzer, size guard, and focused tests green with external `TMPDIR`.
- [ ] Documentation updated and task moved to `docs/plans/tasks/done/`.
- [ ] Branch commits backed up to `gitlab`.

## Current Status

- Current gate: G0 — Worktree, plan, and task contract
- Remaining: G0–G5
