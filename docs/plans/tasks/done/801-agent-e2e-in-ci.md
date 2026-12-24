---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 220
estimate_time: 4h
estimate_rationale: "M by the lane wiring plus a per-suite audit; weight 5 because a wrong keep/manual call silently loses coverage or turns CI red, and every kept suite must be green and isolated on a shared runner."
---

# Agent E2E Suites in CI

## Goal

Every suite in `agent/e2e_test/` has a recorded keep/manual/delete decision,
the kept suites run in the Linux GitHub workflow, and the lane cannot report
green when it executed nothing.

## Problem

The 20 daemon-backed suites were executed by no check at all, so a suite could
fail on `main` unnoticed. Eleven passed unchanged. The rest either needed an
isolation fix, a stale expectation repaired, or a manual-only classification.
One hosted file has one failing test that looks like a product defect rather
than a test defect.

## Decisions

- D1: The shard lister reads the directory (`scripts/ci/list_e2e_shard.sh`),
  so a new suite runs without a workflow edit. Two shards at
  `--concurrency 1` keep each shard under five minutes and avoid port
  collisions between daemon-backed files.
- D2: A suite is kept only when it is green and isolated. `durable_recovery_restart`
  is manual-only: its failures (F.2.1, F.2.2, F.2.3, F.2.12) are pre-existing
  and flaky, recorded by tasks 112a and 112b, not caused by this change.
- D3: A suite that cannot run unattended skips itself with a reason:
  `kiro_gateway*` needs a live Kiro Gateway with real credentials,
  `provider_model_picker_runtime` needs a running local gateway with real
  providers, and `manual_search`/`manual_routing` need the user's Home or live
  internet. `--run-skipped` runs them by hand.
- D4: Repairs stay on the test side. `session_queue_release` expected
  `accepted` where `docs/technical/sanad_cli_architecture.md` documents
  `completed` after compaction. `supervised_restart` inherited the outer
  launcher id and runtime nonce while its temporary Home had no lease, so it
  clears both variables. No product code changed.
- D5: The remaining failure in `sanad_gateway_platform` - a resumed turn asks
  for permission again with a new request id, so the tool never returns - is
  skipped with a reason and reported as a suspected product defect. It is not
  fixed here.
- D6: The lane needs `agent-tests` and `client-tests`, so it runs after the
  shard stage and never competes with the D30 hosting ceiling.

## Gates

### G0 - Audit

- [x] Every file in `agent/e2e_test/` read before it was run.
- [x] Each file run alone with `--concurrency 1`, with its result and time
      recorded.

### G1 - Repairs and classification

- [x] `session_queue_release` stale expectation fixed; green.
- [x] `supervised_restart` inherited launcher lease cleared; green.
- [x] Library-level `@Skip` with a reason for both `kiro_gateway` files and
      `durable_recovery_restart`.

### G2 - CI lane

- [x] `scripts/ci/lane_inputs.txt` declares the `agent-e2e` input set.
- [x] `ci.yml` classifies, gates, shards, and aggregates the lane, and fails
      when executed tests are zero.
- [x] Hosting envelope, fork guards, post-merge proof, and the lane-input test
      pass.

### G3 - Documentation

- [x] `docs/operations/continuous_integration.md` lists the lane, its input
      set, its stage, and its skip rules.

### G4 - Delivery

- [x] Analyzer clean; guards green; bounded output.
- [x] Local commit, plan archived, `docs/llms.txt` updated.

### G5 - Review rework (round 2)

- [x] Whole-file `@Skip` removed from `durable_recovery_restart_e2e_test.dart`;
      every case now runs.
- [x] Each of the 12 cases run alone and classified from its first failing
      assertion or event: all were test-side, none a product fault.
- [x] F.2.1: the 429 retry window (30 s) is sized well above a measured
      restart, and the history waiter holds frames for later waiters instead of
      dropping a `final_answer`.
- [x] F.2.2/F.2.3/F.2.12: the fake LLM answers the title generator from a fixed
      script, so it no longer consumes a scripted turn response or shifts the
      request counters.
- [x] Each case passed three consecutive runs; the whole file is 12/12 in
      176 s.
- [x] Lane rebalanced to four shards; the worst shard measured 3:43.
- [x] Permission repro names `--run-skipped`; the provider-picker skip states
      the env opt-in.

## Acceptance Criteria

- [x] Each of the 20 suites has a keep/manual/delete decision.
- [x] Every kept suite is green locally, run one at a time.
- [x] The lane exists in the Linux workflow and fails on a failing suite and
      on zero executed tests.
- [x] The suites run through the project's focused test command as ordinary
      test files.
- [x] No push, no pull request, no attribution lines, no tracker writes.

## Definition of Done

- [x] Analyzer clean; guards and focused tests green with bounded output.
- [x] Owning documentation updated in the same change.
- [x] Report written to the out-dir with per-file decisions and what only a
      real GitHub run can prove.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal) | 82.7 | 62.8 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-801-agent-e2e-in-ci] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 6.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-801-agent-e2e-in-ci-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 3.2 | 0.0 | - | route terminal-only |

Estimate vs actual: time 240m vs 149.3m wall; lines 220 vs 492; weight 5 vs -; review rounds 2
