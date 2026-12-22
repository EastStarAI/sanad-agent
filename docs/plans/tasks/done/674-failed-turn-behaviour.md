---
title: "460a follow-up (card 63) — Restore the old provider-failure behaviour; keep (a) Retry with a new message and (b) Retry always shown"
description: "Behavioural revert of 460a's turn closure for provider failures: the conversation parks as blocked/resumable with its runtime notice as before 280d8328, while Retry stays available and effective when a new message is queued and is always shown. Existing failed_turn rows stay display-only and stripped."
base_branch: main
merge_into: main
status: active
depends_on: []
size: M
weight: 5
estimate_lines: 320
estimate_time: 5h
estimate_rationale: "M by scope (one agent decision point, one admission guarantee, two client surfaces) and weight 5 by cross-side tests plus a legacy-history guard; the risk is durable state across cancel, retry and restart."
---

# 460a follow-up (card 63) — Restore the old failure behaviour

## Goal

After a terminal provider failure the conversation is parked exactly as before
460a (`280d8328`): a blocked/waiting durable work item, a resumable request and
the runtime notice with Stop/Retry. Two fixes stay: (a) a new message in that
blocked conversation cancels the failed request and starts a new one that carries it, and (b) Retry is always shown.
No new display-only `failed_turn` row is created, and rows already written stay
display-only and stripped from every provider request.

Merge target: `main`.

## Locked decisions and scope

From the study `REPORT.md` (same folder):

- Targeted behavioural revert, not a wholesale merge revert. Keep 460a's
  non-failure machinery (startup recovery extraction, duplicate-request guard,
  `SessionHistoryPageReader`, interrupted-tool resolution).
- Keep `message_history_identity.dart:63` (`isDisplayOnlyFailedTurn`) and its
  projection consumers; existing rows must never reach a provider request.
- The camelCase notice-action widening (`session_runtime_projection.dart:102`)
  is pre-existing (`8b1f6335`), not part of this task's regression.

Decisions in force (owner 12-19 and 12-22, Decision card 185; the rest closed by the coordinator):

- **O1 (owner):** the behaviour from before `280d8328` returns: a provider failure parks the conversation, with the
  old error card over the composer (Stop, Retry). Blocked is a state of the conversation.
- **O2 (owner, 12-22):** a NEW message sent while the conversation is blocked CANCELS the failed request and starts a
  new request that carries the new message. The failed request is not run again first, and the new message never waits
  in the queue behind it. The failed user message stays visible in the history, so the new request contains both; what
  the failed turn had already completed (tool results, partial text) is kept the way an interrupted turn keeps it.
  Pressing Retry WITHOUT a new message resumes the failed request as before 460a.
- **O2a:** messages already queued before the failure stay queued and keep their order; a new message then runs after
  them, all in new turns, the failed request cancelled once.
- **O3 (owner):** Retry is always shown while the conversation is blocked, for every failure class, and enabled
  whenever a resumable request exists. After a new message replaced the failed request its card disappears.
- **O4:** `failed_turn` rows already written stay, are stripped from every provider request, and render read-only.
- **O5:** after a daemon restart a blocked conversation is still blocked with its card, Retry works, and a new message
  follows O2 (in the old behaviour it queued forever; that is a defect, not something to restore).
- **O6:** provider failures create no new `failed_turn` rows.
- **O7:** 460b (card 65), its retry ladder and the provider-primary copy are not part of this task.

Out of scope: 460b's classification ladder, provider-primary copy, client-owned
action plan, and any change to the 460b branch; the pre-existing camelCase
hydration bug (card 65 G2); any edit to `~/.sanad`.

## Gates

### G0 — Discovery and re-pin

- [ ] Read `REPORT.md` and the owner item 0 in
      `orchestrator-checklist.local-mode-final.md`; confirm the
      decisions above against the code before editing.
- [ ] Re-pin `runner_recovery_coordinator.dart` terminal branch
      (`:852` now, `:821-843` before the merge), `session_turn_executor.dart`
      `:658`/`:677`, and the client surfaces (`failed_turn_tile.dart:35`,
      `turn_replay_actions.dart:27`, `runtime_notice_card.dart:231`) on
      then-current `main`.
- [ ] Confirm no later commit changed the `failed_turn` strip predicate or the
      closures' ownership.

### G1 — Agent behavioural revert (red first)

- [ ] Write the failing tests first:
  - [ ] `runner_recovery_coordinator_test.dart`: terminal provider failure
        (`invalidRequest`, bare 500) parks the turn (blocked/waiting work item,
        notice present, `RuntimeRecoveryRequired`), creates no `failed_turn`
        row.
  - [ ] Provider-projection guard: an existing `failed_turn` row is stripped
        from provider/compaction/fork/search payloads.
- [ ] Route ordinary provider failures in the terminal branch back through
      `recovery.reportFailure(...)` + `RuntimeRecoveryRequired`; keep the
      usage-window path untouched and keep `_throwTurnFailed` for non-provider
      paths that still need a durable close.
- [ ] Keep the closure machinery and `failed_turn` repository in place; only
      stop the provider-failure entry point.
- [ ] Run the focused agent suites; no allowlist increase.

### G2 — New message replaces the failed request (O2), restart (O5)

- [ ] Tests first (SQLite-backed, fake provider): blocked turn + new message -> the parked request ends as cancelled
      exactly once, the new turn starts at once, its provider request holds the failed user message and the new one
      with a valid role order, the notice is gone, nothing is left queued.
- [ ] Same after a daemon restart; Retry without a new message after a restart resumes the parked request.
- [ ] Races: Retry and a new message together, two new messages quickly, a new message while a retry is already
      running (it queues as today), Stop then a new message; the failed request never runs twice.
- [ ] O2a order test. Edit/Retry of an earlier message and session switching keep working.
- [ ] Implement with one owner for "replace the blocked request"; reuse the existing cancel path.

### G3 — (b) Retry always shown

- [ ] Agent: make Retry presence an explicit rule for provider-failure notices
      (per O3), not a side effect of the `8b1f6335` widening.
- [ ] Client: widget test that Retry renders for every class on the notice card
      and dispatches `session.runtime_retry` with a queued message.
- [ ] Client: legacy failed-turn tile visibility per O4; do not hide Retry
      behind latest-root unless the owner chose it.

### G4 — Docs, QA and verification

- [ ] Update the owning `AGENTS.md` contracts and the technical docs that
      describe the failure path (`agent_interface_runtime.md`,
      `communication_protocols.md`, `message_edit_retry_ux.md`) in the same PR.
- [ ] Update the QA recovery matrix rows for parked provider failures and
      new-message-replaces.
- [ ] `fvm dart analyze` (agent) and `fvm flutter analyze` (client); focused
      suites; file-size ratchet guards; `git diff --check`.
- [ ] Live verification on an already-seeded Test Home with a scripted provider
      only: failure parks, a new message replaces the failed request, Retry visible
      for every class, existing failed_turn rows never sent to the provider.
- [ ] Move this plan to `docs/plans/tasks/done/` and update `docs/llms.txt`.

## Acceptance Criteria

- [ ] Given a terminal provider failure, when the turn ends, then the work item
      is blocked/waiting, the runtime notice is present, the request is
      resumable, and no new `failed_turn` row exists.
- [ ] Given a blocked conversation, when the user sends a new message, then the failed request is cancelled and a new
      request with the new message starts at once; before and after a daemon restart.
- [ ] Given a blocked conversation, when the user presses Retry, then the same request resumes.
- [ ] Given any provider-failure class, then Retry is shown on the card.
- [ ] Given an existing `failed_turn` row, then it is still display-only and
      absent from every provider request payload.
- [ ] Automated coverage proves each item above, written red before the fix.

## Definition of Done

- [ ] Decisions O1–O7 above implemented as written.
- [ ] `fvm dart analyze` clean in `agent/` and `fvm flutter analyze` clean in
      `client/`; focused suites and ratchet guards green.
- [ ] Owning contracts and technical/QA docs updated in the same PR.
- [ ] Live verification completed on a seeded Test Home with a scripted
      provider only; bounded logs; Test Home closed afterwards.
- [ ] Commit author `Sanad Agent <sanad-agent@eaststarai.com>`; no attribution
      trailers, absolute paths, secrets or private infrastructure in tracked
      files.
- [ ] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
