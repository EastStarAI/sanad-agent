---
title: "Local Test Queue QA"
description: "Verification matrix for the local sanad-dev test queue: FIFO state, lock reclaim, lane selection, candidate merge conflicts, CAS advance, flakes, and capacity-based concurrency."
---

# Local Test Queue QA

The local test queue is the local stand-in for GitHub's merge gate. It runs
full component suites one at a time before a branch advances
`local/integration`. `scripts/sanad_dev/AGENTS.md` §12 owns the durable laws;
this page owns the verification evidence.

## Surfaces

- `./scripts/sanad-dev test-queue enqueue --branch <ref> [--lanes auto|<lane,...>]`
  queues a branch and starts a detached worker when none is alive.
- `./scripts/sanad-dev test-queue status [--json]` prints one result line per
  job (id, branch, lanes, verdict, duration, flakes, log path) or a stable JSON
  document (`schema: 1`, `state_dir`, `worker_pid`, `jobs[]` including
  `log_path`).
- `./scripts/sanad-dev test-queue run` drains the FIFO as a worker and exits
  when the queue is empty.
- `./scripts/sanad-dev test-queue log <id>` prints the job log.
- State and logs live under `<git-common-dir>/sanad-test-queue/`, shared across
  linked worktrees and never inside `~/.sanad`.

## Verification Matrix

| Scenario | Evidence |
| --- | --- |
| Lane selection matches CI classification (agent, client, docs, sanad-dev, native-stt, `all` trigger, unmatched fallback, release-only) | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| Changed files come from a temp Git repository diff | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| Idle machine uses full concurrency; high load or low memory uses concurrency 1 with `nice 10` | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| JSON reporter maps failures to suite files; retry pass is a flake; persistent failure stays failing | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_lanes_test.dart` |
| Shared state directory across linked worktrees, FIFO ids, `status --json`, worker record liveness | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_state_test.dart` |
| Live lock blocks another caller; dead holder is stale and reclaimed; fresh unparsable lock is held | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_state_test.dart` |
| Conflicting branch rejects with reason `conflict` and runs no tests | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart` |
| Green result advances `local/integration` to the merge commit with compare-and-swap | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart` |
| Moved `local/integration` re-queues the branch instead of advancing | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart` |
| Failed result records failing files and keeps `local/integration` | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart` |
| Auto lanes are classified from candidate changed files through the runner | `scripts/sanad_dev/test/developer/sanad_dev_test_queue_runner_test.dart` |

## Operator Expectations

- A writer whose job is rejected with `conflict` merges `local/integration`
  into its own branch, resolves it, and re-enqueues; the queue never advances a
  conflicted candidate.
- Lanes are tests only: the agent lane runs dart test shards, the client lane
  runs `fvm flutter gen-l10n` before its flutter test shards, the supervisor
  lane runs `node --test` in `.agents/skills/delegate-task-supervisor`, the
  `sanad-dev` lane runs the declared entry test files, the docs lane runs the
  cheap governance scripts CI runs, and the native-stt lane runs its declared
  test entries.
- Flakes are visible in the result line and JSON. A retry pass flips only that
  file to a flake; it never hides the failure.
