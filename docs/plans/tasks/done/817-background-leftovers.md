---
title: "817: background result leftovers before the live test"
status: "in_progress"
current_gate: "G0"
remaining_estimate: "100%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: M
weight: 3
estimate_time: "3h"
estimate_lines: 160
estimate_rationale: "M by the points that survive today's code; weight 3 because only the terminal-write delivery, the summary root-user predicate and the duplicate gateway path need code, each with one focused test."
---

# 817 - Background result leftovers before the live test

## Goal

Settle the seven open points from earlier background-result reviews (card 369,
plus two points of card 374) against the code as it is now: each point is
either already solved (with the commit or test that proves it), impossible
(with the reason), or repaired at the owner of its rule with one failing test
first. Points that would need a new product limit are described for the owner,
not invented.

## Locked decisions and scope

- Only `agent/` background-result code and the Client joint wire test.
- A point that is already solved or impossible gets its evidence in the task
  file and the report, and no code.
- A point larger than weight 3 is described and left, while the others go on.
- The Client waiting-card files (`pending cards`, `brain_activity_view`) belong
  to another writer and are not touched.
- No runtime is started for this task; live-only proof is listed in the report.

## Reference map (repository-relative)

- `agent/lib/interfaces/runtime/background_result_delivery.dart` - the one owner of the second entry.
- `agent/lib/engine/runtime/tool_background_registry.dart` - live tasks, holds and terminal records.
- `agent/lib/engine/runtime/machine_entry_appender.dart` - the runner-side safe-point queue.
- `agent/lib/interfaces/runtime/session_background_wake.dart` - the idle wake.
- `agent/lib/evolution/db/session_message_repository.dart` - the bounded status summary SQL.
- `agent/lib/evolution/db/message_history_identity.dart` - the machine-origin identity rule.
- `agent/lib/interfaces/platforms/sanad_gateway/sanad_gateway_behavior.dart` and `protocol/canonical_command_translator.dart` - the two background command paths.
- `client/test/joint/background_tool_wire_test.dart` - the joint wire contract.

## Points and verdicts

1. **Unbounded wake loop** - real gap, owner decision: nothing bounds a wake
   turn that starts another background call whose result wakes again. No
   counter or limit exists in the wake (`session_background_wake.dart` starts
   an ordinary turn) or the queue; Stop ends only the turn, and the plan keeps
   background tasks running across Stop, so their results wake again, and a
   Cancel is itself a terminal result. The user can only keep stopping turns
   and cancelling tasks. Smallest owner choice: make a machine-continuation
   wake ineligible for background moves (reuse `ToolsRegistry.backgroundToolsAllowed`
   with the existing `machine_continuation` metadata), or keep the capability
   and add a consecutive-wake budget. No limit invented here.
2. **Automatic compaction versus delivery** - cannot lose, double or misplace
   an entry: a running turn queues it in the runner (`MachineEntryTurnQueue`,
   `machine_entry_appender.dart`), outside the history a compaction replaces;
   automatic preflight compaction runs inside that same active turn
   (`runner_context_projector.dart` -> `runner_compaction_orchestrator.dart`),
   and the queue flushes at the next request safe point
   (`runner_stream_coordinator.dart:431`) with one continuation. Manual
   compaction is separately fenced by `isSessionCompacting`
   (`background_result_delivery.dart:188`) and retried on release. Automatic
   preflight does not set that flag, but it cannot run without an active
   runner, which is the path that never appends directly.
3. **Terminal record write fails twice** - real: the record was retried but
   its second entry was only delivered from `_settle`, so the result waited
   for a restart. Repaired in `ToolBackgroundRegistry`: the pending write keeps
   the settled call, and a later successful flush delivers it; the shutdown
   flush only persists.
4. **`markAwaitingUser` has no production caller** - already solved by task
   777 (`e38af89d5`): `interactive_user_input.dart:103` and
   `live_permission_admission.dart:26` call it, and the moved-approval timer
   test asserts `awaiting_user` releases the queue hold.
5. **Summary counts a machine entry as a root user** - real: the SQL
   `is_root_user` did not apply `MessageHistoryIdentity.isRootUser`'s
   machine-origin exclusion. Repaired in the summary SQL and proved by the
   SQL/decoded parity test.
6. **Two gateway paths for background and cancel** - real: the behaviour
   routes both to the runtime bridge while the translator still admitted them
   with no handler behind it. The translator entries are removed; the
   behaviour's `backgroundToolCommands` is the one owner, and the wire probe
   reads it.
7. **Joint wire test skipped on GitHub** - real: the Client lane does not
   prepare the Agent package. The smallest honest way is one `fvm dart pub get`
   step in `agent/` before the Client shard; added to `ci.yml` (4 lines). The
   test ran locally, 5 tests.

## Gates

### G0 - Discovery
- [x] Each point read against today's code and given one verdict.
- [x] The points larger than weight 3 are described instead of built (point 1).

### G1 - Terminal record retry delivers its entry (point 3)
- [x] **Red:** after two failed terminal writes, a later successful flush hands the task to the delivery owner (`a terminal record retried later still delivers its second entry`, red before the change).
- [x] **Implement:** keep the settle payload with the pending write and deliver it when the flush persists it; the shutdown flush only persists.
- [x] **Green:** `tool_background_registry_test.dart`, 25 tests, 4.3s.

### G2 - Summary root-user predicate (point 5)
- [x] **Red:** the SQL summary and the decoded summary disagree on a machine-origin row (`the bounded summary classifies a machine-origin result like the decoded history`, red before the change).
- [x] **Implement:** apply the same machine-origin exclusion as `MessageHistoryIdentity.isRootUser`.
- [x] **Green:** `session_status_projection_test.dart`, 12 tests, 2.9s.

### G3 - One gateway path (point 6)
- [x] **Red:** the translator no longer admits the two background commands.
- [x] **Implement:** remove the duplicate entries and keep the behaviour's runtime-bridge route as the single path; the wire probe reads that route.
- [x] **Green:** translator, background dispatch and background contract tests, 20 tests, 2.7s; the probe reports both commands accepted.

### G4 - Joint wire test in CI (point 7)
- [x] The smallest honest preparation is `fvm dart pub get` in `agent/` in the Client lane.
- [x] `ci.yml` gains that one step (4 lines); the joint test ran locally, 5 tests, ~5s.

### G5 - Points with no code (1, 2, 4)
- [x] Point 1 describes the unbounded wake and the smallest owner choice.
- [x] Point 2 records why automatic compaction cannot lose, double or misplace the entry.
- [x] Point 4 records the commit and tests that closed it.

### G6 - Verification and archive
- [x] Focused tests with durations, `fvm dart analyze`, `agent/test/guards` (43 tests, 28.1s).
- [x] Landing checks: `check_plan_numbers.rb` and `check_done_gates.rb` (plan branch and `main`) pass.
- [x] Documentation updated where the described behaviour changed.
- [x] Task file moved to `done/`.
- [x] **Commit:** `fix(817): settle the background result leftovers`.

## Acceptance Criteria

- [x] Every point has one verdict with evidence, not a restatement of the review.
- [x] Every code repair has a test that fails before it.
- [x] No new limit, setting or protocol field is invented.
- [x] The other writer's Client files are unchanged.

## Definition of Done

- [x] Analyzer and focused tests pass through `sanad-dev test`; guards pass with durations.
- [x] `docs/technical/background_tools_runtime.md` states the in-process delivery retry.
- [x] Local commit only; no push, no PR, no tracker.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4 (terminal) | 17.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-817-background-leftovers] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 9.1 | 0.0 | - | route terminal-only |

Estimate vs actual: time 180m vs 28.3m wall; lines 160 vs 362; weight 3 vs -; review rounds 1
