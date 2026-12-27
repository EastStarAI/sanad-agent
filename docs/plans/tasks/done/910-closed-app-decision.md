---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 180
estimate_time: 45m
estimate_rationale: "S by one iOS native hold with RunnerTests and docs; weight 2 by the press-hold unit, simulator unit tests, and owed live phone proof."
---

## Goal

An Allow, Allow for this session, or Deny press on an iOS notification reaches
the Agent when the app is closed or suspended as well as when it is active: the
press holds the system completion handler and a background task until Dart
answers or opens, the bounded FIFO drops it, a 25 s limit passes, or the
background task expires, released exactly once in every path including engine
replacement. An ordinary tap keeps its immediate completion.

## Locked decisions and scope

- iOS only: `SanadPressHold` beside `SanadPushCore`, wired in `AppDelegate.swift`;
  Android is read-only (its action intents start `MainActivity` in the
  foreground, so the process is not suspended before Dart runs).
- 25 s hold limit: safely under the iOS background budget and above Dart's 15 s
  `MobilePushService.askWaitTimeout`, which stays unchanged.
- No new copy, screens, or Dart protocol change.

## Gates

### G0 - Discovery
- [x] Confirm Apple's documented background execution rule (completion handler
      ends background work; a background task is finite with an expiration
      handler) and the code gap in `didReceive` calling the handler at once.
- [x] Audit the other native notification completion handlers.

### G1 - Red tests and implementation
- [x] Red tests in `client/ios/RunnerTests/SanadPushCoreTests.swift` for
      acknowledged, FIFO-dropped, limit, expiration, and two concurrent presses.
- [x] `SanadPressHold` beside `SanadPushCore`, FIFO eviction release, bridge hold
      on custom actions only, ack/timeout/expiration/eviction release once.

### G2 - Verification and delivery
- [x] RunnerTests on a booted simulator (30 passed, 0 failed), simulator debug
      build, `client` test/guards, root landing checks.
- [x] Docs (`mobile_push_delivery.md`, notifications `AGENTS.md`), task moved to
      `done/`, `docs/llms.txt`, local commit only.

## Acceptance Criteria

- [x] Pressed Allow/Deny holds the system completion handler and a background
      task; an ordinary tap and dismissal keep immediate completion.
- [x] Release happens exactly once on acknowledgement, FIFO drop, 25 s limit, or
      background expiration, across engine replacement.

## Definition of Done

- [x] Analyzer/guards/landing checks and tests recorded; docs match code.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 16.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-912-press-hold] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.5 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 45.1m wall; lines 180 vs 402; weight 2 vs -; review rounds 1
