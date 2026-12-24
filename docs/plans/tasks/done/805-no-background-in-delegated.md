---
title: "805: No background tools inside a delegated run"
status: "completed"
current_gate: "G3"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: M
weight: 3
estimate_time: "45m"
estimate_lines: 120
estimate_rationale: "M across turn marker reuse, shared ToolsRegistry gate, BackgroundCallArguments projection/notes, ToolBackgroundRegistry allowMove guard, recovery reconstruction, and focused tests; weight 3 because schema projection, coordinator move gating, queue/restart preservation, and delegate_task sub-runner must agree."
---

# 805 - No background tools inside a delegated run

## Goal

Inside a turn started by `sanad run` or by `delegate_task`, no tool call moves
to the background by arguments, timer, or move request; it stays in the
foreground with `timeout_ms` still working. Tool schemas for that turn omit
`background`, `background_after_ms`, and `background_task`, and ignore those
arguments with the usual note if the model sends them anyway. Ordinary turns
(including a later owner turn in the same conversation) keep the full feature.

## Locked decisions and scope

- Reuse the existing per-turn `runCommandTurnMetadataKey` (`'run_command'`) in
  `agent/lib/interfaces/notifications/session_notification_switch.dart` (already
  sent by `sanad run` and stripped from durable session metadata by
  `LocalRuntimeOrchestrator.buildSessionMetadata`).
- Add one shared predicate `turnAllowsBackgroundTools(turnMetadata)` beside it,
  applied at turn entry in `LocalRuntimeCatalog.buildTools` and forced `false`
  in `DelegateTaskTool.executeResult`.
- `ToolsRegistry.backgroundToolsAllowed` is the single runtime decision shared
  by schema projection (`payloadSpecs` / `payloadSchemas` / `getSpec`),
  `background_task` availability, and `ToolExecutionCoordinator`'s split +
  `runOrMoveWhenPossible` calls.
- Keep edits in `tool_execution_coordinator.dart` and
  `session_recovery_restorer.dart` minimal to avoid conflicts with
  `fix/777-r5-answer-survives-crash`; do not edit `platform_runtime_bridge.dart`.
- `session_recovery_restorer.dart` restores `runCommandTurnMetadataKey` from
  `payload.session_metadata` so the marker survives a daemon restart.
- `payloadSchemas` projects resolved specs so providers actually see the
  wrapped schemas (with all three keys in ordinary turns and only `timeout_ms`
  in delegated turns).
- Out of scope: live runtime runs, older CLI protocol changes, Client changes.

## Gates

### G0 — Discovery
- [x] Reuse `runCommandTurnMetadataKey` (`'run_command'`) instead of adding a duplicate marker.
- [x] Trace CLI -> gateway/standalone -> queue -> restart recovery -> catalog -> registry -> coordinator -> `ToolBackgroundRegistry`.

### G1 — Failing-first tests
- [x] Add failing-first tests covering delegated call past move limit, ignored `background: true`, schemas in both turn kinds, restart and queue marker preservation, `delegate_task` production sub-turn through its own attached run scope, ordinary turn schema keys, queued-to-steer promotion and Send now marker survival, an unmarked app turn, and ordinary conversation still moving.

### G2 — Implementation
- [x] Add `turnAllowsBackgroundTools` beside `runCommandTurnMetadataKey`.
- [x] Gate `background`, `background_after_ms`, `toolDescriptionSuffix`, and `background_task` from `ToolsRegistry.backgroundToolsAllowed`, and expose `payloadSchemas` from `payloadSpecs`.
- [x] Keep `timeout_ms` working while `allowMove: false` in `ToolBackgroundRegistry.runOrMove`.
- [x] Pass `registry.backgroundToolsAllowed` from `ToolExecutionCoordinator` (minimal diff) and restore `runCommandTurnMetadataKey` in `SessionRecoveryRestorer._reconstructTurnRequest` (minimal diff) through the shared `runCommandMarkerInEventMetadata`; `SuspendedResumeService` reads the same durable marker for an answered card.
- [x] Set `subAgent.registry.applyBackgroundToolsAllowed(false)` in `DelegateTaskTool.executeResult` and attach a `RunCancellationScope` around `subAgent.sendMessage`.
- [x] Store each pending steer's own `run_command` marker in `session_pending_steers`, read queued work metadata on queue-to-steer promotion, and restore the marker into Send now durable event metadata and fresh-turn request metadata.

### G3 — Documentation and Verification
- [x] Update `docs/technical/background_tools_runtime.md` and `docs/plans/252-background-tools.md`.
- [x] Run focused tests, `fvm dart analyze`, `agent/test/guards`, `check_plan_numbers.rb`, and `check_done_gates.rb main`.
- [x] Move this task file to `docs/plans/tasks/done/805-no-background-in-delegated.md` and update `docs/llms.txt`.

## Acceptance Criteria
- [x] Given a delegated turn (`sanad run` or `delegate_task`), when a background-capable call runs past the move limit, then it stays in the foreground and completes only after the call returns (no task record written).
- [x] Given a delegated turn, when the model sends `background: true` or `background_after_ms`, then both are ignored, stripped from tool args, and reported with notes while `timeout_ms` still enforces a deadline.
- [x] Given an ordinary turn, tool schemas include `background`, `background_after_ms`, `timeout_ms`, and `background_task`; given a delegated turn, tool schemas omit `background`, `background_after_ms`, and `background_task` (keeping `timeout_ms`).
- [x] Given a `sanad run` turn followed by an owner turn in the same session, the marker belongs only to the turn and the owner turn gets full background support.
- [x] Given a queued `sanad run` turn or a daemon restart, the reconstructed turn request retains `runCommandTurnMetadataKey: true`.
- [x] Given a marked queued request promoted to steer and sent as a fresh turn via Send now, the turn keeps its own marker; an unmarked app message in the same conversation stays unmarked.
- [x] Given `delegate_task`, its production sub-turn runs with an attached run scope so `timeout_ms` deadlines and ignored-argument notes apply while background moves stay disabled.
- [x] Given an ordinary conversation turn, a call past the move limit still moves to the background.

## Definition of Done
- [x] Focused tests, analyzer, and `agent/test/guards` pass.
- [x] `docs/technical/background_tools_runtime.md` and `docs/plans/252-background-tools.md` updated.
- [x] Task plan moved to `docs/plans/tasks/done/805-no-background-in-delegated.md` and `docs/llms.txt` updated.
- [x] Committed locally on `fix/805-no-background-in-delegated` without push, PR, or attribution lines.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 8.4 | 0.0 | - | route terminal-only |
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 45.1 | 9.4 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-805-no-background-in-delegated] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 7.7 | 1.0 | provider limit or slowness | route terminal-only |
| reviewer r1 [review-805-no-background-in-delegated-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 9.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 73.4m wall; lines 120 vs 1778; weight 3 vs -; review rounds 2
