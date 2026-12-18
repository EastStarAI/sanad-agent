# Task 660 — Local Test Queue

Issue to be filed when GitHub access returns.

## Goal

Provide a local test queue in `sanad-dev` so full component test suites run one at a time through a single FIFO worker before a branch advances the local `local/integration` branch, acting as a local stand-in for GitHub's merge gate.

## Locked Decisions and Scope

- Command: `./scripts/sanad-dev test-queue` with:
  - `enqueue --branch <ref> [--lanes auto|<lane,...>]`
  - `status [--json]`
  - `run` (worker: drains the FIFO and exits when empty; `enqueue` starts a worker when none is alive)
  - `log <id>`
- State and logs live under `$(git rev-parse --git-common-dir)/sanad-test-queue/`, shared by every worktree and never inside `~/.sanad`.
- One machine-wide execution lock per repository, created atomically with the holder PID and start time; a dead holder is stale and reclaimed, so only one full suite runs at a time.
- Candidate: a merge commit of `local/integration` and the requested branch built in the dedicated worktree `.agent/worktrees/test-queue` with `git merge --no-ff --no-edit`. A conflict rejects the job with reason `conflict`; the writer merges `local/integration` into its branch and re-enqueues.
- Lanes come from `scripts/ci/lane_inputs.txt` and the CI path classifier applied to the candidate's changed files versus `local/integration`; shards use `scripts/ci/list_test_shard.sh`. Tests only: no builds, packaging, or analyzers beyond lane test prerequisites (the client lane runs `fvm flutter gen-l10n` first). Supervisor lane runs `node --test test/*_test.mjs` in the skill. Docs lane runs the cheap local governance scripts CI runs.
- Smart resources without root: before each shard, concurrency comes from current free capacity (CPU cores minus load average, free memory). An idle machine runs full concurrency; a loaded machine runs that shard at concurrency 1 under `nice 10`.
- A failed test file is retried once; a pass on retry is recorded as a `flake` in the result and never hidden.
- Green result advances `local/integration` to the tested candidate with a compare-and-swap (`git update-ref refs/heads/local/integration <candidate> <old>`). When the ref moved meanwhile, the branch is re-queued automatically. Red result is `failed` with failing files and a short log path.
- Output is short: one result line per job (id, branch, lanes, verdict, duration, flakes, log path), plus `status --json` for tools.
- Out of scope: GitHub PR/merge-queue integration, builds, packaging, hosted CI changes, and running full suites inside agent turns.

## Gates

### G0 — Plan
- [x] Write this task plan in `docs/plans/tasks/660-local-test-queue.md` and commit it first.

### G1 — Queue state, lock, and lane selection
- [ ] State directory under the Git common dir with per-job files, logs, and atomic FIFO id allocation.
- [ ] Machine-wide run lock with atomic exclusive create, PID + start time, and stale reclaim for dead holders.
- [ ] Lane classification from `scripts/ci/lane_inputs.txt` and the CI path classifier, plus shard/command planning.
- [ ] Capacity-based concurrency decision (idle full concurrency, loaded concurrency 1 + `nice 10`).
- [ ] Focused tests for lane selection in a temp Git repo, lock/stale reclaim, and concurrency choice.

### G2 — Candidate building and worker execution
- [ ] Candidate merge worktree `.agent/worktrees/test-queue` with conflict rejection (`reason: conflict`).
- [ ] Worker drain loop: one job at a time under the run lock, exiting when empty.
- [ ] Lane execution for agent, client (`gen-l10n` first), supervisor, sanad-dev, docs governance, and native-stt tests; shards via `scripts/ci/list_test_shard.sh`.
- [ ] Failed test file retried once and recorded as `flake` on retry pass; failed result lists failing files and log path.
- [ ] Green result advances `local/integration` with CAS; a moved ref re-queues the branch.
- [ ] Focused tests for conflict rejection, CAS advance, re-queue on moved ref, and flake retry in temp Git repos.

### G3 — CLI and documentation
- [ ] CLI wiring for `test-queue enqueue|status|run|log` with short result lines and `status --json`.
- [ ] `enqueue` starts a detached worker only when no live worker exists.
- [ ] Update `scripts/sanad_dev/AGENTS.md`, add a `docs/qa_maintenance/` page, update `sanad-agentic-developer` local mode, and index in `docs/llms.txt`.

### G4 — Verification and close
- [ ] Run analyzer and focused test files one per process.
- [ ] Smoke-check the CLI against a temp Git repo.
- [ ] Move this task file to `docs/plans/tasks/done/` and commit the final gate.

## Acceptance Criteria

- [ ] Given changed paths in a candidate versus `local/integration`, when lanes are auto-selected, then the same lane triggers as `scripts/ci/lane_inputs.txt` and CI classification apply.
- [ ] Given a live lock holder, when another worker tries to run, then it does not run a suite; given a dead holder, the lock is reclaimed.
- [ ] Given a branch that conflicts with `local/integration`, when the job runs, then it is rejected with reason `conflict` and no tests run.
- [ ] Given green tests and an unchanged `local/integration`, then the ref advances to the candidate; given a moved ref, the branch is re-queued instead.
- [ ] Given a failed test file that passes on retry, then the result records a flake and the job can still be green.
- [ ] Given an idle machine, shard concurrency equals CPU cores; given high load, concurrency is 1 with `nice 10`.
- [ ] Automated coverage proves the above in temp Git repositories.

## Definition of Done

- [ ] `fvm dart analyze` passes in `scripts/sanad_dev`.
- [ ] New focused test files pass when run one file per process.
- [ ] `sanad-dev` package size guard passes.
- [ ] Documentation updated in the same session and indexed in `docs/llms.txt`.
- [ ] Task file moved to `docs/plans/tasks/done/`.
- [ ] Commits are local only; no push or GitHub access.

## Current Status

- Current gate: G1 — Queue state, lock, and lane selection
- Remaining: G1, G2, G3, G4
