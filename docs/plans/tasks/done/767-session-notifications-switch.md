---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 340
estimate_time: 150m
estimate_rationale: "M by one switch crossing the session model, the preferences transport, and the right panel with its tests; weight 5 for the details, connector, and cubit tests plus the analyzers and guards."
---

## Goal

The Conversation details view carries one Notifications switch that turns this
conversation's Agent notifications on or off, follows the conversation to every
device, and starts off for a conversation `sanad run` created.

## Locked Decisions and Scope

1. One switch row `Notifications` in the Conversation details tab, on the dock
   and on the phone sheet, in the row style that is there; 48 px touch target on
   the phone. A short line under it only when it is off: no notifications from
   this conversation; permission requests still show inside the app.
2. It shows the value that comes with the session (absent = on) and follows
   `session_updated`, so a second device changes it too. It sends only
   `notifications_enabled` through the existing `updateSessionPreferences`
   path: no new request, cubit, or store. It moves at once and goes back with the
   existing error message when the Agent refuses or does not answer.
3. Old Agent: the row is hidden, gated by a new `session_notifications_v1`
   Agent capability. The missing answer was rejected as the signal because a
   null reply also means disconnected or timed out, so it would wrongly disable
   the row, and the row would stay enabled until the first failed attempt. The
   capability is one line in the Agent's advertised capabilities and one parsed
   flag in the Client.
4. No row for a new conversation that has not been created yet (no selected
   session).
5. It never overrides the device's own notification settings; the off line
   promises nothing beyond this conversation.
6. Value owner: `Session.notificationsEnabled` reads
   `metadata.notifications_enabled != false` (absent or non-boolean = on), and
   `notifications_enabled` joins the Client-owned metadata keys applied from
   `session_updated`.
7. Failure: the switch is applied optimistically to the Session projection,
   then reverted to its exact previous raw metadata value; the existing error
   text of the failed preferences request is shown through `ToastUtils`.
8. Texts in `en` and `ar` through the Client localization files.
9. Out of scope: a schema migration, a new request or event, a new cubit or
   store, changes to the ask card or attention mark, and edits to the right
   panel registry and tab strip (shared with `feat/742-background-tab`).

## Gates

### G0 - Task record
- [x] Write this task file with the locked decisions and commit it alone.

### G1 - Red tests (failing first, one named contract each)
- [x] `session_test.dart`: absent, non-boolean, `true`, and `false` metadata values read on, on, on, off.
- [x] `session_cubit_test.dart`: a `session_updated` carrying `metadata.notifications_enabled` moves the switch (a second device), and a later one moves it back.
- [x] `device_conversation_commands_test.dart`: a notifications-only request sends only `notifications_enabled`, and a null reply throws.
- [x] `session_messages_cubit_notifications_test.dart`: the switch moves before the answer, goes back to its exact previous value on a refusal, and leaves the existing error text.
- [x] `conversation_details_tab_test.dart`: on and off from the payload, the off line only when off, Arabic RTL, phone sheet, and no row without a value.
- [x] `conversation_details_connector_test.dart`: the row is hidden when the Agent does not advertise the capability, and a tap sends only the key.
- [x] `device_capabilities_test.dart` and the Agent's `capabilities_loader_test.dart`: the capability is advertised and parsed, absent = unsupported.

### G2 - Implementation
- [x] `Capability.supportsSessionNotifications` parsed from `session_notifications_v1`; the Agent advertises it.
- [x] `Session.notificationsEnabled` and the owned metadata key.
- [x] `SessionCubit.applySessionNotificationsEnabled` moves one conversation in every projection and returns the replaced raw value.
- [x] `SessionMessagesCubit.setNotificationsEnabled` sends the one key and reverts on failure.
- [x] The transport chain carries the optional `notificationsEnabled` field; no other payload key is added.
- [x] The switch row in the details tab and its connector wiring, with `en`/`ar` texts.
- [x] Round 2 repair (review): the coordinator serializes requests per conversation and restores the Agent-confirmed value (last report or acceptance), so a burst ends on the last choice when accepted and on the confirmed value when refused; `_projectSession` returns the matched session on the non-selected, non-cached path; the phone target test measures the InkWell.

### G3 - Documentation
- [x] `docs/technical/communication_protocols.md` §7.13 records the capability and the Client row behavior.
- [x] `docs/llms.txt` gets the archived task line.

### G4 - Verification and delivery
- [x] Focused tests for every changed package, `fvm flutter analyze` (pub get and gen-l10n first), `fvm dart analyze`, guards with durations.
- [x] Landing checks from the root with `LC_ALL=en_US.UTF-8`: `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main`.
- [x] Merge the latest `main`, archive this file to `docs/plans/tasks/done/`, commit, no push and no PR.

## Acceptance Criteria

- [x] Given a selected conversation with no stored value, when the details view opens, then the Notifications switch is on; with `notifications_enabled: false` it is off and the off line shows.
- [x] Given the switch, when it is toggled, then exactly one `update_session_preferences` request carrying only `notifications_enabled` is sent, and the switch has already moved.
- [x] Given a refused or unanswered request, then the switch returns to its exact previous value and the existing error text is shown.
- [x] Given another device changed the value, when `session_updated` arrives, then the switch follows it.
- [x] Given an Agent without `session_notifications_v1`, then no row is shown.
- [x] Given no selected conversation, then no row is shown.
- [x] Given the phone sheet, then the switch has a 48 px touch target and Arabic renders RTL.
- [x] Given both notification layers, then the device settings are untouched and the off line promises nothing else.

## Definition of Done

- [x] Every acceptance criterion is covered by a focused test that fails without the change.
- [x] `fvm flutter analyze` and `fvm dart analyze` are clean and the guards pass, with durations recorded.
- [x] The owning documentation is updated in this branch.
- [x] This task file is archived to `docs/plans/tasks/done/` with its `docs/llms.txt` line.
- [x] No push, no PR, no tracker update, no runtime started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 70.0 | 8.5 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-767-session-notifications-client] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 7.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-767-session-notifications-client-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 2.9 | 0.0 | - | route terminal-only |
| live | unknown | 0.0 | 0.0 | - | route unknown |

Estimate vs actual: time 150m vs 81.8m wall; lines 340 vs 956; weight 5 vs -; review rounds 2
