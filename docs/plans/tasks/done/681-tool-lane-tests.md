---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 260
estimate_time: 3h
estimate_rationale: "M by one lane owner plus its fixture and probe; weight 5 because the lane must stay green on the live queue while proving a changed non-declared test is run."
---

# Developer Tool Lane Runs Its Tests

## Goal

A landing job that changes `scripts/sanad_dev` runs every `scripts/sanad_dev/test`
file the branch changed or added, in addition to the entry files declared in
`scripts/ci/lane_inputs.txt`, so a test edited by the branch can never be
skipped. GitHub CI is unchanged.

## Measured evidence (G0)

- Whole package suite, 74 non-isolated files at the lane's admitted
  concurrency 3 (`fvm dart test <files> --concurrency 3`): **130 s wall**,
  exit 1.
- Isolated file `test/developer/sanad_dev_test_queue_performance_test.dart`
  (assigns `Directory.current`): **7 s** at concurrency 1.
- Total about **137 s (2.3 min), under the 4-minute line**.
- Slowest suites (wall): `test/developer/sanad_dev_test_runner_test.dart` 94 s,
  `test/developer/sanad_dev_test_queue_graph_test.dart` 32 s,
  `test/cli/sanad_dev_bootstrap_test.dart` 15 s,
  `test/developer/sanad_dev_test_admission_group_test.dart` 14 s,
  `test/developer/sanad_dev_test_admission_ledger_test.dart` 13 s.
- Red on `main` already: `test/cli/sanad_dev_size_guard_test.dart` (ten ratchet
  violations: five `lib/` files over 700 lines and five test files over 700)
  and `test/cli/sanad_dev_runtime_fingerprint_test.dart` ("a deletion and a
  branch switch are rebuilds" fails inside its own bootstrap fixture).
- **Decision: (b).** The suite is fast enough for (a), but both red files need
  far more than a few obvious lines (a ratchet number is never raised), so the
  brief's red-file rule selects (b): declared entries plus every changed or
  added test file.

## Decisions

- D1: Option (b). The lane keeps the declared entries and adds the branch's
  changed/added `scripts/sanad_dev/test` files; no red file is excluded
  silently and GitHub CI keeps its own selection.
- D2: Changed files come from the existing base-to-candidate diff already
  computed for lane classification (`_defaultCandidateChangedFiles` over
  `job.base`/`job.candidate`), not from a new git call.
- D3: The lane reuses `_runShardedPackageLane` with an include filter, so test
  listing, CWD-sensitive isolation, per-file retry, JSON reporting and scratch
  inputs stay in one owner instead of a second runner.
- D4: A file the branch deleted disappears from the candidate listing, so it is
  never passed to the test binary; an empty declared list still runs the
  changed files.

## Gates

### G0 - Measurement and decision

- [x] Whole suite measured at the lane concurrency with its slowest files.
- [x] Red-on-`main` files and the exclusive-resource file recorded.
- [x] Option (b) chosen with the measured reason above.

### G1 - Lane selection

- [x] `_runSanadDevLane` unions the declared entries with the branch's changed
      or added `scripts/sanad_dev/test/*_test.dart` files.
- [x] The union runs through `_runShardedPackageLane` (include filter), keeping
      the isolated file at concurrency 1.
- [x] Empty declared list and a deleted test file still produce a working lane.

### G2 - Tests, red first

- [x] A lane probe with a fake `fvm` proves a broken changed test outside the
      declared list fails the lane.
- [x] The same probe proves the declared file and the changed file both run,
      an unchanged non-declared file does not, and a deleted declared file is
      not invoked.
- [x] The acceptance test is red against the unmodified lane and green after
      the change.

### G3 - Verification and delivery

- [x] `fvm dart analyze` clean in `scripts/sanad_dev/`.
- [x] Touched suites green (independent ones in parallel); the size guard keeps
      only its pre-existing failures.
- [x] `docs/qa_maintenance/local_test_queue_qa.md` and the owning
      `scripts/sanad_dev/AGENTS.md` statement updated.
- [x] Latest local `main` merged, tests rerun, task moved to
      `docs/plans/tasks/done/` with its `docs/llms.txt` line, branch pushed to
      `gitlab`, `REPORT.md` written.

## Acceptance Criteria

- [x] Given a branch that changes `scripts/sanad_dev/test/developer/x_test.dart`
      without declaring it, when the `sanad-dev` lane runs, then `x_test.dart`
      is invoked and a failure in it fails the lane.
- [x] Given an empty declared list, when the branch changed a test file, then
      that file still runs.
- [x] Given a branch that deletes a declared test file, when the lane runs,
      then the missing path is not passed to the test binary and the lane
      passes.
- [x] GitHub CI lane inputs and job gates are unchanged.

## Definition of Done

- [x] Analyzer clean; touched suites green; pre-existing guard failures
      recorded rather than hidden.
- [x] Documentation updated: `docs/qa_maintenance/local_test_queue_qa.md` and
      `scripts/sanad_dev/AGENTS.md`.
- [x] No secrets, no absolute paths, no attribution lines, no tracker writes.
- [x] `REPORT.md` records cause, change, tests with durations, what is not
      proven, and the loaded skills.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 17.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-200-tool-lane] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 5.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 180m vs 23.6m wall; lines 260 vs 572; weight 5 vs -; review rounds 1
