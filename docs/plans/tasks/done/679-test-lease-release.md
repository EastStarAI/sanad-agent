---
title: "Task 679 — Test lease release while the workload still runs"
description: "Fix the shared test runner fixture that made the detached-descendant lease test flaky: macOS ps -E hides the environment of Apple system binaries, so the fixture's detached /usr/bin/perl child was invisible to the holder probe."
status: done
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 25
estimate_time: "3h"
estimate_rationale: "S by one test-fixture change with no production code; weight 3 because a wrong lease release admits a second workload over live focused work, and the cause took a kernel-behavior investigation before the small fix."
---

# Task 679 — Test lease release while the workload still runs

## Goal

The named test `limit 1: killing the invoking CLI keeps the slot while a detached
descendant with closed pipes outlives the direct child` proves the holder keeps
its ledger reservation and slot until the workload tree is gone, and it stops
being flaky for a fixture reason.

## Locked decisions and scope

- **Recorded defect.** REVIEW-3 and CRITIC-2 on card 188: the test failed 2 of 3
  runs on `main` `8cb01796`, and once more in this session, at
  `CLI death must not release the holder reservation` with an empty ledger.
- **Cause (measured, not guessed).** macOS `ps -E` does not print the environment
  of Apple platform binaries. A detached `/usr/bin/perl` child therefore never
  carries the workload marker in the listing, even while it is alive as a session
  leader. A Dart, `flutter_tester` or `node` process does carry it; a re-signed
  copy of `/bin/sleep` also does, which isolates the discriminator to the
  platform-binary signature rather than the path or the listing width. The child
  was not read between fork and exec (it ran for seconds), the listing is not
  width-truncated (`-ww`, and the full command line was present), and the child
  does not change its environment.
- **Real workloads are not affected.** The holder starts `fvm`, and the tree
  under a real run is Dart/Flutter SDK and Node binaries, which expose the
  marker; only the fixture's Perl carrier was invisible.
- **Fix is the fixture, no production code.** Perl keeps doing `setsid` and
  closed pipes, then execs a Dart sleeper that publishes readiness; the direct
  child waits for that readiness before ending, so the probe can never run while
  only the hidden Perl image exists. The test also checks the detached PID is
  alive before killing the CLI.
- Local mode: no `gh`, no tracker writes, push only to `gitlab`.

## Gates

### G0 — Discovery
- [x] Reproduce the flaky failure on `main` (one failing run, empty ledger, reason `CLI death must not release the holder reservation`).
- [x] Measure which processes hide their environment from `ps -E` (perl, sh and sleep hidden; dart, flutter_tester, node and a re-signed sleep visible).

### G1 — Fixture fix
- [x] Replace the detached Perl sleeper with Perl `setsid` plus `exec` of a Dart sleeper that writes its PID.
- [x] Wait for the sleeper's readiness inside the fake workload before it prints `end`, closing the fork-before-exec window.
- [x] Assert the detached descendant is alive before the invoking CLI is killed.
- [x] No production file changed.

### G2 — Verification and delivery
- [x] The named test passes 10 consecutive runs.
- [x] The whole runner suite (25 tests, 109 s) and the ledger/admission suites (33 tests, 18 s) pass concurrently; `fvm dart analyze` is clean (2 s).
- [x] Merge the latest local `main`, commit, and push to `gitlab` only.
- [x] Move this file to `docs/plans/tasks/done/` and add its `docs/llms.txt` line.

## Acceptance Criteria
- [x] Given the detached descendant is alive and invisible to no probe, when the invoking CLI is killed, then the slot and the ledger reservation stay held.
- [x] Given the workload tree has fully ended, when the probe runs, then the slot and reservation are released and the next run is admitted after the first record's end.
- [x] Given ten consecutive runs, when each completes, then the named test is green every time.

## Definition of Done
- [x] Analyzer and focused tests pass; no new warning.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 16.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 180m vs 16.4m wall; lines 25 vs 775; weight 3 vs -; review rounds 0
