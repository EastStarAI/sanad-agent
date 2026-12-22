---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 300
estimate_time: 3h
estimate_rationale: "S by one admission owner plus the runner's Client preparation; weight 3 because the admission math is safety-critical and the exception needs injected-ledger proof."
reestimate_lines: 180
reestimate_time: 2h
reestimate_weight: 3
reestimate_reason: "Third round after review 2: the localization layer is deferred to card 194 and the admission exception is narrowed to one-file runs with head protection."
---

# Focused Test Wait Behind the Landing Queue

## Goal

A one-file focused `sanad-dev test` run starts without waiting minutes while a
landing (`sanad-dev test-queue`) job runs, without stopping a running test,
lowering the machine's safe memory reserve, or starving either side. A wait
message names what the run waits for. This is a conditional improvement, not a
starvation-free or timing guarantee.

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
- D2: The exception is conditional and bounded. One focused run at a time -
  no other focused reservation exists - and only for one bare existing
  `_test.dart` file may fit on measured memory alone by not subtracting the
  memory of at most one landing lease. Cores, the reserve, the pressure veto,
  every other reservation (including other focused runs, a multi-file run and
  foreign tools) stay charged, and the queue gets no exception. It bounds the
  amount, not the lifetime: it is not a time limit, not proof against later
  landing allocations, and not a starvation or timing guarantee.
- D3: A single-file Client run is priced at one tester worker (2 cores/2 GiB)
  through the existing cost model; the forwarded argv stays intact and no
  `--concurrency=1` is injected. Directories, suite names and ambiguous
  arguments keep the measured two-worker charge.
- D4: The pending head is protected by its own fit. A landing head is always
  judged with full charges; a focused one-file head keeps the exception only
  while no focused grant occupies it. A grant that would leave a fitting head
  without fit is refused, while a head that cannot fit anyway never blocks.
- D5: A waiting focused run samples on a private 1 s doubling to 3 s ladder
  while keeping its pending ticket; the queue keeps its 2 s to 30 s ladder.
  The bound covers sleep between samples, not startup, ledger or probe time.
- D6: The wait reason travels in the existing status `message`; the CLI prints
  one line per changed reason and names slot, package lock or admission. Only
  an admission wait names the ten-minute limit.
- D7: The Client localization preparation is removed from this change and
  deferred to card 194. Its code, hook and tests are deleted; the clean
  worktree acceptance item is explicitly deferred, not marked passed.
- D8: Queue on and limit 3 stay machine settings; tests inject capacity and
  ledger and run no real long wait or load.

## Gates

### G0 - Discovery

- [x] Record the review-2 findings, the critic re-scope and the decisions.

### G1 - Conditional admission exception

- [x] One credit only for a one-file focused run with no other focused lease,
      reusing the document's outstanding charge; no per-attempt log.
- [x] Pending head judged by its own charge: landing in full, focused one-file
      with the exception only while free; a fitting head is preserved and an
      unfittable one does not block.
- [x] Injected-ledger tests: recorded Agent fit, second focused run without
      credit, shortage and pressure veto, head denied, head protected.

### G2 - Single-file pricing

- [x] One classification of one bare existing `_test.dart` file, used for the
      exception and the Client one-worker charge; multi-file runs unchanged.
- [x] Wiring test: forwarded argv intact, saved reservation 2 cores/2 GiB for
      one Client file and 4 cores/4 GiB for a suite.

### G3 - Wait label

- [x] The CLI prints one line per changed wait reason, naming slot, package
      lock or admission; only admission names the ten-minute limit.
- [x] Canonical-path contention asserts the package-lock label.

### G4 - Deferred work

- [x] Localization code, hook and tests removed; card 194 named in this file
      and the QA page, with the clean-worktree generation item deferred.

### G5 - Verification and delivery

- [x] Analyzer clean in `scripts/sanad_dev/`.
- [x] Touched suites green (independent ones in parallel); size guard keeps
      only its pre-existing failures.
- [x] Measured wait of one Agent file and one Client file at the recorded
      sample from isolated fixtures, reported apart from startup/bootstrap.
- [x] `docs/qa_maintenance/local_test_queue_qa.md` and
      `scripts/sanad_dev/AGENTS.md` updated; no starvation or timing claim.
- [x] Latest local `main` merged, tree clean, branch pushed to `gitlab`, and
      `REPORT.md` (Rework 2) written to the out-dir.
- [x] Plan moved back to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Acceptance Criteria

- [x] Given the recorded sample (10 cores, 16 GiB, load 2.52, 6.53 GiB
      available) and a 4 cores/4 GiB landing lease, one Agent file is admitted
      while a second focused run is not.
- [x] Given the same sample, one Client file is priced at 2 cores/2 GiB and is
      admitted; a Client suite is charged 4 cores/4 GiB and is not.
- [x] Given a real shortage or the pressure veto, the focused run is denied.
- [x] Given a landing head that cannot fit, a focused grant is not blocked;
      given a focused head that fits but would lose the exception, the grant
      waits.
- [x] A one-file run forwards its argv unchanged and the saved reservation is
      2 cores/2 GiB; a suite's is 4 cores/4 GiB.
- [x] Wait lines distinguish slot, package lock and admission; only admission
      names the ten-minute limit.
- [x] No test is removed, skipped or weakened, and the stored queue settings
      are unchanged.

## Definition of Done

- [x] Analyzer clean; touched suites green; guard results recorded including
      the pre-existing failure.
- [x] Documentation updated: `scripts/sanad_dev/AGENTS.md` §12 and
      `docs/qa_maintenance/local_test_queue_qa.md`.
- [x] No secrets, no absolute paths, no attribution lines, no tracker writes.
- [x] `REPORT.md` records cause, change, before/after wait, durations, the
      loaded skills and follow-ups.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 101.6 | 20.9 | rework round | 3 attempts; route terminal-only; rework round 20.9m |
| reviewer r1 [review-188-test-wait] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.2 | 0.0 | - | route terminal-only |
| reviewer r2 [review-188-test-wait] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 3.2 | 28.8 | rework round | route terminal-only |
| reviewer r3 [review-188-test-wait] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.3 | 36.4 | rework round | route terminal-only |
| reviewer r4 [review-188-test-wait] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 0.0 | 43.2 | provider limit or slowness, rework round | route terminal-only; provider limit or slowness 24.6m; rework round 18.5m |
| reviewer r5 [review-188-test-wait] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.4 | 0.1 | rework round | route terminal-only |
| critic | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 3.7 | 38.5 | rework round | 2 attempts; route terminal-only |

Estimate vs actual: time 180m vs 176.9m wall; lines 300 vs 775; weight 3 vs 3; review rounds 5
