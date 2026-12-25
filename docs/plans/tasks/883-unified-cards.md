---
title: "883: Unified waiting cards and background tool rows"
description: "One shared WaitingCardFrame for permission, question and secret cards, one-line tool rows with icon-only background controls, inline answerable Background tasks cards, and an unclipped activity-bar status pill (Card 443)."
status: "implemented"
current_gate: "G3 live verification owed"
---

# 883 — Unified waiting cards and background tool rows

## Goal

Make every waiting surface across the timeline, composer, and Background tasks
list read as one card family, and every tool row read as one one-line row with
aligned duration and icon-only actions. Keep the activity-bar background pill
whole above the composer at reading direction and narrow widths.

## Scope

- `WaitingCardFrame` (`client/lib/features/conversations/presentation/widgets/conversation_input/waiting_card_frame.dart`): shared translucent composer surface, small icon and title, optional title trailing beside the title, optional header action, body, and actions (permission/secret content-width actions end-aligned with the expected action last and emphasised; question actions start-aligned). Permission, question, and secret cards all use it; no close X.
- Presentation plumbing: `ConversationWorkspaceLayout._scopeSheetContent` forwards the existing `ConversationInputCubit` into the phone sheet route so permission, question, and secret cards answer through the real host; the shared send boundary (`SessionInterventionCoordinator.respondToSuspendedRequest`) holds one in-flight guard per session/request, drops duplicate copies, and releases on failure for retry.
- Permission card: Deny, Always allow menu (Allow in this conversation / Allow in this workspace), Allow once; command and directory details sit directly on the card without a tinted inner box; the optional deny comment appears only after Deny asks for it; existing keys, digit shortcuts (1 once, 2 session, 3 workspace, 4 deny comment) and payloads stay stable.
- Question card: shared title `Clarifying question` with `current/total` progress beside it; options start-align and wrap with bounded children; the custom answer has a dashed outline (compact for short options, full width for long options); Skip is end-aligned last; the restored small-text Skip all action (`dismiss_all_clarifying_questions_btn`) sends `allowed: true` with one `user skipped this questions` entry per question, and the Background tasks panel uses the same all-questions payload for question requests. Existing single answer/custom/skip keys and keyboard behavior stay stable; no close X.
- Secret card: reason, fields, vault notice and Skip / Save to vault in reading order, Save emphasised.
- Tool rows: `ToolRowLayout` reserves mark, scaled duration and icon-only action slots so durations align in one column; trailing controls keep their full touch target (48×48 action, 44×44 interactive mark on phones) overflowing a compact fixed-height slot so rows keep their old height, and durations fit without ellipsis clipping. Controls are disabled while the presented Agent is offline; Send appears only for a still-running call with no background state; moved calls show `Icons.layers` (tap opens Background tasks when reachable and advertised, otherwise quiet tooltip); a running background task gets icon-only Stop (`Icons.stop_rounded`, error colour), and settled rows get nothing. Long task ids and old badges/keys are removed.
- Background tasks list: Waiting section renders the same answerable card inline (item keyed `waiting_request_item_<id>`, card keyed `waiting_request_card_<id>`, reveal target keyed `waiting_request_<id>`) with an unheld compact fallback; tapping the header area closes the sheet first and reveals the timeline card, and request-id keys preserve sibling drafts. Running section renders the shared one-line tool row with command title, ticking duration, mark and stop, plus expandable details. Section titles fit without ellipsis/overlap, counts are plain beside the title, and Skip all / Stop all stay small text actions with existing confirmation rules; bulk Stop is disabled offline.
- Activity bar: status indicator is one icon-plus-count pill beside the elapsed timer with the full localized sentence in semantics/tooltip; when the Agent is idle and the indicator is the only content, the bar adds the leading raised-hand icon and localized "Waiting for you" label; `ConversationStatusBar` uses natural height with vertical padding instead of a fixed clipping box. No ellipsized indicator or clipped pill.
- Docs and contracts updated: `client/lib/features/conversations/presentation/AGENTS.md`, `docs/technical/background_tools_runtime.md`, `docs/technical/clarification_answer_payload.md`.

## Verification Gates

- G0 — Baseline read of the owning contracts, design references, and existing card/row/panel tests.
- G1 — Implementation of the shared frame, card rewrites, tool row, panel sections, status indicator, and activity bar containment.
- G2 — Automated verification:
  - [x] `fvm flutter analyze` clean in `client/`.
  - [x] Matrix tests for permission/question/secret cards in en/ar at phone 390x844 and desktop 1280x900 (ordering, exact payloads, deny comment toggle, always-allow menu, transitions, double text size without overflow, restored Skip all all-questions payload, dashed custom/long-option width, start alignment, progress beside title).
  - [x] Phone sheet host test answers permission, question, and secret cards through the real `ConversationWorkspaceLayout` sheet route.
  - [x] One in-flight response guard test (duplicate sends nothing; failed send retries).
  - [x] Tool row state tests (foreground send, background stop, completed/settled, unsupported quiet mark, aligned duration, compact row height with full touch targets, long duration not clipped, offline disabled host, terminal background hides Send).
  - [x] Background tasks tab tests (inline answerable cards, sibling draft preservation by request id, header reveal closes sheet first, running row, section title visibility, stop/skip all, offline bulk stop, RTL).
  - [x] Activity bar containment and waiting-only label/hand tests en/ar.
  - [x] Client guards (`test/guards`) passed; affected suites rerun only through the shared runner (`sanad-dev test`).
- G3 — Live verification owed (not run in this worktree): driver inspection of real client rendered card/row states and the live activity bar pill above the composer on macOS; manual visual pass on phone/desktop light/dark in en/ar.

## Differences

- ElicitationRequestCard remains unchanged (rare server-initiated path; out of this redesign scope).
- A waiting task with no held card in the Client still renders a compact expandable fallback row in the Background tasks list.
- Permission always-allow popup still anchors over the trigger rather than below the row; English labels remain Deny / Always allow per the brief rather than Decline / Allow always.
- Secret vault notice keeps its extra shield glyph.
- Background list keeps the flat divider-separated running rows and vertical expand chevron, without the pictured summary under the sheet title or grouped terminal-run header/border.
- Activity bar active pill ordering and empty-bar visibility remain unchanged; the waiting-only bar now shows the leading hand and "Waiting for you" label.

## Definition of Done

- [x] Shared frame, tool row, panel sections, status pill, status bar containment, sheet plumbing, and request dedupe implemented.
- [x] Existing stable keys and keyboard shortcuts preserved (including restored `dismiss_all_clarifying_questions_btn`); old badge/task-id keys remain removed.
- [x] English/Arabic ARB keys unchanged; generated localization kept out of commits.
- [x] Tests, analyzer, guards, docs, and task file updated; round 2 committed in branch without attribution or push.
- [ ] Live driver/visual rows listed in G3 completed outside this worktree.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
| --- | --- | --- | --- | --- | --- |

Estimate vs actual: filled by the coordinator at landing.
