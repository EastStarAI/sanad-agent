---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_time: 100m
estimate_lines: 220
estimate_rationale: "M by two small owners (dispatcher withdrawal and preferences envelope) plus their focused tests; weight 3 for the focused suites, analyzer, and guards."
---

## Goal

Two leftovers of the per-conversation notification switch (card 411, from
card 403) are closed:

1. Turning a conversation's notifications off withdraws a notification shown
   before the Agent restarted, on every device that got it, if the ask still
   waits. Card 511 excludes interrupted MCP elicitations: their old
   notifications are dismissed by hand.
2. One `update_session_preferences` that changes the model and the switch
   together answers with the updated conversation data, not only the route.

The Agent decides; the Clients follow. No cloud-server change and no
`client/` change.

## Locked decisions and scope

1. **Durable source is the suspended checkpoint.** An unresolved ask is already
   stored as an `awaiting_permission` row in `suspended_checkpoints` with its
   `session_id`, `request_id`, `tool_name`, and payload. The withdrawal identity
   is derived from it with the existing `NotificationAsk.eventIdFor`
   (`session_id + request_id`), so no notification table is added. A new table
   would only repeat data that row already owns.
2. **Withdrawal stays account-scoped.** The existing withdraw instruction
   already targets the account, so a device that got the notification before
   the restart is reached without knowing which device it was.
3. **The in-memory `_retired` set still prevents double withdrawal.** A durable
   ask already withdrawn in this process is skipped, and turning the switch
   back on never resends.
4. **The combined answer stays `session_preferences_updated`.** The route event
   is the durable route transition and must keep its event id; it gains the
   stored `metadata` when the switch was part of the same update, because that
   event is the command's only answer and Clients project the switch from
   `metadata.notifications_enabled`.
5. **Scope:** only `agent/` and its documentation. No runtime, no Test Home, no
   real Home, no cloud server, no `client/`.

## Gates

### G0 - Task record
- [x] Write this task file with the locked decisions.

### G1 - Red tests (failing first, one named contract each)
- [x] `notification_dispatcher_test.dart`: a restarted dispatcher (empty memory)
      withdraws an ask passed as durable, with the derived event id and reason
      `notifications_disabled`; a key already retired is not withdrawn twice.
- [x] `run_session_permission_projection_test.dart`: with an
      `awaiting_permission` suspended checkpoint stored for the conversation
      and a dispatcher that remembers no ask, switching off publishes one
      withdrawal for `eventIdFor(sessionId, requestId)` and keeps the
      checkpoint.
- [x] `run_session_permission_projection_test.dart`: one update carrying
      `model` and `notifications_enabled` answers `session_preferences_updated`
      whose payload carries the stored `metadata.notifications_enabled`.
- [x] `platform_runtime_bridge_notification_test.dart`: the real elicitation
      producer stores only its withdrawal identity, deletes it when the ask
      ends, and withdraws account-wide on live mute without closing the ask.
      Startup discards leftover identities without sending withdrawals or
      removing answerable checkpoints.
- [x] `run_session_permission_projection_test.dart`: the route-only answer is
      unchanged, and the combined route+switch answer uses the session
      projection, including a legacy string `allow_all_tools`.

### G2 - Implementation
- [x] `NotificationDispatcher.onNotificationsDisabled` also withdraws durable
      asks supplied by its caller, skipping keys already retired.
- [x] `applySessionNotificationPreference` derives those asks from the
      session's suspended checkpoints (identity from request id, kind from the
      stored tool name and payload) and passes them on off.
- [x] `buildSessionPreferencesEnvelope` adds the session projection to the
      `session_preferences_updated` payload when more than the route changed,
      keeping the route event id and the route-only payload.

### G3 - Documentation
- [x] `docs/technical/communication_protocols.md` §7.13 states the restart-safe
      withdrawal source and the combined answer's metadata.
- [x] `docs/llms.txt` gets the archived task line.

### G4 - Verification and delivery
- [x] Focused suites with durations, `fvm dart analyze`, `agent/test/guards`.
- [x] Landing checks: `ruby scripts/ci/check_plan_numbers.rb` and
      `ruby scripts/ci/check_done_gates.rb main` from the root with
      `LC_ALL=en_US.UTF-8`.
- [x] Archive this file to `docs/plans/tasks/done/`, commit locally, no push,
      no PR, no tracker.

## Acceptance Criteria

- [x] Muting an ask that still waits withdraws its derived event id to the
      account, including an MCP elicitation while live or a durable ask after
      a restart. An MCP call interrupted by a restart is no longer answerable;
      startup deletes its leftover identity, and the user dismisses the old
      notification by hand.
- [x] Given no stored unresolved checkpoint, when the switch turns off, then
      only the in-memory asks are withdrawn as before.
- [x] Given one update carrying a model change and a switch change, then the
      `session_preferences_updated` payload carries the route transition and
      the session projection's `metadata` (a legacy string `allow_all_tools`
      included), while a route-only update keeps its payload unchanged.
- [x] Given a switch-only update, then `session_updated` still answers with the
      full projection, and given a route-only update, then the route event
      carries no metadata it did not change.

## Definition of Done

- [x] Every acceptance criterion is covered by a focused test that fails
      without the change.
- [x] `fvm dart analyze` is clean and the guards pass, with durations
      recorded.
- [x] The owning documentation is updated in this branch.
- [x] This task file is archived to `docs/plans/tasks/done/` with its
      `docs/llms.txt` line.
- [x] No push, no PR, no tracker update, no runtime started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
