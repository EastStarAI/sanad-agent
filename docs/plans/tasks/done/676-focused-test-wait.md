---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 300
estimate_time: 3h
estimate_rationale: "S by one admission owner plus the runner's Client preparation; weight 3 because the admission math is safety-critical and the exception needs injected-ledger proof."
---

# Focused Test Wait Behind the Landing Queue

## Goal

A focused `sanad-dev test` run starts within seconds while a landing
(`sanad-dev test-queue`) job runs, without stopping a running test, lowering the
machine's safe memory reserve, or starving either side. A wait message names
what the run waits for and for how long. A Client focused run in a fresh
worktree prepares missing or stale generated localizations before waiting.

## Problem

`~/.sanad/dev/test-runner/runs.jsonl` (queue on, limit 3) recorded `wait_ms`
571370, 90585, 180687, 270915, 120582 and 150585 for 4-55 s tests, while waits
with no landing job were about 100 ms. Memory is the denying budget: the
landing job's 4 GiB Client lease is charged in full while available memory
already reflects what its shards use, so a short focused run was denied for
minutes.

## Decisions

- D1: The safe memory reserve (`max(2 GiB, 20%)`), the cost table, the CPU
  budget, the pressure veto and the landing grant stay unchanged.
- D2: One focused run at a time - no other focused reservation exists - may be
  fitted on measured memory alone: the memory of at most one landing lease is
  not subtracted, and nothing else is credited. Every other reservation,
  including other focused runs and foreign tools, stays charged, and the queue
  gets no exception. Accepted overcommit: the unused part of that lease, for
  one short run. It is plain in `scripts/sanad_dev/AGENTS.md` §12.
- D3: A waiting focused run samples on a private 1 s doubling to 3 s ladder
  while keeping its pending ticket; the queue keeps its 2 s to 30 s ladder.
- D4: The wait reason travels in the existing status `message`; the CLI prints
  it with elapsed and the 10-minute limit only for an admission wait. A
  package-lock wait is never labelled a slot or admission wait.
- D5: Before admission, a Flutter package with `l10n.yaml` regenerates only
  when the base output or an ARB locale output is missing or older than the
  newest input, with `fvm flutter gen-l10n` in that package directory.
- D6: Queue on and limit 3 stay machine settings; tests inject capacity, clock
  and ledger and run no real long wait or load.

## Gates

### G0 - Discovery

- [x] Record the evidence, the denying budget, and the lease holder.

### G1 - Admission exception and short retry

- [x] Injected-ledger tests: the recorded sample admits an Agent run behind
      the 4 GiB lease; a second focused run is refused the exception; shortage
      and pressure still deny; a landing request gets no exception.
- [x] One private focused wait policy, proven through the real caller with
      injected clock and sleep (1, 3, 6, 9, 12 s samples).

### G2 - Wait visibility

- [x] The holder reports each distinct reason into the status `message`; the
      CLI prints slot, package-lock and admission waits distinctly with
      elapsed, and only admission carries the 10-minute limit.

### G3 - Client localizations before the wait

- [x] Missing, partial, fresh, removed-locale and failed-generation cases
      through the fake FVM fixture; generation runs before `flutter test`.

### G4 - Verification and delivery

- [x] Analyzer clean in `scripts/sanad_dev/`.
- [x] Touched suites green; size guard unchanged (pre-existing failures only).
- [x] `docs/qa_maintenance/local_test_queue_qa.md` and
      `scripts/sanad_dev/AGENTS.md` updated for the durable behavior.
- [ ] Latest local `main` merged, tree clean, branch pushed to `gitlab`, and
      `REPORT.md` written to the out-dir.
- [x] Plan in `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Acceptance Criteria

- [x] Given the recorded sample (10 cores, 16 GiB, load 2.52, 6.53 GiB
      available) and a 4 cores/4 GiB landing lease, an Agent focused run is
      admitted while a second focused run is not.
- [x] Given a real shortage or the pressure veto, the focused run is denied.
- [x] Given a landing request at the same sample, it gets no exception.
- [x] Given a Client package with missing, partial or stale
      `app_localizations*.dart`, `sanad-dev test` generates from this
      checkout's ARBs before its test; a fresh set and a removed ARB do not.
- [x] No test is removed, skipped or weakened, and the stored queue settings
      are unchanged.

## Definition of Done

- [x] Analyzer clean; touched suites green; guard results recorded including
      the pre-existing failure.
- [x] Documentation updated: `scripts/sanad_dev/AGENTS.md` §12 and
      `docs/qa_maintenance/local_test_queue_qa.md`.
- [x] No secrets, no absolute paths, no attribution lines, no tracker writes.
- [ ] `REPORT.md` records cause, change, before/after wait, durations, the
      loaded skills and follow-ups.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
