---
title: "Local Test Queue QA"
description: "Verification matrix for the local sanad-dev test queue: FIFO state, lock reclaim, lane selection, candidate merge conflicts, CAS advance, flakes, and capacity-based concurrency."
---

# Local Test Queue QA

The local test queue is the local stand-in for GitHub's merge gate. It runs
full component suites one at a time before a branch advances its target branch
(`main` by default). `scripts/sanad_dev/AGENTS.md` §12 owns the durable laws;
this page owns the verification evidence.

## Surfaces

- `./scripts/sanad-dev test-queue enqueue --branch <ref> [--target-branch <name>]
  [--no-advance] [--lanes auto|<lane,...>]` queues a branch, stores the target
  branch (default `main`) and diagnostic flag per job, and starts a detached
  worker when none is alive. `--no-advance` records verdict and timings without
  moving the target or pushing a backup.
- `./scripts/sanad-dev test-queue status [--json]` prints one result line per
  job (id, branch, lanes, verdict, duration, flakes, log path) or a stable JSON
  document (`schema: 1`, `state_dir`, `worker_pid`, `jobs[]` including
  `log_path`).
- `./scripts/sanad-dev test-queue run` drains the FIFO as a worker and exits
  when the queue is empty; it drains persisted per-job targets and rejects
  `--target-branch`.
- `./scripts/sanad-dev test-queue log <id>` prints the job log.
- State and logs live under `<git-common-dir>/sanad-test-queue/`, shared across
  linked worktrees and never inside `~/.sanad`.

## Verification Matrix

| Scenario | Evidence |
| --- | --- |
| Lane selection matches CI classification (agent, client, docs, sanad-dev, native-stt, `all` trigger, unmatched fallback, release-only selects docs governance); missing manifest fails closed to every lane | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| The sanad-dev lane runs the whole package suite through the sharded path: a newly added test and an unchanged non-declared file run, a deleted entry is skipped, and an empty declared list still runs the whole suite, including the separate isolated pass at concurrency 1 | `scripts/sanad_dev/test/developer/sanad_dev_test_sanad_dev_lane_selection_test.dart`, `scripts/sanad_dev/test/support/test_queue_sanad_dev_lane_probe.dart` |
| Declared test entries exclude provisioning tools; client web predicate is scoped; docs governance includes offline release/fork checks | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| Changed files come from a temp Git repository diff | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| Admission applies the reserve formula and cost table: idle 10-core/16 GiB with 12 GiB available grants four 2 GiB workers, 4 GiB after reserve grants two, and below reserve or unknown readings deny with a wait reason | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| The admission ledger is one owner-only document (0700 directory, 0600 ledger and lock): a grant writes one complete reservation (run id, group, kind, cores, memory, ticket, heartbeat) and release removes it idempotently; a run id already holding a reservation is never double-booked | `scripts/sanad_dev/test/developer/sanad_dev_test_admission_ledger_test.dart` |
| Overlapping same-process callers and concurrent distinct processes never exceed the combined core/memory budget; each process's recorded outstanding charge stays within it | `scripts/sanad_dev/test/developer/sanad_dev_test_admission_ledger_test.dart`, `scripts/sanad_dev/test/support/test_admission_ledger_probe.dart` |
| A non-head grant never consumes the head reserve, and a queue head is served as soon as the budget reaches its cost even while small runner grants arrive | `scripts/sanad_dev/test/developer/sanad_dev_test_admission_ledger_test.dart` |
| Reclaim frees a reservation only on a confirmed absent group (an ambiguous or EPERM probe keeps it), a group-less reservation only when stale and its owner is gone, and an expired pending request stops blocking | `scripts/sanad_dev/test/developer/sanad_dev_test_admission_ledger_test.dart` |
| A pending ticket carries its owner pid and process identity, drops as soon as that owner is gone or its pid is reused, and a cancelled caller releases its pending ticket | `scripts/sanad_dev/test/developer/sanad_dev_test_admission_ledger_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_runner_queue_probes_test.dart` |
| A request waiting for admission holds no slot; a finished child frees its slot and reservation within 2 s; a computing test outlives the idle timeout while an idle group is stopped with SIGTERM/SIGKILL, nonzero exit, and a final line naming test and reason | `scripts/sanad_dev/test/developer/sanad_dev_test_runner_queue_probes_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_runner_holder_probes_test.dart` |
| Run records name worktree, branch and bounded package-relative test arguments (no environment values), keep 10,000 lines with O(1) appends and read old lines, and the timing report matches branch first then worktree inside the attempts window with running/waiting/count/slowest values | `scripts/sanad_dev/test/developer/sanad_dev_test_runner_holder_probes_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_runner_test.dart`, `.agents/skills/delegate-task-supervisor/test/timing_report_test.mjs` |
| A reservation bound to a verified dedicated group keeps its charge while the group or marked work survives, and is reclaimed only when both are confirmed absent; injected live/ambiguous/throwing probes, a throwing marker scan, and a real survivor holding only the inherited marker never free it early | `scripts/sanad_dev/test/developer/sanad_dev_test_admission_group_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_admission_ledger_test.dart` |
| The dedicated group is published and verified (leader pid equals PGID, live, not the caller's group) before the reservation, the workload starts only after the start permit that follows the durable reservation, and a group reservation without a marker channel is refused | `scripts/sanad_dev/test/developer/sanad_dev_test_admission_group_test.dart` |
| A killed holder with a surviving child keeps the charge, a killed holder never releases on lock close or parent exit, a verbose workload never deadlocks the leader pipes, and `finish(timeout)` returns a kept result for a leader that never exits | `scripts/sanad_dev/test/developer/sanad_dev_test_admission_group_test.dart` |
| A malformed, unknown-version, or empty ledger file is a denial with a reason and is never rewritten, an unsafe ledger directory is a denial rather than a thrown error, and a writer killed mid-transaction leaves the old or the new complete document | `scripts/sanad_dev/test/developer/sanad_dev_test_admission_ledger_test.dart` |
| JSON reporter maps failures and requires the `done` event plus every planned suite; retry pass is a flake; persistent failure stays failing; truncated report is `infra-failed` with no selective retry | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| Shared state directory across linked worktrees, FIFO ids, `status --json`, worker record liveness | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_state_test.dart` |
| OS advisory lock: one of two simultaneous processes acquires, process death releases it, release allows reacquire | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_state_test.dart`, `scripts/sanad_dev/test/support/test_queue_lock_probe.dart` |
| `enqueue` starts the worker atomically under the queue lock; stale worker PID record never blocks start; enqueue racing retirement never strands a queued job | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_state_test.dart`, `scripts/sanad_dev/test/support/test_queue_lifecycle_probe.dart` |
| Worker liveness follows the run lock, not PID existence; worker records its process-group id before spawning suites; POSIX guard refuses Windows with a clear message | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_state_test.dart` |
| Backup remote persists in queue state; CLI parses `--backup-remote` and `status --brief`; brief line reports running lanes, queued count, and last verdict | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_state_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_cli_backup_test.dart` |
| Green advance pushes the job target branch to a configured backup remote; push failure is a result warning and never fails the job; hung push is killed at timeout; push environment is non-interactive; no remote is a no-op | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_cli_backup_test.dart` |
| Worker with a running job and missing/corrupt/pre-pgid previous worker record returns non-zero, never terminates its own group, and leaves the job running | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_state_test.dart` |
| Conflicting branch rejects with reason `conflict` and runs no tests | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart` |
| Green result advances the job target branch (default `main`) to the merge commit with compare-and-swap | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart` |
| Moved target branch re-queues the branch instead of advancing | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart` |
| Failed result records failing files and keeps the target branch | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart` |
| Auto lanes are classified from candidate changed files through the runner | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart` |
| Explicit lanes cover every affected lane may promote; missing affected lanes record `diagnostic`/`partial-lanes` and never advance | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_safety_test.dart` |
| CAS failure with unchanged target records `failed`/`update-error` without re-queueing | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_safety_test.dart` |
| Attached candidate worktree is rejected without reset; candidate cleanup removes untracked files at job exit | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_safety_test.dart` |
| Missing lane manifest falls closed to every lane; changed-file failure records `diff-failed`; native fallback entries plan tests or mark unverified | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_safety_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_cli_backup_test.dart` |
| Native prerequisite discovery requires whisper and sherpa payload; docs governance includes CI release-integrity promotion/provenance checks | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| Unverified Chrome withholds promotion for any client input and not for non-client changes; unverified native runtime withholds when native inputs change | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_safety_test.dart` |
| Interrupted job is recovered only after the recorded worker group is terminated and proven gone; surviving or missing group record blocks worker start | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_safety_test.dart` |
| Every lane step environment carries a UTF-8 locale (`LANG`/`LC_ALL` default `en_US.UTF-8`, inherited UTF-8 kept) | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| `test-queue enqueue`, `status`, and `log` need no prepared runtime or setup and run source-current; `test-queue run` still fails closed without a prepared runtime | `scripts/sanad_dev/test/cli/sanad_dev_queue_state_bootstrap_test.dart` |
| Candidate merge commit subject names the branch, job, and target; a guarded checked-out target promotion rejects checkout switches, moved ancestors, late edits, collisions, and locks without falling through to ref-only advance, while a dirty target refuses before advancing with `update-error: target checked out with local changes in <path>` and stays untouched | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_usability_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_promotion_test.dart` |
| `enqueue --target-branch` persists the target per job and `run --target-branch` is rejected; `enqueue --no-advance` runs the full candidate and records timings without moving the target or pushing backup | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_usability_test.dart` |
| Capacity is admitted once per job, idle independent lanes run concurrently, package shard listings run as separate invocations at admitted concurrency, supervisor runs one Node test process, and failed supervisor files retry as flakes | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_performance_test.dart` |
| Cross-version queue protocol: new jobs live under `v2/jobs` invisible to legacy workers; pending legacy records are blocked without retargeting or marker rewrite; incomplete current records reject before candidate work while preserving protocol markers | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_protocol_test.dart` |
| Non-default target advances and pushes only its exact ref with candidate parents, job message, and unchanged `main`; `run --target-branch` is rejected | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_cli_backup_test.dart`, `scripts/sanad_dev/test/developer/sanad_dev_test_queue_usability_test.dart` |
| Job temp root is outside the repository, rejects an inside-repository `--tmp-root`, child `TMPDIR` inherits the job directory, `finally` and worker start cleanup remove it, and low disk blocks before lanes with `blocked`/`low-disk` | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_storage_test.dart` |
| The green result is persisted before and independently of the graph refresh; a green advance refreshes only the checkout its successful fast-forward advanced (a linked target distinct from primary and candidate), while a ref-only advance, a failed landing, a diagnostic `--no-advance` job, and a requeued job rebuild nothing; under the lock the checkout is revalidated (repository, target branch, `HEAD == landed SHA`) and the complete `graphify-out/` tree is checked without following links (symlinked directory/artifacts, redirected `.graphify_root`, redirected cache entry, non-regular file, partial bootstrap destination, missing manifest all refuse with no external write), and both are rechecked after the version probe immediately before invoking; every child phase (resolver, version probe, rebuild) and the checkout/certification git calls share one deadline, use the minimal environment allowlist and an isolated HOME/TMPDIR/cache, and the rebuild child runs in a group led by the wrapper, whose pid is recorded before the tool starts; the rebuild runs from the checkout root with code-only `update .` or `extract . --code-only`, writes `built_at_commit` equal to the landed commit (or certifies a parent-stamped graph only for an empty code-only diff, refusing a non-parent stamp or a pending tracked code edit, and patching the hash on bytes so a non-ASCII graph stays valid JSON), and kills and reaps the child and its descendants on timeout; a holding process blocks the lock and a later rebuild runs after it exits; a recorded abandoned child group is terminated before its record is reused and at worker start; a failing, hung, or locked rebuild at the job level, and a wrong-version or stamp-mismatched rebuild, only log bounded safe warnings and keep `verdict=green` and `advanced=true` | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_graph_test.dart` |

## Operator Expectations

- A writer whose job is rejected with `conflict` merges the job target branch
  (default `main`) into its own branch, resolves it, and re-enqueues; the queue
  never advances a conflicted candidate.
- Lanes are tests only: the agent lane runs dart test shards, the client lane
  runs `fvm flutter gen-l10n` before its flutter test shards, the supervisor
  lane runs `node --test` in `.agents/skills/delegate-task-supervisor`, the
  `sanad-dev` lane runs the whole `scripts/sanad_dev` test suite, the docs lane
  runs the cheap governance scripts CI runs, and the native-stt lane runs its
  declared test entries.
- Flakes are visible in the result line and JSON. A retry pass flips only that
  file to a flake; it never hides the failure. An incomplete reporter run marks
  the shard `infra-failed` instead of guessing which files failed.
- Explicit `--lanes` promote only when they cover every affected lane; an
  uncovered job is `diagnostic` with reason `partial-lanes`.
- Missing prerequisites are honest, not silent: no native STT whisper shim or
  sherpa payload marks `native-stt-runtime` unverified (withheld when native
  inputs changed; the native lane exports `SANAD_STT_REQUIRE_NATIVE=1` and
  `SANAD_SHERPA_REQUIRE_NATIVE=1`), and missing Chrome or the web guard marks
  `client-web-chrome` unverified (withheld for any client input). With a
  missing `lane_inputs.txt`, the native lane still plans its fallback native
  test entries and either runs them or records unverified. Unverified tokens
  appear on the result line and in JSON.
- The queue is POSIX-only (macOS/Linux) and refuses Windows. Worker liveness is
  the OS run lock; the worker records its process-group id before spawning
  suites and every suite runs in that group. Recovery terminates and proves the
  recorded group gone before marking a job interrupted.
- `--backup-remote <name>` persists in queue state on `run`/`enqueue`; after a
  green advance the queue pushes the job target branch best-effort with a bounded
  timeout and non-interactive Git environment (`GIT_TERMINAL_PROMPT=0`,
  non-interactive askpass, no interactive credential manager). Failure or
  timeout is a `backup=failed:<remote>` warning in the result and never fails
  the job. `status --brief` prints one watcher line with running job/lanes,
  queued count, and last verdict.
- Recovery snapshots the previous worker record before the replacement worker
  writes its own and uses only that snapshot. A missing, corrupt, pre-pgid, or
  surviving previous record returns non-zero and leaves the running job blocked;
  recovery never falls back to the replacement worker's own pgid.
- A candidate worktree must be registered, detached, and rooted at its expected
  path; an attached worktree is rejected without reset. Candidate cleanup runs
  before promotion and at job exit. A CAS failure with an unchanged
  target branch is `failed`/`update-error`; only a moved ref re-queues.
- `enqueue`, `status`, and `log` only touch queue state and run from package
  source without requiring `sanad-dev setup`; `run` still requires the prepared
  runtime. New jobs live under `sanad-test-queue/v2/jobs/`, outside the legacy `jobs/` namespace, so a legacy worker scanning `jobs/` cannot claim them. Every job record carries complete protocol markers (`job_version`, `advance_mode`, `no_advance`, `target_branch`); the new worker blocks pending legacy records without retargeting or marker rewrite, and refuses incomplete, newer-schema, or unknown/inconsistent current records before candidate preparation while preserving their protocol markers on rejection. Candidates merge the job target branch with subject
  `Merge <branch> into <target> (test-queue job N)`. `--target-branch` defaults
  to `main` and is stored per job; enqueue warns when the target is checked out
  in a worktree. A clean checked-out target worktree (untracked files allowed)
  is advanced by one guarded promotion (`git merge --ff-only
  --no-overwrite-ignore` under a `reference-transaction` guard) that verifies
  the checked-out branch is still the job target at its recorded path, the
  exact base-to-candidate ref move, and a clean index/worktree through the
  mutation; a dirty target, checkout switch, moved ancestor, late tracked
  edit, collision, or lock failure refuses with `failed`/`update-error` and
  never falls through to a ref-only advance, preserving non-colliding
  untracked files and local collisions (tracked, untracked, or ignored).
  `--no-advance`
  runs the full candidate and records verdict/timings but never moves the
  target, fast-forwards a worktree, or pushes a backup.
- Capacity is sampled once before the job starts and the admission decision
  derives the worker budget from the reserve formula, the cost table and
  outstanding reservations. Independent lanes run concurrently only when more
  than one run is admitted; concurrent lanes split the budget so the first lane
  keeps the remainder after each secondary lane takes one worker, and a single
  run keeps lanes sequential. A denial is transient and never fails the job:
  the request waits with a periodic notice up to the documented maximum and
  then records `blocked`/`capacity-unavailable` without starting a suite (see
  Queue Admission Pressure QA below). Each
  package lane runs its shard listings as separate invocations at the admitted
  concurrency (with isolated files separately), and the supervisor lane uses one
  `node --test --test-concurrency=<n>` process. A lane that owns the whole
  admitted budget runs its file shards as parallel processes inside disposable
  scratch copies, dividing the worker budget across them; shared-budget lanes
  keep shard fan-out 1. The job's admission is one ledger reservation taken
  before lane work and released only after every owned lane child drained.
- Each job gets one inherited `TMPDIR` at `<tmp-root>/job-<id>` outside the
  repository; `--tmp-root` persists as `tmp_root` in queue config and defaults
  to a sibling `.sanad-test-queue-tmp/<repo-name>` directory. A tmp root inside
  the repository is refused. The job temp directory is removed in `finally`,
  stale `job-*` directories are swept at worker start, and missing space below
  the disk floor (default 10 GiB, configurable via config
  `min_free_disk_bytes` or `SANAD_DEV_TEST_QUEUE_MIN_FREE_DISK_BYTES`) blocks
  the job with verdict `blocked` and reason `low-disk` before candidate setup.
- Interrupted `running` jobs are recovered with verdict `interrupted` only after
  their process group is terminated or proven gone; otherwise the worker
  refuses to start rather than doubling a running suite. The queue owns no pub
  cache.

## Shared Test Runner QA

The shared test runner (`sanad-dev test`) covers focused per-test runs; it is
separate from the whole-branch queue worker and its state root is machine-wide
at `~/.sanad/dev/test-runner/` (resolved from the real user home, never
`SANAD_HOME` or a repository path). `scripts/sanad_dev/AGENTS.md` §12 owns the
durable laws; the runner's focused coverage is
`scripts/sanad_dev/test/developer/sanad_dev_test_runner_test.dart` and the
wrapper source-run check in `test/cli/sanad_dev_queue_state_bootstrap_test.dart`.

- Settings: `sanad-dev test --queue [on|off] [--limit N]` changes machine
  settings only while idle (exit `75` when a slot is held); bare `--queue`
  prints switch, limit, state path, and busy count. Unset settings resolve to
  queue off, and a test invocation (`sanad-dev test [--] <test args...>`)
  never changes or overrides a stored limit (runner options before `--` are
  usage errors, exit `64`).
- Package resolution: `client/` selects `fvm flutter test`; `agent/`,
  `scripts/sanad_dev/`, `scripts/workflow_guards/`, `release/contract/`, and
  `shared/*/` select `fvm dart test`. Unknown packages, Windows, or missing
  FVM exit `69` without running anything. An unwritable or invalid state root
  exits `74`.
- Slot lifecycle: with queue on, a dedicated holder process waits for ledger
  admission first while holding no slot, takes one `TestQueueOsLock` slot lock
  only when the test starts, waits for the complete test child-process tree (an
  inherited environment marker; Linux scans same-uid `/proc/<pid>/environ`
  entries where only ENOENT/ESRCH means gone and any other read failure reports
  alive with a diagnostic, while macOS uses `ps -axww -E`; a failed probe
  reports alive), and releases the slot and its reservation only after that
  tree is gone (a finished child frees both within 2 s). The same holder
  reserves one entry from the shared admission ledger
  (`~/.sanad/dev/test-admission/`) for its whole lifetime and releases it only
  after the tree-gone probe, so the invoking CLI's death never frees the
  charge; the stored limit remains the cap on concurrent holders. Pending
  tickets carry the owner pid and process identity and are dropped as soon as
  that process is gone or its pid is reused, and a caller ending normally or
  by a signal clears its ticket, so a cancelled request cannot keep the
  pending order blocked until the TTL. Every holder also takes a
  `TestQueueOsLock` for its canonical package root, so workloads sharing a
  writable build root (including a symlink alias) serialize while disjoint
  roots overlap, even with queue off. One coordination `TestQueueOsLock`
  serializes the settings read plus admission/slot setup and settings mutation
  and is never held for the test's lifetime. There is no stale-holder reclaim
  or lock-file deletion.
- Idle stop: the holder runs the workload under a group leader and monitors
  the group's output and summed CPU. A group that writes no output and uses no
  CPU for 5 minutes (diagnostic env overrides
  `SANAD_DEV_TEST_RUNNER_IDLE_TIMEOUT_MS` / `SANAD_DEV_TEST_RUNNER_IDLE_POLL_MS`)
  is stopped with SIGTERM then SIGKILL after 5 s (a remaining group member
  that ignores SIGTERM is still killed after the leader exits), exits nonzero
  (`124` fallback), frees the slot, and writes a final log line naming the
  test and the reason. The idle clock starts only once the group exists, an unreadable
  or vanished probe never proves idleness, and a long computing or writing
  test is untouched.
- Output and records: the last five lines plus one summary line naming the
  bounded log path are printed; the test exit code is preserved. Log capture
  keeps a bounded rolling tail of the final 64 KiB in a ring buffer so the
  stored log and printed lines are the true end of the output, and tail reads
  read at most the final 16 KiB; a noisy workload cannot fill the disk or make
  the CLI load the whole log. Logs
  keep a fixed retention count and prune only completed logs (any log still
  referenced by an active request or unfinished status artifact is kept).
  `runs.jsonl` creation, append, and trim are serialized under one records lock
  with run/wait timing, load and free-memory at start and end, exit, package
  kind, switch, limit, slot, worktree directory, branch, and bounded test
  arguments (package-relative, at most 200 characters, no environment values).
  Appends are O(1) through a count sidecar; the file keeps 10,000 lines by
  trimming one 1,000-line batch at the limit, and old lines stay readable.
  `timing-report.mjs` reads these records (`--runs-file`, default
  `~/.sanad/dev/test-runner/runs.jsonl`), matches branch first then canonical
  worktree inside the attempts window, and reports running ms, waiting ms,
  count, slowest ms and its test name; a run without any record still prints
  the table with the empty test row.
- Verification evidence (G1–G3): process probes at limit 1 prove killing the
  invoking CLI keeps the slot until the workload tree exits and the next caller
  (including from another worktree) is admitted afterward with no overlap; a
  limit-2 probe proves the concurrent-image cap; a lock probe holds the real
  coordination lock across admission and observes the settings process's open
  `admission.lock` handle (via `lsof`) to prove its blocked attempt before
  release, with no product-side test hook or fixed sleep, and asserts refusal
  exit `75`; nested `client/` and `agent/` wrapper smoke from a linked worktree
  proves working directory, FVM product selection, literal arguments after
  `--`, bounded output, and exit code. When `SANAD_HOME` is unset, both
  `sanad-dev test` and `sanad-dev test-queue` give each launch, including
  retries, an absent `SANAD_HOME` inside a fresh private directory under
  `TMPDIR` (without injecting `SANAD_STATE_HOME`). They remove that directory
  after the launch finishes and leave an explicit caller `SANAD_HOME` alone.
  Tests use a temporary HOME, fake FVM script, and no real test suites or
  network. The G2 ledger probes are listed
  in Runner and Queue Ledger Cutover QA below.
- Open milestone: the one-day trial (baseline, queue on at limit 2 fixed for the
  day, report, owner default decision) is run by the coordinator with the owner
  and stays open until then.

## Runner and Queue Ledger Cutover QA (T22c G2)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. This section records
the runner-side cutover evidence. Owner:
`scripts/sanad_dev/lib/src/developer/developer_test_runner_holder.dart`,
`scripts/sanad_dev/lib/src/developer/developer_test_runner_idle_guard.dart`,
`scripts/sanad_dev/lib/src/developer/developer_test_runner_process_probe.dart`,
and
`scripts/sanad_dev/lib/src/developer/developer_test_runner_state.dart`; the
focused suite is
`scripts/sanad_dev/test/developer/sanad_dev_test_runner_holder_probes_test.dart`,
`scripts/sanad_dev/test/developer/sanad_dev_test_runner_queue_probes_test.dart`,
`scripts/sanad_dev/test/developer/sanad_dev_test_runner_queue_slot_ownership_test.dart`,
and
`scripts/sanad_dev/test/developer/sanad_dev_test_runner_test.dart`.

- A subprocess holder cannot receive an in-process fake reading, so tests
  inject capacity with `SANAD_DEV_TEST_RUNNER_CAPACITY`
  (`cores,load,freeBytes,totalBytes,pressureLevel`). A malformed value is
  refused with exit `74` and no FVM call; it is never replaced by the machine
  reading. The variable is a test seam and is never set by the product.
- Budget before limit: `--limit 3` with a one-core budget starts exactly one
  workload and admits each peer only after the previous one is released.
  Limit before budget: a four-run budget with `--limit 2` starts exactly two.
- Path safety: two runs on one canonical package path, and a run through a
  symlink alias of it, never overlap; two disjoint package roots do overlap.
  This holds with the queue switch off and leaves the admission ledger
  untouched.
- Mutual visibility: a queue-held reservation keeps a runner in `waiting`
  until released, and a runner-held reservation denies an in-process queue
  request until the runner ends and is admitted afterward.
- Lifetime: killing the invoking CLI leaves both the slot and the holder's
  ledger reservation held while a detached descendant survives; the next run
  on a disjoint path is admitted only after the tree is gone.
- The off switch bypasses slots and the ledger but still takes the canonical
  path lock, and the settings interlock still refuses a change while a
  workload holds a slot (exit `75`).

## Capacity and Matched-Lane Evidence (T22c G3)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. This section records
what was measured on the 10-core/16 GiB M4 and what is still unproven.

- Host sample: 10 cores, 16 GiB, 1-minute load about 2.1 to 3.8 across samples,
  and `kern.memorystatus_vm_pressure_level = 2` (warning). `vm_stat` free plus
  inactive pages was 3.30 GiB, leaving about 0.10 GiB after the 20% reserve
  under the pre-T22d probe; the T22d macOS available figure (macOS
  Available-Memory QA) raises that reading to the kernel's level; pressure
  level 2 now holds admission to one run at a time (card 246). Focused runner probes
  inject a reading through `SANAD_DEV_TEST_RUNNER_CAPACITY` instead of
  depending on the live machine.
- Injected decision evidence, using the real reserve formula and cost table:
  at 10 cores, load 2 and 12 GiB free the CPU budget is 8 and the memory
  budget 9011 MiB; one Agent proposal is granted 1 core/1536 MiB and one
  Client proposal 4 cores/4096 MiB (tester concurrency 2). At 2 GiB free the
  memory budget is 0 and the request is denied with `memory-exhausted`. At
  pressure level 2 the same 12 GiB reading admits exactly one run, and a second
  waits with `memory-pressure-2: one run at a time` while the first holds the
  ledger. At pressure level 4 it is denied with `capacity-unavailable:
  memory-pressure-4`. The 12 GiB reading at pressure 1 is admitted without the
  one-run cap.
- Bounded synthetic foreign load: four `yes` children for 6 s (started and
  killed by this evidence run). The 1-minute load moved from 2.05 to 2.29, and
  pressure stayed at 2. The lagging average is the actual reading; this is not
  proof that four cores were occupied.
- Queue/runner overlap: the focused runner probes prove a queue-held ledger
  reservation keeps a runner `waiting` until released, and a runner-held
  reservation denies an in-process queue request until the runner ends and is
  then admitted.
- Matched full client lane: not run in this session. Local mode forbids
  enqueueing the queue job that owns the admitted lane, and the client
  checkout had no prepared dependencies. No fan-out, per-shard time,
  whole-tree peak, or sequential-versus-admitted duration is claimed, so the
  ~300 s target and the ≤330 s pass bar remain unproven. The coordinator can
  run the matched pair through the queue at this SHA and fill those fields.

## Parallel Shard Isolation and Executor QA (T22a)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. This section records
the isolation evidence behind parallel file shards and the executor seam.

- Redirection proof for the pinned Flutter 3.47.0: the build directory is a
  shared global Flutter config (`flutter config --build-dir`, read by
  `getBuildDirectory()`), `flutter test` hardcodes `build/unit_test_assets`,
  native assets are written under that build output, and `.dart_tool` is fixed
  at the package root. No per-invocation setting redirects all shard-writable
  outputs without changing shared Flutter config or cache, so shard isolation
  uses an APFS copy-on-write snapshot of the exact inputs instead.
- Scratch ownership is established before mutation: `TestShardScratch`
  allocates an exclusive private `mkdtemp` root under a canonicalized base
  that is refused when it is inside the source checkout or any Git worktree.
  The marker records a random nonce, and cleanup requires that nonce at the
  recorded canonical path, so a pre-existing or substituted directory is
  never adopted or removed. `scripts/sanad_dev/test/developer/sanad_dev_test_shard_scratch_test.dart`
  proves a foreign forged-marker directory survives both a failed preparation
  and a disposal, a replaced root is refused, absolute/parent/duplicate/nested
  inputs are rejected, and a Git source copies only its tracked inventory.
- Candidate inventory and limits: when the source is a Git work tree the
  inventory is `git ls-files` below each named directory (an explicitly named
  file is always copied), so untracked runtime state, secrets and stale builds
  are filtered before the first write; otherwise a walk skips the excluded
  names. An unreadable inventory of a known work tree fails closed instead of
  falling back to the walk. An excluded entry marks its parent partially
  included, so such a subtree is copied child by child and the excluded bytes
  can never ride a whole-subtree clone past the inventory or the byte limit.
  Logical bytes are checked against `defaultMaxBytes` (4 GiB) and the scratch
  volume's free space before copying.
- Source containment: a named input is rejected when any ancestor below the
  source root is a symlink, because an intermediate link would import
  out-of-source files as ordinary scratch files before the post-copy check
  could see them. Every copied link is judged by its real resolution in the
  copied tree (not a lexical normalization) and fails closed when that
  resolution cannot be read.
- Copy-on-write is measured, not assumed: macOS `cp -c` can silently fall back
  to `copyfile(2)`, so after the copies an 8 MB sentinel is written into the
  root, cloned through the same command and removed again; `usedCopyOnWrite`
  is true only when every copy used the clone command and the sentinel clone
  left the volume's free space essentially unchanged. A runner that really
  copies reports false. On Linux `--reflink=always` fails instead of copying,
  so a success there is clone evidence without a probe. The fallback test runs
  a real copy and proves content plus independence from the source.
- Real two-subset client smoke, rerun with the tracked inventory, the measured
  clone proof and the owned-group drain: two disjoint client subsets (two files
  each), `--no-pub --concurrency 2`, each in its own scratch root on the
  10-core/16 GiB M4 with other agent sessions active: both exited 0 with
  complete JSON reports and no native-assets error, `copyOnWrite: true` and
  `drainProven: true`. Setup per root was 3.9 s (scratch copy 0.69 s plus `pub
  get` and `gen-l10n`), the copied inputs were 26.5 MB logical per root, and
  the two concurrent subsets took 50.6 s wall in total (320 MB allocated with
  both built roots live). Cleanup removed both owned roots with no leftovers.
- Cleanup after descendants drain: `scripts/sanad_dev/test/support/t22a_scratch_smoke.dart`
  records each command's process-group ownership before it waits for the exit
  status, keeps a failed command status separate from an unknown drain, and
  disposes a shard's scratch only after the group is proven gone (`ps` reports
  no member; a nonzero probe alone is never absence). When the drain cannot be
  proven the smoke fails and preserves the root for recovery instead of
  deleting under a live descendant. Its bounded `--fixture` mode starts a
  parent that exits immediately while a stream-closed descendant writes one
  second later (`descendantFinishedBeforeDispose: true`, `cleanupSucceeded:
  true`, no leftover); `--fixture-failure` outlives a 500 ms drain timeout and
  recorded `drained: false`, `preservedBeforeRecovery: true`, then recovered.
- The exact input set matters: a first attempt that omitted `docs/` failed one
  brand-asset test that reads `../docs/assets/...` from `client/`. The tested
  input set includes every path a subset reads outside its package.
- Executor seam: `scripts/sanad_dev/test/developer/sanad_dev_test_shard_executor_test.dart`
  proves overlap up to the cap, a hard fan-out cap, plan-order aggregation after
  out-of-order completion, full drain after a failure, empty-partition
  skipping with exact coverage, deterministic failure/flake aggregation, and
  unique JSON reporter paths per invocation and retry.
  `stopStartingAfterFailure` starts no further shard after a failure, and a
  thrown callback still drains its live sibling before the error is rethrown;
  the executor contract states it drains callback futures, not OS children.
  The fake client lane proves `pub get → gen-l10n → test --no-pub`, no test
  after a failed setup, the same `--no-pub` flag and a fresh JSON path on
  retry, and the isolated pass at concurrency 1. The fake agent lane also runs
  with shard isolation enabled: three admitted runs produce four file shards in
  separate scratch copies (one candidate plus four shard `pub get` calls), each
  shard process at `--concurrency 1` because the admitted budget is split.

## Capacity and Cost Admission QA (T22b1)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. This section records
the evidence for the pure admission decision and the corrected probes.
Owner: `scripts/sanad_dev/lib/src/developer/developer_test_admission.dart`.

- Reserve math: `cpu = max(0, cores - ceil(load1m) - reservedCores)` and
  `memory = max(0, available - max(2 GiB, ceil(20% of total)) - reserved)`.
  On a 16 GiB machine the reserve is 3.2 GiB, so 12 GiB available leaves
  8.8 GiB before ledger charges: four 2 GiB workers at best, not ten. A
  machine with ~4.3 GiB available (measured live during this task) leaves
  ~1.1 GiB and admits nothing at the 1.5 GiB Agent lower bound; that miss is
  reported, never bypassed by shrinking the reserve.
- Costs are provisional lower bounds: 2.0 GiB client and 1.5 GiB Agent. The
  measured tester setting is charged per run (client 2 for the first
  experiment), so a client run at the default setting charges two 2 GiB
  workers. Unsupported, unbounded or unknown kinds get no grant.
- Conservative accounting: reservations are subtracted in full from observed
  headroom even when the OS already counts their processes, and the decision's
  `describe()` line logs the charged reservation. A waiting request may
  resample (a denial is not cached); an admitted grant is cached and never
  resized. The queue's bounded retry is three samples two seconds apart.
- Honest probes (`scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart`):
  Linux requires `MemAvailable` and a positive `MemTotal`; macOS requires the
  page size printed by `vm_stat` (never 4096 by default) and both `Pages free`
  and `Pages inactive` as a floor, raised to the kernel's
  `kern.memorystatus_level` available percentage (macOS Available-Memory QA,
  T22d); a malformed load average is unknown, not zero; level 2 pressure admits
  one run at a time and level 4 vetoes. Missing or malformed readings become
  null fields plus problems, so
  admission denies with `capacity-unavailable` instead of treating them as
  zero.
- Decision fixtures: 10 cores/16 GiB with 12 GiB available and an empty ledger
  grants four 2 GiB workers (two runs at tester concurrency 2); a load-bound
  fixture with six occupied cores grants four nominal one-core slots; 4 GiB
  after reserve grants two 2 GiB workers; below reserve, malformed or unknown
  readings, and a level-4 pressure veto deny with a reason, while level 2
  holds the grant to one run; mixed proposals fit as a
  sum with per-proposal ceilings; reservations are charged in full; and the
  tested tester concurrency halves the run count when doubled.
- Queue integration: `chooseTestQueueShardExecution` maps the decision to the
  lane execution budget. A denial carries `waitReason` with zero concurrency
  and starts no suite; `executeTestQueueLanes` now waits for capacity to
  return (Queue Admission Pressure QA, T22c G0). The durable ledger
  transaction is T22b2.

## macOS Available-Memory QA (T22d)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. This section records
the cause of the queue job 38/40 refusals and the evidence for the fix.
Owner: `scripts/sanad_dev/lib/src/developer/developer_test_admission.dart`
(`parseMacOsVmStatHeadroom` and `macOsAvailableMemoryBytes`).

- Recorded defect (`.git/sanad-test-queue/logs/38.log`, `40.log`, 16 GiB Mac):
  job 38 `memory=34714419 memory_reserve=3435973837 wait="capacity-unavailable:
  memory-pressure-2"`; job 40 `memory=792048435 memory_reserve=3435973837
  wait="no-capacity:agent"`; job 39 was granted one Agent run at
  `memory=1701933875`.
- Exact cause: the macOS probe reported only `(Pages free + Pages inactive) ×
  page size`. That is not "free only" (inactive was already counted), but it
  discarded active and speculative pages and the kernel's own available
  figure. On macOS the kernel's available pages are `active + inactive + free
  + speculative` (`AVAILABLE_NON_COMPRESSED_MEMORY`, XNU `osfmk/vm/vm_page.h`),
  and `vm_pressure_response` (`osfmk/vm/vm_pageout.c`) turns them into
  `kern.memorystatus_level`, the percentage `memory_pressure(8)` prints. At
  job 40's recorded 3.94 GiB free+inactive the budget after reserve was 0.74
  GiB, below one 1.5 GiB Agent run; the recorded 38-48% level is 6.1-7.7 GiB.
- Reserve: `memory_reserve=3435973837` is not a fixed 3.4 GB constant. It is
  `max(2 GiB, ceil(20% of 16 GiB))`; 8 GiB keeps the 2 GiB floor. It is
  unchanged and documented as proportional.
- Fix and fixtures: available is the larger of the kernel level percentage of
  `hw.memsize` and the validated free+inactive floor; a missing level falls
  back to the floor and a missing vm_stat reading stays unknown. The pressure
  level remains a separate veto. Tests use a recorded `vm_stat` sample (page
  size 16384) with `memory_pressure` 45%, and the job 40 reconstruction
  (free+inactive = `792048435 + 3435973837`, level 38%): the floor alone
  reproduces `no-capacity:agent`,   the kernel figure grants one Agent run, and
  pressure level 2 now admits exactly one run instead of denying (card 246).
- Red-before: the new tests failed analysis with eight undefined-function
errors before the probe existed; after the fix the focused lane file passes
(41 tests) and `fvm dart analyze` reports no issues. The live pressure-2
reading observed while this task ran matched job 38's class and was not
bypassed; card 246 later replaced that veto with the one-run rule.

## Admission Ledger QA (T22b2)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. This section records
the evidence for the owner-only ledger and its cutover state. Owner:
`scripts/sanad_dev/lib/src/developer/developer_test_admission_ledger.dart`.

- One ledger per OS user at `~/.sanad/dev/test-admission/`, resolved from the
  real user home through `resolveUserHomeDirectory`, shared by both entry
  points and every worktree. The directory is 0700 and `ledger.json` plus
  `ledger.lock` are 0600. Tests always use a throwaway root under the test
  runner's `TMPDIR` and never the live ledger.
- One transaction under the stable OS lock (`TestQueueOsLock`), paired with
  `sanadDevWithProcessLock` because POSIX record locks belong to the process:
  reclaim, final capacity sampling (the T22b1 decision runs with the ledger's
  outstanding reservations), fit, and the durable reservation. The caller runs
  its test child only after the transaction returns, so no child is started or
  awaited while the lock is held.
- Reservation fields: run id, process group, kind, charged cores and memory,
  ticket, reservation time, and a diagnostic heartbeat that is never liveness
  proof. A run id that already holds a reservation is refused rather than
  double-booked, and release is idempotent.
- Fairness and backoff: every request takes a ticket in one common order. A
  non-head grant is refused when it would leave less than the head's one-run
  cost, while a head that cannot fit even in the empty budget never blocks the
  machine (it is not a deadlock). Retry delays double from the configured base
  and cap at 8 s; a request that exhausts its attempts leaves the order, and an
  abandoned ticket expires after 10 minutes.
- Fail-closed state: a missing ledger is empty, but a malformed, empty,
  unknown-version, or unsafe ledger is a denial with a reason and is never
  rewritten or read as empty. Atomic writes go through the secure runtime
  boundary (fsync'd temp file plus rename), so a writer killed mid-transaction
  leaves the old or the new complete document.
- Reclaim never signals a group. A reservation with a recorded group is freed
  only on confirmed `ESRCH` and verified absence of marked work. A reservation
  without a recorded group is freed at once only when its owner is confirmed
  gone. That path does not check for surviving children, so a brief orphan
  overlap is accepted until `TestAdmissionGroupSupervisor` is wired.
- Cutover: active for both local entry points. The queue reserves one entry
  per job before lane work and releases it after its lanes drain (T22c G1);
  the shared runner reserves one entry per holder and releases it only after
  the verified tree-gone probe (T22c G2), so both draw from one budget while
  the runner's slot limit still caps concurrent holders. A denial caused by a
  malformed ledger is diagnosed by inspecting the file; deleting the ledger
  while runs may be active is not supported.

## Group Lifetime QA (T22b3)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. This section records
the evidence for the verified dedicated group and its fail-closed reclaim.
Owner: `scripts/sanad_dev/lib/src/developer/developer_test_admission_group.dart`.

- The group leader is the internal CLI entry `__test-admission-group-leader`.
  It calls `setsid` only when it is not already a group leader, publishes the
  PGID, and blocks on the start permit. The supervisor accepts it only when the
  published PGID equals the leader pid, the group is live, and it differs from
  the caller's own group; a borrowed shell or worker group is rejected. The
  identity check is a pure function with its own fixtures
  (`verifyTestAdmissionGroupIdentity`).
- The workload (setup, children and retries) inherits the group and starts only
  after the permit line. In the lock fixture another process holds the ledger's
  OS lock: the group is published, the workload has not started, and no ledger
  file exists; after the lock is released the workload starts and the
  reservation is present. A denied reservation starts no child and the group is
  terminated.
- The reservation stores the group id, a marker file path, and the unique
  `SANAD_DEV_TEST_ADMISSION_RUN` environment marker. The marker file is opened
  without close-on-exec and inherited by every descendant, so it survives even
  when a process's environment is hidden from a scan (a platform binary on
  macOS). A channel is trusted only where it can observe absence: the
  environment scan on Linux (`/proc`), the marker file on macOS (`lsof`). On
  any other platform, or when a channel cannot prove absence, the state is
  ambiguous and the charge is kept. Admitting a group reservation without any
  marker channel is refused (`work-marker-required`).
- Normal release is verified completion: the group must be confirmed absent
  and the trusted marker channels must find no descendant, after which the
  marker file is removed. A killed holder with a surviving child keeps the
  charge, an injected live or ambiguous marker keeps it, and a killed holder
  never releases through lock close or parent exit (the OS lock closes; the
  durable reservation stays). A group whose leader exited never releases while
  escaped work still holds the marker: the escape fixture starts a platform
  survivor outside the group and the real scan keeps the charge until it dies.
- The leader's stdout and stderr are drained from the moment it starts, so a
  verbose workload cannot fill the pipe buffer and deadlock before exit. The
  drains feed optional sinks for callers that capture the output.
- `finish(timeout)` bounds the whole wait: leader exit, output drains, and the
  final group and marker probes. An expired bound returns `kept` with reason
  `leader-running` instead of blocking forever on a leader that never exits.
- Reclaim uses the same evidence: a confirmed `ESRCH` for the recorded group
  plus confirmed marker absence. Injected `alive`, `ambiguous` and throwing
  probes, and a throwing marker scan, never free the reservation.
- Tests use throwaway ledger roots and groups created by the fixture; the live
  ledger and foreign processes are never touched, and no group is signalled
  unless the fixture created it. Environment visibility differs across hosts
  and OS versions, so the escape fixture leaves a real survivor and the test
  asserts the outcome rather than relying on reading another process's
  environment.

## Queue Admission Pressure QA (T22c G0)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. This section records
the defect and the evidence for the bounded admission wait.

- Defect (2026-12-22, test-queue job 38): with agents running, the whole job
  failed at admission with `Test admission denied: capacity-unavailable:
  memory-pressure-2` after three samples. Memory pressure is transient, so a
  queue job must keep waiting, not fail.
- Reproducing test first
  (`scripts/sanad_dev/test/developer/sanad_dev_test_queue_performance_test.dart`):
  a capacity sequence of three refusing samples followed by an idle machine
  failed with the exact job-38 line before the fix. After it, the fourth
  sample admits the lane and the run passes; the first notice records the
  refusing level. The fixture injects level 4, because card 246 made level 2
  admit one run instead of refusing.
- Exhaustion is `blocked`, not `failed`: with pressure never clearing, the
  wait ends at the documented 10-minute maximum (one notice at the first
  denial, then every 30 s; backoff 2 s doubling to 30 s), the log records the
  give-up line with the wait reason, and `executeTestQueueJob` records verdict
  `blocked` with reason `capacity-unavailable` while the integration branch
  stays untouched (`sanad_dev_test_queue_runner_test.dart`).
- Bounds and seams are named constants in `developer_test_admission.dart`
  (`testQueueAdmissionWaitLimit`, `testQueueAdmissionNoticeInterval`,
  `testQueueAdmissionInitialDelay`, `testQueueAdmissionMaxDelay`).
  `TestAdmissionWaitPolicy` injects the clock and sleep, so no test sleeps
  through the production backoff.

## Pressure Level 2 One-Run QA (card 246)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. Recorded defect
(2026-12-22): at macOS memory pressure level 2 (warning), with about half the
memory available, admission refused every run; 30 runs waited 98 minutes with
nothing running. Owner decision (card 247): level 2 admits exactly one run at
a time when the existing memory and CPU budget allows it; level 4 and an
unknown level keep refusing everything, and level 1 is unchanged.

- Owner: `decideTestAdmission`
  (`scripts/sanad_dev/lib/src/developer/developer_test_admission.dart`), shared
  by `sanad-dev test` and the local queue. "No other run" is read under the
  same admission lock from the reservations the ledger already keeps:
  `TestAdmissionLedgerDocument.outstanding` is charged as
  `TestAdmissionReservation`, so each entry point counts a running run as one
  durable ledger reservation, with no second counter, file or setting.
- The cap is one run per grant, not one worker: a run keeps its measured tester
  concurrency. A request that waits says so: `memory-pressure-2: one run at a
  time` (budget capped) or `memory-pressure-2: one run at a time, another run
  is running` (an outstanding reservation).
- Evidence (`sanad_dev_test_admission_decision_test.dart`,
  `sanad_dev_test_admission_ledger_test.dart`): level 2 idle admits one; a
  second waits and starts after the first ends; two at the same instant admit
  one; level 2 without enough memory refuses with `memory-exhausted`; level 4
  refuses; level 1 is unchanged.
- Rounds 2/3: a group-less reservation whose owner process is gone is
  reclaimed at once on the next admission attempt. It does not wait for
  orphan children to exit; brief overlap is accepted until
  `TestAdmissionGroupSupervisor` is wired.

## Focused Wait Behind a Landing Job QA (card 188)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. Recorded defect:
focused runs waited 90-571 s for 4-55 s tests while a landing job held its
lease, because the lease's memory was charged in full while available memory
already reflected what its shards used.

- Conditional and bounded: one focused run at a time, only for one bare
  existing test file, and only with no other focused reservation, may set aside
  the largest landing lease's memory. Cores, the reserve, the pressure rule,
  every other reservation and the landing grant stay charged. A second focused
  run, a multi-file run and the queue get no exception. It bounds the amount,
  not the lifetime: there is no starvation or timing guarantee.
- A one-file Client run is priced at one tester worker (2 cores / 2 GiB) by the
  existing cost model; argv is forwarded unchanged and no `--concurrency=1` is
  injected. A directory, suite or ambiguous argument keeps the measured
  two-worker charge (4 cores / 4 GiB).
- Head protection: a non-head grant is refused when the pending head fits now
  under its own charge (a landing head in full, a one-file focused head with
  the exception only while no focused grant holds it) and would no longer fit
  after it. A head that cannot fit never blocks.
- Measured evidence at the recorded sample (10 cores, 16 GiB, load 2.52,
  6.53 GiB available, one 4 cores/4 GiB landing lease) from injected fixtures,
  never the live queue: one Agent file (1 core / 1.5 GiB) and one Client file
  (2 cores / 2 GiB at one worker) are each admitted on the first capacity
  sample, so both wait zero backoff. Startup, package-lock and ledger time are
  outside that evidence.
- Wait lines: the holder's status names a slot, package-lock or admission wait,
  and the CLI prints one line per changed reason. Only admission names the
  ten-minute limit, and it bounds the wait between samples.
- Deferred: preparing generated Client localizations before the wait is card
  194 (`fvm flutter gen-l10n` in `client/` is the standard bootstrap). A removed
  ARB can leave a stale locale active until then.
- Verification: 7 focused admission tests, 30 admission and ledger tests, 79
  queue tests and 27 runner tests; `fvm dart analyze` clean. The package size
  guard keeps its pre-existing failures (admission ledger 1079 lines, queue
  performance test 1207) and gains no new one (runner CLI 243 of 250). One
  runner test (`limit 1: killing the invoking CLI...`) is a pre-existing flake
  that also fails on the previous head; it passed on the recorded full run.

## Idle Waiting CPU QA (card 218)

`scripts/sanad_dev/AGENTS.md` §12 owns the durable laws. Recorded defect
(2026-12-22): four waiting `sanad-dev test` runs burned close to one full core
for 11 minutes while no test ran (each command ~45 s, three holders 70-96 s CPU).

- Reproduction: one isolated HOME with `settings.json` `queue on, limit 1`, the
  runner's own capacity override `SANAD_DEV_TEST_RUNNER_CAPACITY` set to a
  pressure-2 reading, a fake FVM, and one or two waiting invocations; the live
  runner state is never read or changed. `sample` and `ps -o time` measured the
  per-minute CPU of the command and the holder.
- Cause: the CLI polled the status every 50 ms and spawned `kill -0` each turn
  (3.49 s/min); a holder waiting behind another holder rewrote the unchanged
  waiting status and re-prepared the whole state root every 250 ms (9.17 s/min).
- Fix (round 2, after review): no change to `secure_runtime_file.dart`, and no
  FFI. The CLI loop runs every 100 ms, reads and decodes the status only when
  its stat (mtime and size) changed, force-reads it every 5 s, keeps the stamp
  after a failed read, and probes holder liveness with the existing `kill -0`
  once a second (EPERM is not death). The slot wait writes the waiting status
  once and again only when the shown limit changes, samples the slot once a
  second, and the coordination lock prepares only the slots directory (its
  validation covers the root) instead of all five state directories per turn.
- Detection that became slower, and by how much: a dead holder is noticed
  within about 1 s instead of 50 ms; a freed slot within 1 s instead of 250 ms;
  a status transition is displayed within 100 ms instead of 50 ms, and a
  rewrite the stamp cannot see is picked up by the 5 s forced reread instead of
  immediately. Cancellation is unchanged (the CLI process still exits at once;
  the detached holder is not cancelled, as before).
- Evidence: the isolated waiting pair (command + slot-waiting holder) measured
  12.7 s CPU/min (21 % of one core) before and 1.02 s/min (1.7 %) after
  (command 0.30, holder 0.72); the reviewer measured 2.26-2.50 % on its own
  runs. Two concurrent waiting pairs measured 1.63-2.68 % under the machine's
  foreign load.
- Tests: the red-first `a waiting run spawns a bounded number of helper
  processes` (`sanad_dev_test_runner_queue_probes_test.dart`) counted 104
  `chmod`/`kill` helper spawns in 3.0 s (2077/min) before the fix and passes the
  ≤240/min bound after it, with a monotonic clock, the holder proven alive and
  waiting at both ends, and bounded cleanup. `a same-stamp rewrite is only
  late, and a forced read recovers it` covers the 5 s reread and the retained
  stamp. Focused files passed 42 tests with 3 skipped in 81.8 s.
- Full suite: `sanad-dev test -- test` in `scripts/sanad_dev` passed 878 tests
  with 16 skipped in 92.1 s. Earlier runs on the loaded machine each failed one
  timing-sensitive test (`a failing, hung, or locked rebuild never changes the
  green verdict`, then `copies inputs into a marked root and records setup
  cost`); each passes alone, so they are load flakes, not this change.
- Not proven: the helper counts cover subprocess spawns, not every allocation;
  load from a real multi-run queue with landing reservations was not re-measured
  on this memory-pressured machine; the EPERM liveness branch has no direct
  test seam.
