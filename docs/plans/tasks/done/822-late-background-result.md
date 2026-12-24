---
title: "822: a background result that settles as the turn ends stays undelivered"
status: "done"
current_gate: "complete"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: M
weight: 3
estimate_time: "2h"
estimate_lines: 140
estimate_rationale: "M by one delivery race, one close hook, and one small Client test guard; weight 3 for two owners, focused tests, and the joint contract check."
---

# 822 - Late background result at turn close (card 503)

## Goal

A background result that settles while its turn is closing, after the runner's
last flush check, is delivered once and wakes the session once, for every way
the turn ends (answer, Stop, failure, parked). A turn stopped by the user keeps
today's documented kept-delivery retry. Also make the joint background wire test
fail loudly in CI when the sibling Agent package is missing, and name the
gateway background-command exception in the gateway contract.

## Locked decisions and scope

- Reuse `BackgroundResultDeliveryService`'s existing pending queue/retry and
  the existing turn-close hooks; no timer and no second delivery queue.
- Delivery stays idempotent by `message_id` and by the durable record, so a
  restart or a settlement racing the close never produces a second entry or a
  second wake; a second flush delivers nothing.
- Stop keeps its documented behaviour: `SessionStopCoordinator` retries the
  kept delivery after the stop releases the session (existing test and
  contract).
- No runtime, Test Home, or provider call is started for this task.

## Reference map (repository-relative)

- `agent/lib/interfaces/runtime/background_result_delivery.dart` - the one delivery owner and its pending retry.
- `agent/lib/engine/runtime/runner_stream_coordinator.dart` - the last machine-entry check before the answer ends.
- `agent/lib/interfaces/runtime/session_turn_executor.dart` - the turn close finally and its hooks.
- `agent/lib/interfaces/runtime/session_run_orchestrator.dart` and `session_background_wake.dart` - the turn-close hooks and delivery retry seam.
- `agent/lib/interfaces/runtime/session_stop_coordinator.dart` - the documented Stop kept-delivery retry.
- `client/test/joint/background_tool_wire_test.dart` - CI skip/fail for the missing Agent package.
- `agent/lib/interfaces/platforms/sanad_gateway/AGENTS.md` - the gateway contract exception.
- `docs/technical/background_tools_runtime.md` - the runtime contract updated here.

## Gates

### G0 - Failing test first
- [x] A red test settles the task between the runner's last pending check and the turn close (`a result settling while the turn closes is delivered once and wakes once`, red before the change).

### G1 - Close delivers owed results once
- [x] The turn-close path retries pending delivery after the run is released, covering answer, failure, and parked, while Stop keeps its existing retry.
- [x] The delivery retry handles an in-flight round that left a pending entry behind (settlement and close together).
- [x] Green: focused delivery/second-entry tests and Stop/Send now tests.

### G2 - Small guards and contracts
- [x] `background_tool_wire_test.dart` fails when `CI=true` and the Agent package is missing; skips otherwise.
- [x] Gateway AGENTS.md names `SanadGatewayBehavior.backgroundToolCommands` as the accepted-command exception.
- [x] `docs/technical/background_tools_runtime.md` and the owning AGENTS docs state the turn-close delivery rule.

### G3 - Verification and archive
- [x] Focused tests with durations, `fvm dart analyze`, `agent/test/guards` in the foreground.
- [x] Landing checks: changed-package guards, `check_plan_numbers.rb`, `check_done_gates.rb plan/252-background-tools` and `main`.
- [x] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Local commit; no push, no PR, no attribution lines, no tracker.

## Acceptance Criteria

- [x] A result settling after the last runner flush check is delivered once and wakes once when the turn closes.
- [x] No double delivery over a restart or when settlement and close race; a second flush delivers nothing.
- [x] The joint wire test never skips silently in CI with a missing Agent package.
- [x] The gateway contract names the one background-command exception.

## Definition of Done

- [x] Red-first tests pass; analyzer clean; guards and landing checks pass.
- [x] Owning docs updated in the same change.
- [x] Local commit only.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 49.7 | 6.4 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-822-late-background-result] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 5.1 | 0.0 | - | route terminal-only |
| reviewer r1 [review-822-late-background-result-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 7.1 | 0.0 | - | route terminal-only |

Estimate vs actual: time 120m vs 63.6m wall; lines 140 vs 770; weight 3 vs -; review rounds 2
