---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 240
estimate_time: 75m
estimate_rationale: "M by one Client parser field, one service gate, one bridge wiring, and the owning docs; weight 3 by the red-first matrix at the real service plus two package analyzers and guards."
---

## Goal

A desktop or phone Client shows an Agent notification only on the device the Agent addressed: the device that started the conversation decides first, every other device is left alone until the 90-second escalation, and an instruction that names no device still reaches everyone.

## Locked Decisions and Scope

1. **Decision carrier: the existing `target` field.** `NotificationPayloadComposer.composeDispatch` already writes `target` on every step (`client_instance` for the origin step, `account` for immediate and escalation), and `docs/technical/communication_protocols.md` §7.9 already obliges a Client to ignore a `client_instance` instruction that does not name it. No new protocol event, no additive field, and no Agent, relay, or cloud-server change is needed; the Client simply stops ignoring the field it already receives.
2. **The Agent is already right.** `notification_policy.dart` plans origin-first and `notification_dispatcher.dart` arms exactly one 90-second timer; its existing tests already prove points 1 and 2 at that boundary (`a reachable origin is dispatched once and arms one timer`, `the 90-second expiry fans out to the account exactly once`, `resolution 10 seconds in prevents the fan-out and withdraws`, `an unreachable origin reaches the account immediately`, `a missing origin reaches the account immediately`, `a CLI origin reaches the account immediately`). No duplicate green dispatcher test was added for those; one new dispatcher test guards the identity continuity the Client dedupe depends on.
3. **The gate runs before dedupe.** The service drops another instance's instruction before `EventDeduplicator.shouldProcess`, so an ignored origin step never consumes the ask identity and the later `account` escalation of the same ask still displays. This ordering is itself covered by a test.
4. **Fail open on anything unreadable.** A missing target (older Agent), an unknown scope, a `client_instance` target with no id, and a Client that does not know its own instance id all display, so no notification is lost in either direction of the version skew.
5. **Withdrawal is unchanged.** `notification.withdraw`, resolved and terminal-session handling, and `onNotificationsDisabled` stay as they are; a device that never showed an identity simply drops its withdrawal.
6. **Out of scope:** the Agent dispatcher, `onNotificationsDisabled` (owned by `fix/823-muted-notification-withdraw`), the cloud server and relay, the browser worker's closed-tab copy (the relay resolves a push target), and any second timer in the Client.

## Gates

### G0 - Record
- [x] Write this task file.

### G1 - Red tests
- [x] Point 1 at the real `NotificationService`: another instance's instruction is not shown; the same ask's later account escalation is; this instance's instruction is shown at once; an answer before the escalation shows nothing; and a step suppressed on screen or by the replay window does not consume the ask, while a shown ask and a replayed ask after a restart stay silent.
- [x] Point 2 at the real `NotificationService`: an account step from an unattached origin is shown on every device at once.
- [x] Point 4 at the real `NotificationService` and the real parser: no target, an unknown scope, an id-less `client_instance`, and an unknown own instance id all still display, and the legacy identity fields an older Client reads survive.
- [x] The tests fail for the expected reason before the implementation: both files failed to load on the missing `clientInstanceId`, `targetScope`, and `suppressedOtherTarget` members.

### G2 - Implementation
- [x] `NotificationPayload` parses `target` (`scope`, `client_instance_id`) additively and answers whether it is addressed to a given instance.
- [x] `NotificationService` takes the Client instance id, drops another instance's instruction before dedupe with its own display outcome, and leaves every other decision and the withdrawal path untouched.
- [x] `NotificationBridge` supplies the registered instance id.

### G3 - Documentation
- [x] Correct the state-table row in `client/lib/features/notifications/AGENTS.md` and add the addressing rule to its pipeline ownership.
- [x] Correct `docs/technical/desktop_background_and_system_tray.md` §7.4 with the addressing step and its dedupe order.
- [x] Update `docs/llms.txt` for this task record and archive the task.

### G4 - Verification
- [x] Affected suites of both packages with durations, both analyzers, both `test/guards`, and the root landing checks: round 1 client `notification_payload_test` + `notification_display_matrix_test` 52 tests 6.5s, the six other `NotificationService` suites 96 tests 7.8s, client guards 32 tests 6.1s; agent `test/interfaces/notifications` 106 tests 9.9s, agent guards 43 tests 12.8s; round 2 (G5) repeats the client side. Both analyzers clean; `check_plan_numbers` and `check_done_gates main` pass.

## Acceptance Criteria

- [x] Given a conversation started from attached instance A, when the ask dispatch arrives at instance B, then B shows nothing until the 90-second escalation, and an answer before it shows nothing.
- [x] Given a step nobody saw (on screen, another target, replay window), when its 90-second escalation arrives after the window hid or the connect happened, then it displays once.
- [x] Given an ask that was shown, when its escalation or a reconnect replay arrives, then it is never shown twice, also after a restart.

### G5 - Round 2 (review repair)
- [x] Red first: the suppressed-origin-then-escalation and live-escalation-after-connect transitions failed on the real service before the fix.
- [x] One owner of "already shown": the identity is claimed only by the step about to be presented, with the durable ask record as the same claim across a restart.
- [x] A one-shot `escalation`/`immediate` step bypasses the post-connect replay window from the existing `step` token; the `origin` step keeps it. No new timer.
- [x] The second review blocker is left unchanged: the coordinator settled it (the deployed relay parses `target`, routes `client_instance` to that instance, fans `account` out, and sends withdrawals silently).
- [x] Round 2 verification: the two core suites 57 tests 4.5 s, the nine affected suites 132 tests 15.9 s, client guards 32 tests 15.4 s, `fvm flutter analyze` clean, `check_plan_numbers` and `check_done_gates main` pass.
- [x] Given no origin device (command line, schedule) or an unattached origin, when the ask dispatch arrives, then every Client displays it at once.
- [x] Given an older Agent that sends no target, when its dispatch arrives, then it is displayed.
- [x] Given a newer Agent and an older Client, then no field the older Client reads changed and its notification still displays.
- [x] Given a resolved ask, then the withdrawal rules are unchanged.
- [x] Automated coverage proves the above at the real service and the real parser.

### G6 - Round 3 (review repair, owner card 513)
- [x] Merged `main` first; the only conflict (`docs/llms.txt`) kept main's 826/831/829 entries and the 828 entry.
- [x] Red first: `an answer retires the exact ask even if it was never shown` failed on the real service before the fix. A withdrawal now retires that exact ask identity whether or not it was shown (superseding the "never shown" clause of Locked Decision 5), so a late copy cannot ring while a newer ask keeps its own identity and stays eligible.
- [x] Red first through the real `NotificationBridge` composition (`notification_bridge_persistence_test.dart`): a desktop restart inside the 90 seconds found no persisted ask (`Expected: contains 'ask-1' Actual: <null>`). The bridge now reads and writes the durable ask record on every platform, not only mobile push, so desktop matches the phone.
- [x] The third review point (the OS showed it but the acknowledgement was lost) is left unchanged.
- [x] Round 3 verification: the display matrix 40 tests 4.5 s, the eleven affected suites 175 tests 70.1 s, the bridge persistence test 1 test 26.4 s, client guards 39 tests 19.1 s (177 s queue wait), `fvm flutter analyze` clean, `check_plan_numbers` and `check_done_gates main` pass.

## Definition of Done

- [x] Red-first tests observed failing, then passing.
- [x] `client` focused tests with durations and `fvm flutter analyze` pass; `agent` notification suite and `fvm dart analyze` pass.
- [x] `test/guards` of both packages, `ruby scripts/ci/check_plan_numbers.rb`, and `ruby scripts/ci/check_done_gates.rb main` pass.
- [x] Owning docs match the code; no runtime, environment, or Test Home was started.
- [x] Task file moved to `docs/plans/tasks/done/828-origin-device-first.md`, `docs/llms.txt` updated, one local commit, no push, no PR, no tracker.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
