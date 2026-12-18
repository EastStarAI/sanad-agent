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
- One machine-wide execution lock per repository is an OS advisory file lock held for the worker's lifetime, so process death releases it automatically; a separate OS lock serializes short queue-state mutations. `enqueue` writes the job and starts a detached worker under the queue lock only when no live worker and no held run lock exist; worker retirement releases the run lock inside the queue lock so a racing enqueue never strands a job.
- Candidate: a merge commit of `local/integration` and the requested branch built in the dedicated worktree `.agent/worktrees/test-queue` with `git merge --no-ff --no-edit`. The existing worktree must be registered, detached, and rooted at its expected path before reset; cleanup runs before promotion and at job exit. A conflict rejects the job with reason `conflict`; the writer merges `local/integration` into its branch and re-enqueues.
- Lanes come from `scripts/ci/lane_inputs.txt` and the CI path classifier applied to the candidate's changed files versus `local/integration`; a missing manifest fails closed to every lane. Shards use `scripts/ci/list_test_shard.sh`. Tests only: no builds, packaging, or analyzers beyond lane test prerequisites (the client lane runs `fvm flutter gen-l10n` first). Supervisor lane runs `node --test test/*_test.mjs` in the skill. Docs lane runs the cheap local governance scripts CI runs, including offline release workflow/fork/security checks. Explicit `--lanes` remain diagnostic only and advance only when they cover every affected lane. Missing native STT prerequisite marks `native-stt-runtime` unverified (withheld when native inputs changed); missing Chrome or web guard marks `client-web-chrome` unverified (withheld when client web paths changed).
- Smart resources without root: before each shard, concurrency comes from current free capacity (CPU cores minus load average, free memory). An idle machine runs full concurrency; a loaded machine runs that shard at concurrency 1 under `nice 10`.
- A failed test file is retried once only after a complete JSON reporter run covering every planned suite; a pass on retry is recorded as a `flake` in the result and never hidden. An incomplete or truncated reporter run is `failed` with summary `infra-failed` and no selective retry.
- Green result advances `local/integration` to the tested candidate with a compare-and-swap (`git update-ref refs/heads/local/integration <candidate> <old>`). When the ref moved meanwhile, the branch is re-queued automatically; an unchanged ref with a failed update records `failed`/`update-error`. Red result is `failed` with failing files and a short log path.
- A job left `running` by a dead worker is recovered as `interrupted` only after its process group is proven gone or terminated; otherwise the worker refuses to run. The queue owns no pub cache; pub resolves from the existing user cache.
- Output is short: one result line per job (id, branch, lanes, verdict, duration, flakes, log path), plus `status --json` for tools.
- Out of scope: GitHub PR/merge-queue integration, builds, packaging, hosted CI changes, and running full suites inside agent turns.

## Gates

### G0 — Plan
- [x] Write this task plan in `docs/plans/tasks/660-local-test-queue.md` and commit it first.

### G1 — Queue state, lock, and lane selection
- [x] State directory under the Git common dir with per-job files, logs, and atomic FIFO id allocation.
- [x] Machine-wide run lock with atomic exclusive create, PID + start time, and stale reclaim for dead holders.
- [x] Lane classification from `scripts/ci/lane_inputs.txt` and the CI path classifier, plus shard/command planning.
- [x] Capacity-based concurrency decision (idle full concurrency, loaded concurrency 1 + `nice 10`).
- [x] Focused tests for lane selection in a temp Git repo, lock/stale reclaim, and concurrency choice.

### G2 — Candidate building and worker execution
- [x] Candidate merge worktree `.agent/worktrees/test-queue` with conflict rejection (`reason: conflict`).
- [x] Worker drain loop: one job at a time under the run lock, exiting when empty.
- [x] Lane execution for agent, client (`gen-l10n` first), supervisor, sanad-dev, docs governance, and native-stt tests; shards via `scripts/ci/list_test_shard.sh`.
- [x] Failed test file retried once and recorded as `flake` on retry pass; failed result lists failing files and log path.
- [x] Green result advances `local/integration` with CAS; a moved ref re-queues the branch.
- [x] Focused tests for conflict rejection, CAS advance, re-queue on moved ref, and flake retry in temp Git repos.

### G3 — CLI and documentation
- [x] CLI wiring for `test-queue enqueue|status|run|log` with short result lines and `status --json`.
- [x] `enqueue` starts a detached worker only when no live worker exists.
- [x] Update `scripts/sanad_dev/AGENTS.md`, add a `docs/qa_maintenance/` page, update `sanad-agentic-developer` local mode, and index in `docs/llms.txt`.

### G4 — Verification and close
- [x] Run analyzer and focused test files one per process.
- [x] Smoke-check the CLI against a temp Git repo.
- [x] Move this task file to `docs/plans/tasks/done/` and commit the final gate.

### G5 — Review 660 fixes (REQUEST-CHANGES blockers 1–8)
- [x] Replace compare-then-unlink lock with an OS advisory lock held for worker life; state mutations use a separate OS lock; add cross-process lock probes (`scripts/sanad_dev/test/support/test_queue_lock_probe.dart`).
- [x] Make enqueue + worker start atomic under the queue lock and retire under the queue lock releasing the run lock before clearing the record; race verified with `scripts/sanad_dev/test/support/test_queue_lifecycle_probe.dart`.
- [x] Require a complete JSON reporter report (`done` event plus planned suite coverage) before selective per-file retry; truncated runs are `infra-failed` without retry.
- [x] Keep explicit `--lanes` diagnostic only: promotion requires requested lanes to cover recomputed affected lanes; partial results record `diagnostic`/`partial-lanes`.
- [x] Fail closed when `lane_inputs.txt` is missing (null selects every lane); release/security changes route to docs governance with offline release/fork checks; entry lists exclude non-test tools.
- [x] Report missing native STT and Chrome prerequisites as unverified tokens and withhold promotion only when relevant changed paths require them.
- [x] Validate candidate worktree registration/detached root; clean before promotion and in `finally`; distinguish CAS `update-error` from `integration-moved` re-queue; fail closed on diff failure.
- [x] Recover interrupted `running` jobs only after terminating or proving their process groups gone; survivor leaves job running and blocks worker start.
- [x] Focused tests for each blocker split across lanes/state/runner/runner_safety test files; one file per process; analyzer and size guard clean; docs/AGENTS updated.
- [x] Non-blocking review note: the queue does not own a pub cache; it uses the existing user cache.

## Acceptance Criteria

- [x] Given changed paths in a candidate versus `local/integration`, when lanes are auto-selected, then the same lane triggers as `scripts/ci/lane_inputs.txt` and CI classification apply.
- [x] Given a live lock holder, when another worker tries to run, then it does not run a suite; when the holder process dies, the OS releases the lock with no stale-reclaim race.
- [x] Given a branch that conflicts with `local/integration`, when the job runs, then it is rejected with reason `conflict` and no tests run.
- [x] Given green tests and an unchanged `local/integration`, then the ref advances to the candidate; given a moved ref, the branch is re-queued instead; given a failed update while unchanged, the job is `failed`/`update-error`.
- [x] Given a failed test file that passes on retry, then the result records a flake and the job can still be green; given an incomplete reporter run, the shard is `infra-failed` with no retry.
- [x] Given explicit lanes missing affected lanes, or missing native/Chrome prerequisites on relevant changes, then the job records `diagnostic` or `unverified` and never advances.
- [x] Given a dead worker with a running job, recovery waits until the process group is gone; an enqueue racing retirement never strands a queued job.
- [x] Given an idle machine, shard concurrency equals CPU cores; given high load, concurrency is 1 with `nice 10`.
- [x] Automated coverage proves the above in temp Git repositories.

## Definition of Done

- [x] `fvm dart analyze` passes in `scripts/sanad_dev`.
- [x] New focused test files pass when run one file per process.
- [x] `sanad-dev` package size guard passes.
- [x] Documentation updated in the same session and indexed in `docs/llms.txt`.
- [x] Task file moved to `docs/plans/tasks/done/`.
- [x] Commits are local only; no push or GitHub access.

## Current Status

- Current gate: Complete (including Review 660 blocker fixes)
- Remaining: none (local commits only; no push or GitHub access)
