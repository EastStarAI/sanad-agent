---
title: "252cd: second-entry delivery - running turn, idle wake, queue rule, exactly once"
status: "done"
current_gate: "G6"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
depends_on: "252ab"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: M
weight: 5
estimate_time: "4h"
estimate_lines: 350
estimate_rationale: "M by files; weight 5 because a lost or duplicated second entry silently strands a turn, and the delivery path crosses the runner history, the queue and compaction."
---

# 252cd - Second entry delivery

## Goal

The finished background result enters history exactly once: at the next safe
point of a running turn, or by waking an idle session with the queued message
folded into the same request. Covers the idle wake and the queue rule (the
draft's separate 252d is merged here).

## Locked decisions and scope

- The second entry is a machine-origin history message. It must not carry the
  user's authority: `steerChannelNote`'s "direct instruction from the user"
  text must exclude it, and it is never stamped with the owner's
  `CommandAuthority`.
- Its origin kind is a first-class message field (the `display_kind` precedent)
  that only the delivery service can set, and it is excluded from root-user,
  last-user, title, search and fork classification. For the model it is
  wrapped as untrusted tool output.
- A permission answer stays the permission manager's decision; it is never
  turned into a user text message.
- Delivery appends inside the per-session decision chain
  (`serializeSessionOperation`) at the pre-request safe point or after a
  response. It never inserts a message row behind the runner: `_saveHistory`
  rewrites active rows and removes any `message_id` not in memory, so a
  crash-retry goes through the same in-memory root input.
- Exactly once: the message id is `background:<taskId>` with a globally unique
  UUID task id; the record becomes `delivered` only after the append; a retry
  with the same id is idempotent.
- Idle wake: the queued head is folded into the **root input** of the wake
  turn, not promoted through `promoteQueuedWorkItemToPendingSteer` (it returns
  `staleOwner` when no work item is active). Result first, then the message.
- Queue hold: a `running` task holds the drain unless the model started it with
  `background: true`; `awaiting_user` tasks never hold it. The task's second
  entry drains the queue. Send now releases the hold
  without cancelling the task, and the hold is visible in the queue UI.
- Compaction: a result arriving during compaction is delivered inside the chain
  after the commit or against its `source_history_revision` fence, never into a
  history being replaced.
- Interactive waits: entry two is the call's real outcome (executed, or
  denied/timedOut error), never "the answer"; the task is not `delivered` at
  the answer.
- v1: `delegate_task` is not background-capable (its sub-session is unlinked
  and cannot be recovered).

## Reference map at head (repository-relative)

- `agent/lib/engine/runtime/steer_coordinator.dart:13-20` and `agent/lib/engine/agent_runner.dart:557,1049,1327-1338` - authority note and safe points.
- `agent/lib/interfaces/runtime/session_stop_coordinator.dart:87-90,407-411,461,470-472,530-535,637-685` - decision chain, Stop, preserve.
- `agent/lib/evolution/db/runtime/queue_steer_promotion.dart:26-30,77-83` - promotion and `staleOwner`.
- `agent/lib/evolution/db/runtime/pending_input_repository.dart:18-45` - pending steer owner.
- `agent/lib/interfaces/runtime/session_run_orchestrator.dart:346-351,1068-1079,1125-1127,1129` - busy, turn complete, drain.
- `agent/lib/evolution/db/message_history_identity.dart:53-55,63-65,159,300-325` - root user, display kind, duplicates, persist.
- `agent/lib/engine/agent_runner.dart:561-565` - history save.
- `agent/lib/evolution/db/schema/compaction_schema.dart:41` - history revision fence.
- `agent/lib/capabilities/permissions/permission_manager.dart:166-190` - the permission decision owner.

## Gates

### G1 - Origin kind and authority exclusion
- [x] **Red:** a machine entry is not root user, not last user, not a title or search source, not a fork root; the steer note does not cover it; it reaches the model wrapped as untrusted tool output; a permission answer never becomes a user message.
- [x] **Implement:** the origin kind, the classification exclusions, the wrapping, the steer note update.
- [x] **Green:** the identity, title, search and steer tests.
- [x] **Commit:** `feat(252cd): give machine entries their own origin`.

### G2 - Running turn delivery
- [x] **Red:** a result arriving during tool execution and one arriving between steps each appear once in the next request; Stop leaves it; a retry adds nothing.
  - Repair note (review round 1): the claimed runner test was mocked-only and delivery inserted the entry straight into the live history, so during tool execution it sat between `assistant(tool_calls)` and its tool rows, and during the final answer it landed after the request was built with no next request. Was unticked; now repaired by queueing in the runner and flushing at the pre-request safe point with a continuation. Real runner tests: `agent/test/interfaces/runtime/background_second_entry_turn_test.dart`.
  - Repair note (review round 2): a pending entry was lost when Stop or Send now interrupted the turn before its safe point, because the discarded runner held the only queue and no Stop/close path re-scheduled the kept delivery. Unticked again; repaired by re-scheduling the kept delivery after the interrupted run is released (`BackgroundResultDeliveryService.scheduleKeptDeliveryRetry` from the Stop and Send now release paths), so it appends idle and wakes, or joins the successor turn.
  - Evidence: the Stop and Send now real-runner tests pass (both red before the fix: no later request carried the entry); the Send now request carries the steer user row before the machine entry, exactly one machine row in history, and the model answers the result. `background_second_entry_turn_test.dart` 6 tests pass, and the focused set runs 93 tests in 5.7s.
- [x] **Implement:** the delivery service in the decision chain.
- [x] **Green:** the runner and delivery tests.
- [x] **Commit:** `feat(252cd): deliver results into the running turn`.

### G3 - Idle wake and queue merge
- [x] **Red:** a queued message plus a finished task produce one request with the result first; the queue is held only by a running task that did not start with `background: true`; Send now releases without cancelling; a dev server started with `background: true` never holds.
  - Repair note (review round 1): the wake was admitted as a resume on a brand-new work item, so it threw without a checkpoint and blocked the session; the test mocked `startWake`. Was unticked; now repaired by running the wake as a fresh turn that skips the root commit. Real orchestrator test: `agent/test/interfaces/runtime/background_second_entry_turn_test.dart`.
- [x] **Implement:** the wake turn with the folded root input and the hold rule.
- [x] **Green:** the orchestrator tests.
- [x] **Commit:** `feat(252cd): wake the session with the result and the message`.

### G4 - Exactly once across a crash
- [x] **Red:** a crash between append and delivered replays to one row; two tasks finished together give two messages and one wake; delivered records never redeliver.
- [x] **Implement:** the idempotent delivery guard.
- [x] **Green:** the crash and coalescing tests.
- [x] **Commit:** `fix(252cd): make second-entry delivery idempotent`.

### G5 - Compaction and interactive edge cases
- [x] **Red:** a result during compaction is not swallowed; an answered card produces the real outcome entry, not the answer text as entry two.
- [x] **Implement:** the chain placement and the outcome rule.
- [x] **Green:** the compaction and interactive tests.
- [x] **Commit:** `fix(252cd): fence delivery against compaction`.

### G6 - Verification and archive
- [x] Analyzer and every focused file through `sanad-dev test`; archive.
- [x] **Commit:** `docs(252cd): archive the task`.

## Acceptance criteria

- [x] One result, one entry, one request, in both delivery paths.
- [x] The queued message never reaches the model before the result it was waiting for.
- [x] A task started with `background: true` never traps the queue.
- [x] Stop does not lose a delivered result.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 131.3 | 50.7 | provider limit or slowness, resources or environment, rework round, unclassified | 3 attempts; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 7.4m; resources or environment 0.3m; rework round 38.2m; unclassified 4.8m |
| reviewer r1 [review-739-second-entry] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 19.0 | 1.9 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 1m; unclassified 0.9m |
| reviewer r1 [review-739-second-entry-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 6.5 | 0.0 | - | route terminal-only |
| reviewer r1 [review-739-second-entry-r3] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 3.8 | 0.3 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.1m |

Estimate vs actual: time 240m vs 186.9m wall; lines 350 vs 2312; weight 5 vs -; review rounds 3
