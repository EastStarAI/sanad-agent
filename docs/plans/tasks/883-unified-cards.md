---
title: "883: Unified waiting cards and background tool rows"
description: "One shared WaitingCardFrame for permission, question and secret cards, one-line tool rows with icon-only background controls, inline answerable Background tasks cards, and an unclipped activity-bar status pill (Card 443)."
status: "implemented"
current_gate: "G2 automated verification"
---

# 883 — Unified waiting cards and background tool rows

## Goal

Make every waiting surface across the timeline, composer, and Background tasks
list read as one card family, and every tool row read as one one-line row with
aligned duration and icon-only actions. Keep the activity-bar background pill
whole above the composer at reading direction and narrow widths.

## Scope

- `WaitingCardFrame` (`client/lib/features/conversations/presentation/widgets/conversation_input/waiting_card_frame.dart`): shared translucent composer surface, small icon and title, optional title trailing, body, and end-aligned content-width actions with the expected action last and emphasised. Permission, question, and secret cards all use it; no close X.
- Permission card: Deny, Always allow menu (Allow in this conversation / Allow in this workspace), Allow once; the optional deny comment appears only after Deny asks for it; existing keys, digit shortcuts (1 once, 2 session, 3 workspace, 4 deny comment) and payloads stay stable.
- Question card: shared title `Clarifying question` with `current/total` trailing; short options wrap, long options take one line each, custom answer remains reachable, Skip is last and shares the previous action line whenever the pair fits; no dismiss-all X. Existing option/custom/skip keys and keyboard behavior stay stable.
- Secret card: reason, fields, vault notice and Skip / Save to vault in reading order, Save emphasised.
- Tool rows: `ToolRowLayout` reserves mark, duration and icon-only action slots so durations align in one column. Moved calls show `Icons.layers` (tap opens Background tasks when reachable and advertised, otherwise quiet tooltip); foreground running gets icon-only Send to background (`Icons.layers_outlined`), a running background task gets icon-only Stop (`Icons.stop_rounded`, error colour), and settled rows get nothing. Long task ids and old badges/keys are removed.
- Background tasks list: Waiting section renders the same answerable card inline (`waiting_request_<id>`) with an unheld compact fallback; Running section renders the shared one-line tool row with command title, ticking duration, mark and stop, plus expandable details. Section titles fit without ellipsis/overlap; Skip all / Stop all stay small text actions with existing confirmation rules.
- Activity bar: status indicator is one icon-plus-count pill beside the elapsed timer with the full localized sentence in semantics/tooltip; `ConversationStatusBar` uses natural height with vertical padding instead of a fixed clipping box. No ellipsized indicator or clipped pill.
- Docs and contracts: `docs/technical/background_tools_runtime.md`, `docs/technical/clarification_answer_payload.md`, `docs/technical/execution_trust_and_permission_authority.md`, `docs/qa_maintenance/flutter_vm_driver_cli_qa.md`, and `client/lib/features/conversations/presentation/AGENTS.md`.

## Verification Gates

- G0 — Baseline read of the owning contracts, design references, and existing card/row/panel tests.
- G1 — Implementation of the shared frame, card rewrites, tool row, panel sections, status indicator, and activity bar containment.
- G2 — Automated verification:
  - [x] `fvm flutter analyze` clean in `client/`.
  - [x] Matrix tests for permission/question/secret cards in en/ar at phone 390x844 and desktop 1280x900 (ordering, exact payloads, deny comment toggle, always-allow menu, transitions, no overflow/X).
  - [x] Tool row state tests (foreground send, background stop, completed/settled, unsupported quiet mark, aligned duration).
  - [x] Background tasks tab tests (inline answerable cards, running row, section title visibility, stop/skip all, offline tooltip, RTL).
  - [x] Activity bar containment loop en/ar proves the indicator and its counts stay inside the bar above the composer.
  - [x] Existing affected suites rerun through the shared runner (`sanad-dev test`).
- G3 — Live verification owed (not run in this worktree): driver inspection of real client rendered card/row states and the live activity bar pill above the composer on macOS; manual visual pass on phone/desktop light/dark in en/ar.

## Differences

- ElicitationRequestCard remains unchanged (rare server-initiated path; out of this redesign scope).
- A waiting task with no held card in the Client still renders a compact expandable fallback row in the Background tasks list.
- The clarifying dismiss-all close X and the old tool background badge/task-id/timestamp keys were intentionally removed.
- Background tasks rows no longer request timeline reveals; the reveal controller remains for existing timeline reveal callers/tests.

## Definition of Done

- [x] Shared frame, tool row, panel sections, status pill, and status bar containment implemented.
- [x] Existing stable keys and keyboard shortcuts preserved (except intentionally removed dismiss-all and old badge keys).
- [x] English/Arabic ARB keys added and generated localization kept out of commits.
- [x] Tests, analyzer, docs, and task file updated; no commit or push performed.
- [ ] Live driver/visual rows listed in G3 completed outside this worktree.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
| --- | --- | --- | --- | --- | --- |

Estimate vs actual: filled by the coordinator at landing.
