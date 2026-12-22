# Task 660 — Local Test Queue

> Superseded target-branch rule (task 660c): this historical 660 plan records the
> original fixed integration ref only as history; the current queue targets a
> per-job branch (default `main`), and these fixed-target literals are superseded.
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

### G7 — Re-check 2 blocker and hardening
- [x] Snapshot previous worker record before writing replacement; recovery uses only snapshot; missing/corrupt/pre-pgid previous record refuses with non-zero and leaves running job blocked; never reads replacement worker's pgid.
- [x] Backup push bounded timeout and non-interactive environment; timeout/failure only warns; integration test covers hung pre-receive hook and non-interactive env.

### G6 — Review 660 re-check decisions (owner/coordinator)
- [x] POSIX-only queue: refuse Windows with a clear message and document it.
- [x] Worker becomes a process-group leader and writes its pgid in `worker.json` before spawning any suite; all suites inherit that group; recovery terminates and proves gone the recorded group before marking jobs `interrupted` (missing/surviving record blocks the worker).
- [x] Worker liveness is the run lock being held, not PID existence; stale worker PID records never block a new start. Enqueue starts a detached worker only when the run lock is free.
- [x] Coverage-based promotion accepted: an explicit `--lanes` set that covers every recomputed affected lane may promote; an uncovered set is `diagnostic`/`partial-lanes` and never advances.
- [x] Chrome unverified withholds promotion for any client input (matching CI's client-web trigger); docs lane includes the remaining cheap offline release-integrity checks from `.github/workflows/ci.yml` lines 1062–1098.
- [x] Native lane exports `SANAD_SHERPA_REQUIRE_NATIVE=1`, gates on both whisper shim and sherpa payload (missing → `native-stt-runtime` unverified, withheld when native inputs changed), and with a missing `lane_inputs.txt` still plans fallback native test entries (runs or marks unverified, never silent pass).
- [x] Optional `--backup-remote <name>` on `run`/`enqueue` persists in queue state; after a green advance `git push <name> local/integration` is best-effort with failure as a result warning (`backup=failed:<remote>`) and never a job failure; no remote is a no-op. `status --brief` prints one watcher line with running job + lanes, queued count, and last verdict.
- [x] Recovery snapshot fix (re-check 2): the replacement worker snapshots the previous worker record before writing its own; recovery uses only that snapshot and refuses (non-zero, job stays `running`, no group termination) when the previous record is missing, corrupt, pre-pgid, or its group survives. Tested through `runTestQueueWorker` with a running job and no previous record plus corrupt/pre-pgid records.
- [x] Backup push hardening: bounded timeout kills a hung push and returns a warning; push uses a non-interactive environment (`GIT_TERMINAL_PROMPT=0`, non-interactive askpass, no interactive credential manager). Tested with a hung pre-receive hook and environment assertions.
- [x] First queue run environment fix: every lane step environment sets `LANG`/`LC_ALL` to `en_US.UTF-8` unless an inherited UTF-8 locale is already present, fixing the detached-worker locale failure in the docs governance Ruby step; covered by step environment tests.
- [x] Tests added/updated and run one file per process; `fvm dart analyze` clean; size guard clean; docs and task updated; local commit and `git push gitlab <branch>` backup.

## Acceptance Criteria

- [x] Given changed paths in a candidate versus `local/integration`, when lanes are auto-selected, then the same lane triggers as `scripts/ci/lane_inputs.txt` and CI classification apply.
- [x] Given a live lock holder, when another worker tries to run, then it does not run a suite; when the holder process dies, the OS releases the lock with no stale-reclaim race.
- [x] Given a branch that conflicts with `local/integration`, when the job runs, then it is rejected with reason `conflict` and no tests run.
- [x] Given green tests and an unchanged `local/integration`, then the ref advances to the candidate; given a moved ref, the branch is re-queued instead; given a failed update while unchanged, the job is `failed`/`update-error`.
- [x] Given a failed test file that passes on retry, then the result records a flake and the job can still be green; given an incomplete reporter run, the shard is `infra-failed` with no retry.
- [x] Given explicit lanes missing affected lanes, or missing native/Chrome prerequisites on relevant changes, then the job records `diagnostic` or `unverified` and never advances; a covering explicit set may promote (accepted).
- [x] Given a dead worker with a running job, recovery waits until the recorded worker group is terminated and gone; missing or surviving group records block the worker. An enqueue racing retirement never strands a queued job.
- [x] Given a configured backup remote, a green advance pushes `local/integration` best-effort with failure only as a warning; no remote is a no-op. `status --brief` returns one watcher line.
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

- Current gate: Complete (including Review 660 re-check decisions G6 and first-run locale fix)
- Remaining: none (local commit plus backup push to `gitlab` only; no GitHub access)

## 660b — Queue Usability, Storage, and Throughput Follow-Up

### Locked Decisions and Outcomes
- [x] POSIX wrapper runs `test-queue enqueue|status|log` from package source through FVM without requiring the prepared runtime; `test-queue run` still requires it.
- [x] Candidate merge commit is `Merge <branch> into local/integration (test-queue job N)`.
- [x] Integration checkout detection warns on enqueue and job logs; advance refuses with `update-error: integration branch checked out in <path>`.
- [x] Machine capacity is sampled once per job; idle admission runs independent lanes concurrently (agent and native-stt stay in one group), concurrent groups split the admitted worker budget with each secondary group taking one worker, moderate load serializes lanes at full concurrency, and high load or memory pressure keeps concurrency 1 under nice 10.
- [x] Each package lane merges shard listings into one `dart test` invocation at the admitted concurrency; isolated files remain separate at concurrency 1.
- [x] Supervisor lane runs one `node --test --test-concurrency=<n>` process and retries only failed files as flakes.
- [x] Every job gets an inherited `TMPDIR` at `<tmp-root>/job-<id>`. `--tmp-root` persists as `tmp_root` in queue config, defaults to a sibling `.sanad-test-queue-tmp/<repo-name>` directory, is refused when it resolves inside the repository or its worktrees, is removed in `finally`, and stale `job-*` directories are swept at worker start.
- [x] Before candidate preparation, one free-space probe per volume checks the queue state volume, job temp-root volume, and system temp volume. The floor defaults to 10 GiB, is configurable by config `min_free_disk_bytes` / `min_free_disk_gb` or `SANAD_DEV_TEST_QUEUE_MIN_FREE_DISK_BYTES`, and blocks the job as `done`/`blocked` with reason `low-disk` without starting lanes. No memory cap was added.
- [x] Touched test files pass one file per process with external `TMPDIR`; `fvm dart analyze` clean; size guard clean (production files <=700 lines, `cli.dart` <=250, tests <=700).

### Verification and Wall-Time Evidence
- Before: main queue job 2 (`chore/660-local-test-queue`, lanes `agent,supervisor,sanad-dev,docs`) was green in `304428 ms` (5m04s).
- After: main queue job 11 (`chore/660b-queue-usability`, same four lanes, external tmp root `/Volumes/Storage/development/.tmp-tests`, sequential lanes at concurrency 10) was green in `415387 ms` (6m55s). Agent single-invocation coverage took ~281s versus ~133s across the old four shard invocations on the faster internal temp volume; supervisor `--test-concurrency=10` took 88.7s versus ~136s sequential files. The wall-time regression is attributable to moving all test temp/kernel work to the external temp root and single-invocation agent compile/execution overhead on this host.
- Diagnostic attempts: job 8 failed from the job-temp reset race (fixed by `7da688c9`); job 9 failed a load-sensitive supervisor poll test under concurrent lanes (addressed by `fa262578` moderate-load serialization); job 11 is the final green diagnostic.
- Commits: `93762b25`, `7da688c9`, `fa262578`, `9886db87` (branch `chore/660b-queue-usability`). Backup pushed to `gitlab` branch `chore/660b-queue-usability`.
