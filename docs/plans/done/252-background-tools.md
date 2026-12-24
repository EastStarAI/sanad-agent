---
title: "Plan 252: Background Tools"
description: "One background state for any long tool: a call that starts in or moves to the background gets an immediate first entry in history ('running in background, id X'), the model keeps working in the same turn, and the real result arrives later as a second entry that either joins the running turn at its next safe point or wakes an idle session. Adds agent-chosen time-to-background and tool timeouts, user Send-to-background and per-tool cancel controls, non-blocking interactive cards without answer deadlines, a session-scoped task record for restart, and a Background tasks tab."
status: "completed"
current_gate: "Delivered"
priority: "normal"
depends_on: "Plan 619 (context compaction as a first-class operation). It reaches main before this plan starts; this plan reuses its per-session decision chain, its cancellation-owner pattern and its wire-compatibility rule. No other plan."
related_to: "docs/technical/communication_protocols.md; docs/technical/background_terminal_task_runtime.md (historical contract, superseded by this plan); docs/plans/54-durable-background-terminal-tasks-and-session-wakeups.md (history, not the design)"
issue: "https://github.com/EastStarAI/sanad-agent/issues/252"
---

# Plan 252: Background Tools

## 1. Goal and scope

Any tool call that can take time can run in the background and come back. The
owner's card (252) asks for one background state for any long tool, timers
chosen by the agent, user controls in the tool row, question/permission/secret
cards that stop blocking the conversation, a queued message that reaches the
model together with a finished tool result, restart behaviour per tool kind,
and the foundation of a right panel with a Background tasks tab.

Three card-267 answers are already decided by the owner and are not
re-litigated here: Stop leaves background tasks running; the Background tasks
list is one place listing every task of the conversation, each with a stop
icon; on a phone that list is a bottom sheet.

Out of scope: Conversation details, the file tree and the file viewer as
panels; process adoption after a restart; a model-invocable "background" tool;
ordering against the notifications plan (a separate ordering study).

## 2. The two-entry model

1. A call that starts in, or moves to, the background immediately produces its
   first entry in history: the call's tool result saying it runs in the
   background with its task id. The model goes on in the same turn, may start
   more tools and may end its turn.
2. When the call ends, is cancelled, times out or is answered, the real result
   enters history as a second entry. A running turn takes it at its next safe
   point; an idle session is woken with a new turn. The first entry is never
   rewritten.

The second entry is a machine-origin message, not the user's words: it is
excluded from the steer authority note, from root-user/last-user/title/search/
fork classification, and is wrapped to the model as untrusted tool output. A
permission answer stays the permission manager's decision, never a user text
message.

## 3. Locked decisions

1. **Two entries, one call.** The first entry is the call's only tool result;
   the second is a machine-origin history message. No provider ever sees two
   results for one call id.
2. **No new tool status.** Background is metadata on the same running call;
   terminal outcomes stay `done | error | cancelled | timedOut | interrupted`
   (`ToolTerminalStatus`).
3. **The record belongs to the session, not the run.** `session_work_items`
   allows one active row per session, `session_runtime_notices` is one row per
   session and `suspended_checkpoints` rows are deleted on Stop, so none can
   own several background tasks. A session-scoped `background_tool_tasks` table
   plus one repository is the durable owner, and a daemon registry owns the
   live work.
4. **Globally unique task id.** A UUID, never a per-session counter, because
   `messages.message_id` is globally unique and history replacement throws on
   duplicate ids.
5. **Exactly once by identity.** The second entry is persisted with the
   deterministic message id `background:<taskId>`; history replacement aligns
   by `message_id`, and a retried delivery appends through the same in-memory
   root input instead of inserting a row behind the runner's back.
6. **Stop leaves background tasks running** (owner, card 267). Stop cancels the
   turn; each task is cancelled by its own control (the x in the tool row, the
   stop icon in the panel).
7. **A running task holds the queue unless it started with `background: true`.**
   `awaiting_user` tasks never hold it; Send now releases the hold without
   cancelling the task.
8. **Three keys** (owner, card 281): `background` (default false, starts in the
   background at once), `background_after_ms` (default 30 seconds) and the
   optional `timeout_ms` (no default limit). Nothing ends by itself: a command
   runs until it ends or is stopped, a waiting card stays until it is answered,
   closed or stopped. The exact texts are in the appendix "Texts the model reads".
9. **Restart interrupts, never adopts.** A background command is terminated
   from its stored fingerprint and reported interrupted.
10. **Additive protocol only.** Old Client/new Agent and new Client/old Agent
    stay compatible; `protocolVersion` stays `v1`.
11. **Delegated runs stay foreground** (task 805, owner decision 485). A turn
    started by `sanad run` (`run_command: true`) or a `delegate_task`
    sub-runner never moves calls to the background by argument, timer, or move
    request, and omits `background`, `background_after_ms`, and
    `background_task` from its tool schemas while keeping `timeout_ms`. The
    marker is per-turn only, survives queueing, promoted steers, Send now and
    restarts, and leaves later owner turns in the same conversation with the
    full feature.
    Before this branch the model was never offered `background`, `background_after_ms` or `timeout_ms`: parent runner and compaction callers projected raw tool schemas instead of resolved spec schemas.

## 4. Shared background rule

A call is backgrounded when the registry takes its future and the task owns a
`RunCancellationScope` registered through `RunCancellationScope.register`. The
task is registered in the session's busy set so `isSessionBusy`, the snapshot
and Stop see it, and its record is written to `background_tool_tasks`
(`running` or `awaiting_user`). The runner receives the synthetic first result,
appends it to live history and continues. The execution backend's process
cancellation moves from the run scope to the task scope; a run-scope
registration cancels the task while it is still foreground and is released on
the move.

On a terminal outcome the registry writes the terminal record and delivers the
second entry:

- **Turn running:** append to the runner's live history inside the per-session
  decision chain (`SessionStopCoordinator.serializeSessionOperation`) at the
  pre-request safe point or after a response. Never through the steer channel's
  user-authority note, never as an owner command.
- **Session idle:** create the wake turn with the result and the queued head
  folded into its **root input** - not `promoteQueuedWorkItemToPendingSteer`,
  which returns `staleOwner` when no work item is active. A turn root can carry
  both messages, so one request contains the result and the user's message.
- **Several results together:** coalesce per session into one wake or one safe
  point, one message per task, completion order.
- **Compaction in flight:** deliver inside the chain after the compaction
  commit (or honour its `source_history_revision` fence), never into a history
  being replaced.

Delivery checks the deterministic message id first; the record becomes
`delivered` after the append. A crash between append and the delivered update
replays the same id, so it is idempotent.

## 5. Reuse from Plan 619

Directly reusable: `SessionStopCoordinator.serializeSessionOperation` as the
one per-session decision chain (already used by Send admission, Send now and
pending-steer commands); `RunCancellationScope.register`; the
`ManualOwnerProjection.update` non-work-item owner seam when a snapshot needs
the background state; the interactive-wait preservation path
(`_tryPreserveInteractiveWait`); the legacy-event-plus-additive-status wire rule
and the single Client status enum; and, if 619b1s/619b1p land first, their
promoted-steer handoff and runner continuation instead of a reimplementation.

## 6. Task map

Each task is one write and review cycle on its own branch cut from the plan
branch and merged back into it. Its frontmatter carries size, weight, time,
line ceiling and rationale; its final gate archives its own file.

| Task | Scope | Depends on |
|---|---|---|
| [252ab](../tasks/done/736-record-registry-detach-first-entry.md) | Record, registry, detach, first entry, fixed 30s move | none |
| [252gj](../tasks/done/737-additive-contract-and-controls.md) | Additive wire block, capability, two requests, Client controls | 252ab |
| [252e](../tasks/done/738-timers-deadline-and-per-call-approvals.md) | Three background keys, companion tool, per-call approvals | 252ab |
| [252cd](../tasks/done/739-second-entry-delivery.md) | Second entry: running turn, idle wake, queue rule, exactly once | 252ab |
| [252i](../tasks/done/740-client-two-appearances.md) | Timeline two appearances, machine row not a user bubble | 252gj, 252cd |
| [252f](../tasks/done/741-restart-reconciliation.md) | Restart reconciliation per tool kind | 252cd |
| [252k](../tasks/done/742-right-panel-foundation.md) | Right panel foundation, Background tasks tab, bottom sheet | 252i |
| [252l](../tasks/743-live-acceptance.md) | Live acceptance matrix and full suites | all |

**Start order.** 252ab first. After it, 252cd and 252e can run together, and
252gj can run beside 252cd (252gj and 252e both touch the runtime bridge, so
they never run together). 252i and 252f can run together after their
dependencies. 252k after 252i, 252l last.

**Excluded:** 252h (Client pinned cards) runs as its own task on main now and is
not part of this plan.

## 7. Parallel groups

- **Group 1:** 252ab.
- **Group 2:** 252cd, 252e (and 252gj beside 252cd, not beside 252e).
- **Group 3:** 252i, 252f.
- **Group 4:** 252k.
- **Group 5:** 252l.

No task exceeds weight 5. The critical path is 252ab -> 252cd -> 252i -> 252k
-> 252l.

## 8. Verification

Per task: the owning analyzer plus the focused tests named in its gates, run
through `sanad-dev test`. 252l runs the full suites and the live matrix on a
Test Home of the merged plan branch, with both skew directions. The wire
contract is proven by a joint test running the real Agent producer into the
real Client mapper; no generated golden or checked-in fixture is added.

## 9. Acceptance criteria (global)

- [x] A tool that moves to the background returns a first entry naming its task
      id, and the model continues in the same turn.
      Proof: `agent/test/engine/runtime/background_tool_detach_test.dart`
      "a call moved at T1 survives Stop and dies on its own cancel" (first entry
      contains the task id; the batch returns so the model goes on);
      `live-839-background-retest` E1.
- [x] The finished result appears as a second entry exactly once, during a turn
      or by waking an idle session.
      Proof: `agent/test/interfaces/runtime/background_result_delivery_test.dart`
      "a delivered task is never delivered again" and "after a restart";
      `agent/test/interfaces/runtime/background_second_entry_turn_test.dart`
      "an idle wake runs a real provider turn for the finished result" and
      "a result settling during the final answer continues the turn";
      `live-839-background-retest` E1, E7.
- [ ] A queued user message and a finished result reach the model in one
      request, result first. Open; the live acceptance row is in
      `docs/plans/tasks/743-live-acceptance.md` (capture one provider request
      with the queued result first).
- [x] A pending question/permission/secret card never hides the composer; it
      waits until answered, closed or stopped, never on a deadline.
      Proof:
      `client/test/widget/conversations/pending_interactive_cards_test.dart`
      "keeps composer visible and usable with $kind card";
      `agent/test/engine/runtime/background_tool_detach_test.dart` "a task
      waiting for the user releases its hold"; `live-276-background-phone` C2;
      `live-839-background-retest` E4.
- [x] Stop leaves background tasks running; the tool-row x and the panel's stop
      icon cancel exactly one task each.
      Proof: `agent/test/engine/runtime/background_tool_detach_test.dart`
      "a call moved at T1 survives Stop and dies on its own cancel";
      `agent/test/engine/runtime/tool_background_registry_test.dart` "the
      tool-row x cancels exactly the named call" and "list Cancel is scoped to
      the named session"; `live-276-r4-background-desktop` D5;
      `live-839-background-retest` E7.
- [x] A restart terminates a background command from its fingerprint and
      delivers one interrupted entry; it never adopts a process.
      Proof: `agent/test/interfaces/runtime/background_task_restart_reconciler_test.dart`
      "a running record with a fingerprint is terminated and gets one
      interrupted entry"; `live-276-r4-background-desktop` D3, D4.
- [x] The tool appears where it started or moved and where it ended or was
      answered, for the user and for the model, and the first appearance is
      never rewritten.
      Proof: `client/test/widget/terminal_tool_tile_test.dart` "machine
      background result renders as a system row, never a user bubble, and
      leaves the first row unchanged"; `client/test/unit/models/canonical_event_test.dart`
      "the second entry settles the moved row in place and folds once";
      `agent/test/interfaces/runtime/background_result_delivery_test.dart` "the
      committed second entry is published live with its history identity";
      `live-276-r4-background-desktop` D1; `live-839-background-retest` E4.
- [x] Old Client/new Agent and new Client/old Agent both stay usable.
      Proof: `client/test/joint/background_tool_wire_test.dart` "an old Client
      shows the first entry and answers its cards against the new Agent", "a
      new Client hides background controls for an Agent that does not advertise
      them", and "an old Client parser resolves the same fields with the
      block"; `agent/test/interfaces/platforms/sanad_gateway/background_contract_test.dart`
      "an old Agent without the capability stays readable";
      `client/test/unit/services/device_capabilities_test.dart` "background
      tools capability parses its tool list strictly".

## 10. Owner decisions

The owner closed the last choice (cards 252, 281, 485): tools run in the
foreground unless the model asks for the background or 30 s pass; delegated
runs and sub-agents get no background.

Closed by the card or the owner: the two appearances (card), the agent chooses
the durations (card), the defaults (technical), Stop scope (card 267), the
restart behaviour (technical), and the Background tasks list, its stop icon and
its bottom sheet (card 267).

## 11. Status

Delivered. Every product task in section 6 is complete; 252l's live acceptance
file stays open in `docs/plans/tasks/`. The live reports are
`live-276-r4-background-desktop`, `live-839-background-retest`, and
`live-276-background-phone`. Criterion 3 (a queued user message and a finished
result in one request, result first) stays open and is carried by the live
acceptance rows in `docs/plans/tasks/743-live-acceptance.md`: no test or live
report captures that provider request yet. The known second permission ask after
restart is not fixed here; the resumed-ask repair is tracked separately on
card 532. 252h stays separate on main.

## Appendix: texts the model reads

### Parameters (shell first, then every backgroundCapable tool)
- `background` (boolean, default false): "Start in the background now and return at once: for a server, a watcher, or work whose result you do not need now. Its result arrives here by itself when it ends." All three references have this switch. With true, background_after_ms is ignored, never refused.
- `background_after_ms` (integer, default 30000, clamped 1000..600000): "How long this reply waits for the command, in milliseconds. If it is still running after that, it continues in the background and its result arrives here when it ends. Use a higher value only when you can do nothing useful without the result."
- `timeout_ms` (integer, optional, no default limit): "Optional. Stop the command after this many milliseconds in total, in the background too. Leave it out unless the command must be stopped; a command without it runs until it ends or is stopped."
- Added to the tool description: "A long command moves to the background by itself. Never add &, nohup or sleep, and never check repeatedly whether it has finished."
- Question, secret and permission cards: background_after_ms for question and secret (default 30000), no automatic end for any of the three; the card waits until it is answered, closed or stopped. Waiting for approval is never counted in timeout_ms.

### Rules
- One unit, milliseconds, in both names. A value out of range is clamped and the result says so; never a refusal.
- timeout_ms <= background_after_ms: the call simply ends in the foreground.
- Queue: a task holds the queued message unless the model started it with background true (server, watcher, result not needed). Send now stays visible on the queued message in every case. This replaces the plan's rule about finite deadlines.
- The user can move a running call with the button at any time; the timer moves it otherwise; the model chooses the timer.

### What the model receives
- Move: partial output, then "Still running in the background as task <id>. The result will arrive in this conversation by itself. Do not wait, sleep or check for it. Go on with work that does not depend on it, or end your reply; you will continue when it arrives."
- End: a machine entry with task id, command, state (finished, failed, timed out, cancelled by the user, interrupted by a restart), exit code, duration and output. Timed out adds: "It may have had effects already; check them before running it again."
- One companion tool, `background_task`: action `list`, `output` or `stop`, and `task_id`. No `wait` action, because waiting in a loop is the most frequent trouble in the references. After two unchanged `output` calls the answer repeats that the result arrives by itself.

### Where
- 252ab: the move text and the end entry. 252e: parameters, clamping, defaults, companion tool. 252cd: machine origin of the end entry.
- A spec test fixes the exact texts, and the live task 252l counts repeated checks and sleeps with two real models.
