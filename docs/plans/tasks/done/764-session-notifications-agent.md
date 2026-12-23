---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 240
estimate_time: 150m
estimate_rationale: "M by one metadata key crossing CLI creation, dispatch, preferences, and fork with their tests; weight 3 for the focused suite plus analyzer and guards."
---

## Goal

A conversation carries one `notifications_enabled` boolean in its session
metadata (absent = on). A conversation `sanad run` creates starts with it off and
is silent on every Agent notification path; the switch is read and written only
through the existing `update_session_preferences` / `session_updated` contract.

## Locked Decisions and Scope

1. One boolean in the session metadata, `notifications_enabled`; absent = on. No
   schema migration, no new request, no new event: it is read and written through
   `update_session_preferences` and `session_updated`.
2. A NEW conversation created by the `sanad run` command is created with
   `false`. Continuing an existing conversation with `sanad run --session` never
   changes its value; a session id that delegation allocated beforehand but that
   does not exist yet counts as new. Interactive CLI and TUI sessions stay on. A
   fork or a child of a conversation takes its value.
3. Off: the Agent sends no notification instruction for that conversation on any
   path (local, cloud, push) and starts no escalation timer: one check at the one
   owner, `NotificationDispatcher`. Turning it off withdraws the asks already
   shown, through the withdrawal that exists. Turning it on never sends an old
   ask again.
4. The ask card, the attention mark and every in-app state are untouched. The
   per-device settings stay above it: it can only silence.
5. An update that carries only this key gets a normal `session_updated` answer.

Out of scope: the Client switch (`client/` is untouched; only the wire is
documented), a schema change, a new request or event, and any change to the ask
card or the attention mark.

Card 371 (`fix/371-push-withdraw`) also adds a `NotificationDispatcher`
dependency to `SessionQueryHandler`. This task follows the same shape and keeps
the overlap to those constructor/wiring lines.

## Gates

### G0 - Task record
- [x] Write this task file with the locked decisions and commit it alone.

### G1 - Red tests (failing first, one named contract each)
- [x] `notification_dispatcher_test.dart`: off dispatches nothing and arms no timer; a shown ask is withdrawn and its timer cancelled on off; turning on does not resend it; another conversation is unaffected.
- [x] New preferences test: only `notifications_enabled` answers `session_updated` with `metadata.notifications_enabled`, persists it, and withdraws on off; an unknown-key-only update still answers nothing.
- [x] Creation seed test: a `sanad run` turn creates a session with `notifications_enabled: false` and the marker is not persisted; an interactive turn seeds nothing.
- [x] Continuation test: a run turn on an existing session contributes no `notifications_enabled`, so the stored value survives.
- [x] Fork test: the child carries the parent's value, and an absent parent value stays absent.
- [x] Restart test: a fresh dispatcher reads the durable value and stays silent.

### G2 - Agent implementation
- [x] One owner for the metadata key, the run marker, and the absent-means-on read.
- [x] `NotificationDispatcher`: one check before registering an ask, plus withdraw-on-off reusing the existing withdrawal.
- [x] `SessionQueryHandler.buildSessionPreferencesEnvelope`: accept, persist, and project the key; withdraw on off.
- [x] Creation seeds off only for a new session of a run turn; fork copies the parent value; DI wires the read.

### G3 - Documentation
- [x] `docs/technical/communication_protocols.md` gains the per-conversation switch wire for the Client task (request key, `session_updated` answer, defaults, inheritance).
- [x] `docs/llms.txt` gets the archived task line.

### G4 - Verification and delivery
- [x] Focused tests for every changed package, `fvm dart analyze`, `sanad-dev test -- test/guards` from `agent/` with durations.
- [x] Landing checks: `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main` from the root with `LC_ALL=en_US.UTF-8`.
- [x] Merge the latest `main`, archive this file to `docs/plans/tasks/done/`, commit, no push and no PR.

## Acceptance Criteria

- [x] Given a new `sanad run` conversation, when it is created, then its metadata holds `notifications_enabled: false`; an interactive CLI/TUI conversation holds nothing (on); a preallocated `--session` id that does not exist yet is created off.
- [x] Given an existing conversation, when `sanad run --session` continues it, then its stored value is unchanged (on stays on, off stays off).
- [x] Given a fork, when the child is created, then it carries the parent's value.
- [x] Given a conversation with off, when any ask is created, then no dispatch instruction is published and no escalation timer is armed on the local, cloud, or relay path, because the one check is at the dispatcher.
- [x] Given a shown ask, when the switch is turned off, then the existing withdrawal is published and the timer is cancelled; when it is turned back on, then nothing is published for that ask.
- [x] Given an update carrying only `notifications_enabled`, then `session_updated` answers with `metadata.notifications_enabled`; the ask card and attention mark are untouched.
- [x] Given an Agent restart, then the durable metadata still silences the conversation.

## Definition of Done

- [x] Every acceptance criterion is covered by a focused test that fails without the change.
- [x] `fvm dart analyze` is clean and the guards pass, with durations recorded.
- [x] The owning documentation is updated in this branch.
- [x] This task file is archived to `docs/plans/tasks/done/` with its `docs/llms.txt` line.
- [x] No push, no PR, no tracker update, no runtime started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 32.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-764-session-notifications] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 6.5 | 0.0 | - | route terminal-only |

Estimate vs actual: time 150m vs 41.9m wall; lines 240 vs 649; weight 3 vs -; review rounds 1
