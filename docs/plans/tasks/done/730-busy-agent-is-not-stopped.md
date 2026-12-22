---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 120
estimate_time: "45m"
estimate_rationale: "S by extending the existing Agent health probe and its status/stop/restart callers; weight 2 by timeout/ownership safety tests."
---

# 730 — Busy Agent is not reported as stopped (card 322)

## Goal

When the recorded Agent process is alive and matches the recorded launcher lease
but answers `/health` slowly under load, `sanad-dev status` reports
`alive, did not answer in time` instead of `stopped` or `ownership conflict`,
and `sanad-dev stop` / `sanad-dev restart` retry the timed-out probe within one
bounded wait before refusing. A gone or foreign process stays reported and
refused with unchanged ownership safety.

## Locked decisions and scope

1. Extend `discoverAgentInstances` in `scripts/sanad_dev/lib/src/discovery/agent_discovery.dart`
   with optional `requestTimeout`, `retryWait`, and `timedOutPorts`; add no
   second probe implementation.
2. Default probe stays 150 ms with zero retry wait so closed/stopped scans stay
   fast. Body reads also share the timeout, and `timedOutPorts` records only
   ports that timed out (never connection refused, foreign 200, or 401).
3. `status` keeps the fast single probe and, when no matching Agent answered on
   a timed-out port, reports `alive, did not answer in time` only when the
   Home owner record matches the launcher lease (`launcher_id`, `runtime_nonce`,
   `agent_port`, `sanad_home`), the recorded PID is alive, and its command is an
   Agent daemon (`isAgentRuntimeCommand`). Cross-owned clients stay visible as
   conflicts.
4. `stop` (default discovery path) and `selectAgentInstance` (with
   `allowStartupGrace`, used by `restart`) retry timed-out ports within one
   shared 5 s bounded wait, with per-attempt timeout capped at 2 s, before
   running unchanged ownership validation.
5. Out of scope: weakening `assessRuntimeOwnership`, changing daemon `/health`,
   or starting/stopping/restarting any real runtime.

## Gates

### G0 — Task file
- [x] Write this task file before code edits.

### G1 — Red test with slow fake Agent
- [x] Reproduce the timeout bug against a slow loopback fake Agent HTTP server
      (response slower than 150 ms) and record the failing test output.

Evidence: `test/discovery/sanad_dev_home_discovery_test.dart` failed before the
fix (`Expected: an object with length of <1>, Actual: []`) because the 150 ms
probe swallowed the timeout on a 300 ms `/health` response.

### G2 — Minimal fix and owning doc
- [x] Extend `discoverAgentInstances`, `runtime_status.dart`,
      `runtime_stop.dart`, and `instance_selection.dart`.
- [x] Add focused tests covering slow alive Agent (`status`, `stop client`,
      `selectAgentInstance`/restart), gone PID, reused foreign PID, and
      foreign launcher identity.
- [x] Update `docs/technical/sanad_dev_runtime_ownership.md`.

### G3 — Verification and landing checks
- [x] Focused `scripts/sanad_dev` tests with durations and `fvm dart analyze`
      clean (`TMPDIR=/Volumes/Storage/development/.tmp-tests`).
- [x] `test/guards` / size guard and `check_plan_numbers.rb` +
      `check_done_gates.rb main` with `LC_ALL=en_US.UTF-8`.
- [x] Local commits only; no push, no attribution lines, no real runtime touched.

Evidence: `fvm dart analyze` clean (1.09s); 10 focused test files including
`sanad_dev_size_guard_test.dart` 99 passed (6.83s); `check_plan_numbers.rb` and
`check_done_gates.rb main` exited 0.

## Acceptance Criteria

- [x] A slow fake Agent (> 150 ms `/health`) causes the unpatched probe to
      return empty (red test captured before the fix).
- [x] `status` prints `alive, did not answer in time` for a timed-out Agent
      whose recorded PID is alive and matches the lease, and still prints
      `stopped` for a gone, reused, or foreign PID.
- [x] `stop` and `restart` selection succeed on the first try against a slow
      fake Agent within the single bounded wait, and still refuse gone or
      foreign runtimes.

## Definition of Done

- [x] Focused tests and analyzer pass with recorded durations.
- [x] `docs/technical/sanad_dev_runtime_ownership.md` updated.
- [x] Task plan stays in `docs/plans/tasks/` for coordinator landing/move.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 5.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-322-busy-agent] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.8 | 5.2 | provider limit or slowness, unclassified | route terminal-only; provider limit or slowness 4.9m; unclassified 0.3m |
| reviewer r2 [review-322-busy-agent] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 7.6 | 0.5 | provider limit or slowness, rework round, unclassified | cause retrying; route changed from a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol to 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash; route terminal-only; provider limit or slowness 0.3m; rework round 0.2m; unclassified 0m |

Estimate vs actual: time 45m vs 24.2m wall; lines 120 vs 838; weight 2 vs -; review rounds 2
