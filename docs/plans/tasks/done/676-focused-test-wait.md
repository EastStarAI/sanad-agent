---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 220
estimate_time: 3h
estimate_rationale: "S by one admission owner plus one small queue gate and the runner's Client preparation; weight 3 because the admission math is safety-critical and the behavior needs injected-clock proof in three suites."
---

# Focused Test Wait Behind the Landing Queue

## Goal

A focused `sanad-dev test` run starts within seconds while a landing
(`sanad-dev test-queue`) job runs, without stopping a running test, lowering the
machine's safe memory reserve, or starving either side. A wait message names
what the run waits for and for how long. A Client focused run in a fresh
worktree prepares missing or stale generated localizations before waiting.

## Problem

Focused runs on a busy machine waited minutes for a 4-55 s test. Evidence from
`~/.sanad/dev/test-runner/runs.jsonl` (queue on, limit 3): `wait_ms` 571370,
90585, 180687, 270915, 120582 and 150585, while waits with no landing job were
about 100 ms. The steps match the admission backoff of 2+4+8+16+30... s.

## Proven Cause

Memory is the denying budget, and the holder is the landing job's admission
lease.

- `~/.sanad/dev/test-admission/ledger.json` at diagnosis held one reservation:
  `test-queue-48-...`, kind `client`, 4 cores and 4 GiB, owned by the running
  queue job 48 (`admission granted cpu=7 memory=4982162063 ...
  granted_cpu=4 granted_memory=4294967296` in its job log).
- The same sample read 10 cores, 16 GiB, load 2.52 and 6.53 GiB available
  memory; the 20% reserve is 3.44 GiB. CPU budget = 10 - 3 - 4 = 3, so an Agent
  run (1 core) is not CPU-denied. Memory budget = 6.53 - 3.44 - 4 = below zero,
  so the run is denied with `memory-exhausted`.
- The budget moves during a lease: the waits ending at 01:34 and 01:48 were
  admitted while queue jobs 46 and 48 still held their lease, so the machine's
  real headroom recovered. The focused backoff (up to 30 s) samples that
  recovery coarsely.
- Queue jobs 46/47 also hit `memory-pressure-2`, so the pressure veto can add
  to the same wait; it never replaces the reservation charge proven above.

## Locked Decisions

- D1: The safe memory reserve (`max(2 GiB, 20%)`) and the cost table stay
  unchanged. Nothing over-commits the admission budget.
- D2: The landing suite yields new shard starts while a focused admission is
  pending, bounded per job, so already-running shards drain and free real
  memory but no running test is stopped. After the bound the queue resumes, so
  a focused run that can never fit cannot starve landing.
- D3: A waiting focused run retries on a short capped backoff (1 s doubling to
  3 s) instead of the queue's 2-30 s ladder, so it catches the window the yield
  creates. Its pending ticket is still retained, so FIFO fairness is unchanged.
- D4: The wait reason travels in the existing status `message` field and the
  invoking CLI prints it with elapsed and the 10-minute limit. No new status
  schema.
- D5: Before admission, a Flutter package with `l10n.yaml` regenerates its
  localizations only when generated outputs are missing or older than the
  package's own inputs, using `fvm flutter gen-l10n` in that package directory.
  No generated file is copied from another checkout.
- D6: Queue on and limit 3 stay machine settings; no real long wait or load is
  used in tests.

## Gates

### G0 - Discovery and plan

- [x] Record the evidence, the denying budget, and the lease holder.
- [x] Write this plan and its `docs/llms.txt` line.

### G1 - Focused retry and wait message

- [x] Red tests first, with an injected clock and sleep: a denied focused wait
      samples at 1, 2, 3, 3... s and reports the reason with elapsed and limit.
- [x] The holder writes the current reason into the status `message` whenever
      it changes; the CLI prints it once per change and every 30 s.
- [x] The CLI keeps printing the slot wait with its elapsed time.

### G2 - Landing suite yields to a waiting focused run

- [x] Red tests first, with an injected ledger, clock and sleep: the shard gate
      pauses while another admission is pending, resumes when it clears, and
      stops at its bound.
- [x] `TestShardExecutor` waits on an injected start gate before each plan.
- [x] The queue passes a gate that watches the shared ledger for pending
      requests other than its own lease, bounded per job.
- [x] Already-started shards always drain; no process is signalled.

### G3 - Client localizations before the wait

- [x] Red tests first: missing outputs generate; stale outputs generate; fresh
      outputs skip; a failed generation fails fast with its output tail.
- [x] The holder runs it for a Flutter package with `l10n.yaml` after the path
      lock and before admission, so a compile failure never follows a long wait.

### G4 - Verification and delivery

- [x] Analyzer clean in `scripts/sanad_dev/`.
- [x] Focused suites and the package guard tests run; durations recorded.
- [x] `docs/qa_maintenance/local_test_queue_qa.md` and
      `scripts/sanad_dev/AGENTS.md` updated where the durable behavior changed.
- [x] Latest local `main` merged, tree clean, branch pushed to `gitlab`, and
      `REPORT.md` written to the out-dir.
- [x] Plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Acceptance Criteria

- [x] Given a landing lease of 4 GiB and a sample that leaves no memory budget,
      when a focused run waits, then the queue starts no new shard while the
      focused request is pending (bounded), and the focused run retries within
      3 s and is admitted once the budget recovers.
- [x] Given a focused request that never fits, when the yield bound expires,
      then the landing suite resumes and completes; the focused run keeps its
      place and its own 10-minute bound.
- [x] Given an Agent focused run and a queue lease, then CPU is never reported
      as the denier while the CPU budget fits; the message names the memory
      reason.
- [x] Given a Client package with missing or stale `app_localizations*.dart`,
      when `sanad-dev test` runs, then localizations are generated from this
      checkout's ARB sources before any admission wait; fresh outputs cause no
      regeneration.
- [x] No test is removed, skipped or weakened, and the stored queue settings
      are unchanged.

## Definition of Done

- [x] Analyzer clean; focused suites green; guard results recorded including
      any pre-existing failure.
- [x] Documentation updated: `scripts/sanad_dev/AGENTS.md` §12 and
      `docs/qa_maintenance/local_test_queue_qa.md`.
- [x] No secrets, no absolute paths, no attribution lines, no tracker writes.
- [x] `REPORT.md` records cause, change, before/after wait, durations and
      follow-ups.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
