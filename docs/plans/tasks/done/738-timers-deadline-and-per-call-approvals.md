---
title: "252e: agent-chosen timers, card deadlines and per-call approvals"
status: "todo"
current_gate: "none"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
depends_on: "252ab"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: S
weight: 5
estimate_time: "3h"
estimate_lines: 260
estimate_rationale: "M by files with the companion tool; weight 5 because a wrong timer or approval rule could stop a command or run it twice."
---

# 252e - Timers, deadlines and per-call approvals

## Goal

The agent chooses per call whether and when a tool moves to the background and
when it must be stopped; it can list, read and stop its background work; and approvals serialize per
call, not per session, with an approved call running exactly once.

## Locked decisions and scope

- Reserved arguments `background`, `background_after_ms` and `timeout_ms` are read and
  stripped by a shared wrapper before the tool runs; a tool never receives
  them. Specs advertise them through their `execution` defaults (the same map
  that carries `restart_replay_safe`).
- Owner decision (card 281): `background` false, `background_after_ms` 30000,
  `timeout_ms` optional with no default limit. `background: true` wins over
  `background_after_ms`, which is then ignored. Out-of-range values are clamped
  and the result says so; never a refusal. Names and descriptions are copied
  literally from the plan's appendix "Texts the model reads".
- No automatic end for a waiting card. Only a `timeout_ms` given by the model
  ends a question or secret card, as **cancelled**. A permission card has no
  time limit; the wait for approval is not counted in `timeout_ms`.
- The unused bridge timeout values (24 h, 1 h, 60 s) are removed, not applied.
- One companion tool `background_task` (`list`, `output`, `stop`; no `wait`).
- Approval waits are serialized per call (an approval key), not per session, so
  one backgrounded permission never blocks another call's permission.
- After approval the call runs exactly once: `ensureAuthorized` stays before
  execution, and the rule for what happens after an approval (execute in place,
  never re-request, never re-run) is locked in this task.
- `BaseTool` gains an opt-in `backgroundCapable` beside `restartReplaySafe`; a
  tool that does not opt in behaves as today.

## Reference map at head (repository-relative)

- `agent/lib/capabilities/tools/system/shell_execute_tool.dart:68,93,120-122,127-129,159-163` - timeout, authority stamp, authorize-before-execute.
- `agent/lib/interfaces/runtime/platform_runtime_bridge.dart:208-211,244,258-261,293` - declared timeout, unused wait, platform-only timeout.
- `agent/lib/capabilities/runtime/interactive_user_input.dart:22,54,69` - 24h constant, checkpoint, bridge await.
- `agent/lib/capabilities/permissions/permission_manager.dart:57-67,151,166,199-220` - serialization and request.
- `agent/lib/capabilities/tools/base_tool.dart:16,28` - opt-ins.
- `agent/lib/capabilities/tools/runtime/spec_backed_tool.dart:19-20` - spec execution map.

## Gates

### G1 - Arguments and defaults
- [x] **Red:** the wrapper strips the three arguments; spec defaults apply; `background: true` starts at once and ignores the wait; a wrong value is clamped with a note; an explicit value wins; a tool that does not opt in is never moved.
- [x] **Implement:** the wrapper, the defaults, the opt-in.
- [x] **Green:** the wrapper test and the spec test.
- [x] **Commit:** `feat(252e): let the agent choose background timers`.

### G2 - Move and end
- [x] **Red:** T1 moves the call, a given `timeout_ms` ends it with `timedOut`, without it nothing ends the call, a completed call before T1 is unchanged, and a tool-side timeout and the task deadline never both fire. Evidence (round 2): a wall-clock step forward, a step back, and a step during an approval pause never move the deadline or the move; four injected-clock tests in `background_tool_timers_test.dart`.
- [x] **Implement:** the timers on the task record. Each task keeps a monotonic budget (`Stopwatch`, stopped while it waits for an approval) and every timer is armed from it; `deadline_at` stays recorded information for the Client and the durable row.
- [x] **Green:** the timer test file.
- [x] **Commit:** `feat(252e): apply background deadlines`.

### G3 - Waiting cards and companion tool
- [x] **Red:** a question or secret card with a given `timeout_ms` is cancelled at that time, without it the card stays; `background_task` lists, reads and stops only tasks of its own conversation, and a repeated unchanged read says that the result arrives by itself.
- [x] **Implement:** the optional card time and the companion tool over the registry.
- [x] **Green:** the interactive test and the companion tool test.
- [x] **Commit:** `feat(252e): let the agent follow its background work`.

### G4 - Per-call approvals
- [x] **Red:** two calls with pending approvals are not serialized against each other; the same call's answer applies once; an approved call executes exactly once.
- [x] **Implement:** the per-call approval key and the post-approval execute rule.
- [x] **Green:** the permission manager test.
- [x] **Commit:** `fix(252e): serialize approvals per call and run once`.

### G5 - Verification and archive
- [x] Analyzer and focused tests pass through `sanad-dev test`; archive the file.
- [x] **Commit:** `docs(252e): archive the task`.

## Acceptance criteria

- [x] The tool never sees the reserved arguments.
- [x] A waiting card moves to the background and never blocks the turn.
- [x] One backgrounded permission does not block another call.
- [x] An approved call runs exactly once.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) → 411a17e1-393e-4c59-b1fa-88575db044ed (terminal) | 90.5 | 44.7 | provider limit or slowness, rework round, unclassified | attempt 1: 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal); attempt 2: 411a17e1-393e-4c59-b1fa-88575db044ed (terminal); attempt 3: 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal); cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; route terminal-only; provider limit or slowness 2.5m; rework round 41.3m; unclassified 0.9m |
| reviewer r1 [review-738-timers] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 29.3 | 0.0 | - | route terminal-only |
| reviewer r1 [review-738-timers-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.4 | 0.3 | unclassified | route terminal-only |

Estimate vs actual: time 180m vs 141.2m wall; lines 260 vs -; weight 5 vs -; review rounds 2
