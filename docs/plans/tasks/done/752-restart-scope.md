---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 120
estimate_time: 25m
estimate_rationale: "Single infrastructure module, focused unit tests, and owning doc note."
---

## Goal
Scope `sanad-dev` restart build-guard checks so only a build or test owned by the caller's worktree blocks a restart; a process in a nested or sibling worktree does not block, and an unresolvable owner keeps refusing (fail closed).

## Locked Decisions and Scope
- Resolve a build or test process owner by the most specific known worktree root from `git worktree list --porcelain`, never by a raw path prefix, resolving symlinked path spellings in both directions.
- Treat a readable process working directory (`lsof` on macOS/POSIX, `/proc/<pid>/cwd` on Linux) as an owner too: if the command names one worktree and the working directory is in another, both worktrees are blocked; settle ambiguous multi-worktree commands by cwd when readable.
- Fail closed (keep refusing) when `git worktree list` fails for a process whose command or working directory lies under the caller's root, or when an ambiguous command naming the caller has an unreadable working directory. A command naming only other worktrees with unknown cwd does not block the caller.
- Keep the guard (`refuseRestartDuringForeignActivity`), the refusal message (`Refusing to restart <worktreeId>: ...`), and `--force` unchanged; mark fail-closed unknown-owner entries honestly on their summary line.
- Do not touch `developer_ui_driver*.dart` (task 751), never push, never start/stop/restart a runtime, and never touch the primary checkout.

## Gates

### G1 — Task file
- [x] Confirm plan number `752` is free and write this task file.

### G2 — Failing tests first
- [x] Add focused tests covering: nested worktree process does not block primary; primary process blocks primary; nested worktree process blocks that nested worktree; ambiguous/unsettled command falls back to cwd; unknown owner fails closed (blocks).
- [x] Confirm the new tests fail against current code before editing production code.

### G3 — Implementation
- [x] Update `scripts/sanad_dev/lib/src/infrastructure/foreign_worktree_activity.dart` to resolve owner by most specific known worktree root with process cwd fallback and fail-closed unknown-owner handling.
- [x] Confirm the focused test suite and `fvm dart analyze` in `scripts/sanad_dev` pass.

### G4 — Docs, landing checks, and archive
- [x] Update `docs/technical/sanad_dev_runtime_ownership.md` for the scoped owner resolution and cwd fallback; review closest `AGENTS.md` files and update only if stale.
- [x] Merge `main` (already up to date at `8e879ed79`), run landing checks (`sanad-dev test -- test/cli/sanad_dev_size_guard_test.dart`, `check_plan_numbers.rb`, `check_done_gates.rb main`). *(Note: `sanad_dev_size_guard_test.dart` failed only on pre-existing `test/developer/sanad_dev_ui_driver_test.dart` at 737 lines, owned by task 751 and left untouched.)*
- [x] Move this task file to `docs/plans/tasks/done/752-restart-scope.md` and update `docs/llms.txt`.

### G5 — Review round 1 repair
- [x] Treat readable cwd as an owner so command/cwd disagreement blocks both worktrees (both directions).
- [x] Fail closed when `git worktree list` fails and cwd (or command) lies under the caller's root.
- [x] Resolve symlinked path spellings in both directions (including a symlinked-root fixture test).
- [x] Allow caller when command names only other worktrees and cwd is unknown.
- [x] Simplify duplicate boundary matching onto one shared alias matcher.

## Acceptance Criteria
- [x] Given a build or test runs in `<primary>/.agent/worktrees/fix-x`, when `detectForeignWorktreeActivity` checks `<primary>`, then it returns empty (does not block).
- [x] Given a build or test runs in `<primary>`, when `detectForeignWorktreeActivity` checks `<primary>`, then it returns that process (blocks).
- [x] Given a build or test runs in `<primary>/.agent/worktrees/fix-x`, when `detectForeignWorktreeActivity` checks `<primary>/.agent/worktrees/fix-x`, then it returns that process (blocks).
- [x] Given a command names one worktree and its readable cwd is in another, when `detectForeignWorktreeActivity` checks either worktree, then both are blocked (`ownerUnknown: false`).
- [x] Given a build or test command line names multiple worktrees, when the process working directory belongs to `<primary>/.agent/worktrees/fix-x`, then it does not block `<primary>` and does block `fix-x`; when cwd belongs to `<primary>`, it blocks `<primary>`; when cwd is unknown, it blocks only if the caller is among the matched owners.
- [x] Given a build or test lies under `<primary>` (command or cwd, canonical or symlinked spelling) and `git worktree list` is unavailable, or an ambiguous command naming `<primary>` has unknown cwd, then it returns that process with `ownerUnknown: true` (fail closed).
- [x] Refusal message keeps `Refusing to restart <worktreeId>:` and `--force` guidance, and names the blocking worktree.

## Definition of Done
- [x] Focused tests pass via `sanad-dev test` and `fvm dart analyze` passes in `scripts/sanad_dev`.
- [x] Owning docs updated and closest `AGENTS.md` reviewed.
- [x] Landing checks run (`sanad_dev_size_guard_test.dart`, `check_plan_numbers.rb`, `check_done_gates.rb main`); pre-existing `sanad_dev_ui_driver_test.dart` size-guard failure noted as out-of-scope follow-up.
- [x] Task plan moved to `docs/plans/tasks/done/752-restart-scope.md`, `docs/llms.txt` updated, clean worktree.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 8.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-752-restart-scope] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 15.4 | 1.5 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 1.3m; unclassified 0.2m |
| writer | gemini-helium-high (terminal) | 4.2 | 0.9 | seat wait | route terminal-only |
| reviewer r1 [review-752-restart-scope-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 7.3 | 0.6 | provider limit or slowness, unclassified | cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.5m; unclassified 0.1m |

Estimate vs actual: time 25m vs 41.9m wall; lines 120 vs 747; weight 2 vs -; review rounds 2
