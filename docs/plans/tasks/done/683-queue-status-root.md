---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 70
estimate_time: 30m
estimate_rationale: "S by one resolved-path line plus focused tests; weight 2 because a wrong queue root can make an agent believe a landing finished."
---

# Task 683 — Queue status from any folder of the repository

## Goal

`sanad-dev test-queue status` reports the same jobs from every folder inside a
checkout and from a linked worktree, and fails with a clear message outside a
repository instead of `test-queue is empty.`

## Locked decisions and scope

- **Recorded defect (card 206).** From `scripts/sanad_dev`,
  `status` printed `test-queue is empty.` while the repository root listed
  three jobs at the same moment.
- **Cause.** `resolveTestQueueContext` runs `git rev-parse --git-common-dir`
  with `-C <caller folder>`, but Git prints a relative answer `.git` or
  `../../.git` relative to that folder; the result was joined to the worktree
  toplevel instead, producing a nonexistent state directory.
- **One owner.** Every `test-queue` subcommand already resolves through
  `resolveTestQueueContext`; fix that path, add no second resolver.
- **Outside a repository** the existing `TestQueueException` message is kept
  and proved, so no "empty" line can be printed.
- Only the live queue is read: no enqueue, cancel, or worker start.
- Local mode: no `gh`, no tracker writes, push only to `gitlab`.

## Gates

### G0 — Discovery
- [x] Read `resolveTestQueueContext`, its callers, and the existing queue
      context tests; reproduce the wrong state directory from a subfolder
      (probe: `commonDir` became `<projects>/.git`, not `<repo>/.git`).

### G1 — Red-first tests
- [x] `CLI status from a subfolder reports the same jobs as from the root`
      fails before the fix with `test-queue is empty.` on the subfolder run
      (usability suite, 21.1 s red; 19.9 s green with the state suite).
- [x] `CLI status outside a repository fails with a clear message` never
      prints `test-queue is empty.`
- [x] The existing linked-worktree context test is extended to a subfolder of
      the linked worktree (it already shares the main queue state).

### G2 — Fix and verification
- [x] `resolveTestQueueContext` resolves the relative common directory from the
      directory Git ran in.
- [x] The three queue context/storage suites pass (usability+state 19.9 s,
      storage 5.0 s); `fvm dart analyze` is clean (4.0 s).

### G3 — Delivery
- [x] Latest local `main` merged (already up to date), focused tests rerun
      (36 tests, 11.2 s).
- [x] This file moved to `docs/plans/tasks/done/` and its `docs/llms.txt` line
      added.
- [x] Branch pushed to `gitlab`; `REPORT.md` written.

## Acceptance Criteria
- [x] Given a repository root and a nested folder, when `test-queue status`
      runs from each, then both print the same job lines.
- [x] Given a linked worktree, when the context resolves from its root or a
      subfolder, then it is the primary checkout's shared queue state.
- [x] Given a directory outside any repository, when `status` runs, then it
      exits nonzero with `sanad-dev test-queue must run inside a Git repository.`
- [x] The live queue is only read, never mutated.

## Definition of Done
- [x] Analyzer clean in `scripts/sanad_dev/`; focused tests green with durations
      recorded.
- [x] `scripts/sanad_dev/AGENTS.md` §12 states the folder-independent queue
      root; no other doc became stale.
- [x] No secrets, absolute paths, attribution lines, or tracker writes.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 11.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-206-queue-root] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 1.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 30m vs 13.8m wall; lines 70 vs 168; weight 2 vs -; review rounds 1
