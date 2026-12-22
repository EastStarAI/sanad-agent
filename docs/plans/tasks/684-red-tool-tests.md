---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 60
estimate_time: 2h
estimate_rationale: "Part 2 is one fixture ignore rule; part 1 needs at least 3157 moved lines, so the brief's 400-line escape clause defers it."
---

# Red Developer-Tool Tests (card 205)

## Goal

Make the two red `scripts/sanad_dev` test files green on `main`, so the landing
queue can run the whole tool suite: the runtime-fingerprint fixture failure and
the size guard's ten ratchet violations.

## Locked decisions and scope

- Fix each failure where its cause lives (test fixture or production), never by
  raising a recorded size.
- Part 1 (size guard) is deferred when it needs more than about 400 moved
  lines: list size, limit and excess per file, then report options with
  numbers instead of moving code.
- Part 3 (lane runs the whole suite) is delivered only when the whole package
  suite is green.

## Gates

### G0 - Discovery

- [x] Both red files reproduced on the branch (`test/cli/sanad_dev_runtime_fingerprint_test.dart`, `test/cli/sanad_dev_size_guard_test.dart`).
- [x] Part 1 offenders enumerated: five `lib/` and five test files over 700 lines, minimum 3157 moved lines (see table).

### G1 - Part 2: runtime fingerprint fixture

- [x] `test/cli/sanad_dev_runtime_fingerprint_test.dart` is green (4/4, 5.5 s): the fixture checkout now ignores `agent/native/.stt-prepare.log` like the repository does, so `git add --all` no longer commits it and `git checkout` no longer refuses to overwrite it.

### G2 - Part 1: size guard

- [ ] `test/cli/sanad_dev_size_guard_test.dart` is green.
- [ ] Each over-limit file is split into cohesive owners with at most the 700-line limit (250 for `cli.dart`), callers using the owner, no compression or arbitrary extraction.

Deferred by the brief's escape clause: the minimum is 3157 moved lines, far
above about 400. Options are recorded in the report.

### G3 - Part 3: lane runs the whole tool suite

- [ ] The `sanad-dev` lane runs the whole `scripts/sanad_dev` test suite through the sharded path, the shorter selection is deleted, and `docs/qa_maintenance/local_test_queue_qa.md` is updated.
- [ ] A lane selection test proves the whole suite runs, red first, with measured lane duration before and after.

Blocked on G2: the whole suite is not green while the size guard fails.

### G4 - Delivery

- [x] `fvm dart analyze` clean in `scripts/sanad_dev/`.
- [ ] Latest local `main` merged, tests rerun, task moved to `docs/plans/tasks/done/` with its `docs/llms.txt` line, branch pushed to `gitlab`.

## Acceptance Criteria

- [ ] Every test file of `scripts/sanad_dev` is green on the branch.
- [ ] The lane selection test proves that the whole suite runs, red first.
- [ ] Measured lane duration before and after.

## Definition of Done

- [x] Analyzer clean; touched suite green; pre-existing guard failures recorded rather than hidden.
- [x] No secrets, no absolute paths in tracked files, no attribution lines, no tracker writes.
- [x] `REPORT.md` records cause, change, tests with durations, what is not proven, and the loaded skills.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
