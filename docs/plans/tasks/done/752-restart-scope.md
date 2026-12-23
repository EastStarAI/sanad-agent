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
- Resolve a build or test process owner by the most specific known worktree root from `git worktree list --porcelain`, never by a raw path prefix.
- Use the process working directory (`lsof` on macOS/POSIX, `/proc/<pid>/cwd` on Linux) when the command line does not settle a single known worktree root.
- Fail closed (keep refusing) when `git worktree list` fails for a process referencing the caller's worktree, or when an ambiguous command's working directory cannot be determined.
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

## Acceptance Criteria
- [x] Given a build or test runs in `<primary>/.agent/worktrees/fix-x`, when `detectForeignWorktreeActivity` checks `<primary>`, then it returns empty (does not block).
- [x] Given a build or test runs in `<primary>`, when `detectForeignWorktreeActivity` checks `<primary>`, then it returns that process (blocks).
- [x] Given a build or test runs in `<primary>/.agent/worktrees/fix-x`, when `detectForeignWorktreeActivity` checks `<primary>/.agent/worktrees/fix-x`, then it returns that process (blocks).
- [x] Given a build or test command line does not settle a single worktree root, when the process working directory belongs to `<primary>/.agent/worktrees/fix-x`, then it does not block `<primary>` and does block `fix-x`; when cwd belongs to `<primary>`, it blocks `<primary>`.
- [x] Given a build or test references `<primary>` and its owner cannot be determined (`git worktree list` unavailable or ambiguous command with unknown cwd), then it still returns that process with `ownerUnknown: true` (fail closed).
- [x] Refusal message keeps `Refusing to restart <worktreeId>:` and `--force` guidance, and names the blocking worktree.

## Definition of Done
- [x] Focused tests pass via `sanad-dev test` and `fvm dart analyze` passes in `scripts/sanad_dev`.
- [x] Owning docs updated and closest `AGENTS.md` reviewed.
- [x] Landing checks run (`sanad_dev_size_guard_test.dart`, `check_plan_numbers.rb`, `check_done_gates.rb main`); pre-existing `sanad_dev_ui_driver_test.dart` size-guard failure noted as out-of-scope follow-up.
- [x] Task plan moved to `docs/plans/tasks/done/752-restart-scope.md`, `docs/llms.txt` updated, clean worktree.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
