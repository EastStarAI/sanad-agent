---
title: "883: Unified waiting cards and background tool rows"
description: "One shared WaitingCardFrame for permission, question and secret cards, one-line tool rows with icon-only background controls, inline answerable Background tasks cards, and an unclipped activity-bar status pill (Card 443)."
status: done
current_gate: "complete"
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
- Permission card: Decline, Always allow menu (Allow in this conversation / Allow in this workspace) opening below the action row, Allow once; labels match the approved en/ar pictures (`Decline` / `Allow always`; `رفض` / `السماح دائمًا`; title `السماح لسند بتشغيل هذا الأمر؟`); command and directory details sit directly on the card without a tinted inner box; the optional deny comment appears only after Decline asks for it; existing keys, digit shortcuts (1 once, 2 session, 3 workspace, 4 deny comment) and payloads stay stable.
- Question card: shared title `Clarifying question` with `current/total` progress beside it; options start-align and wrap with bounded children; the custom answer has a dashed outline (compact for short options, full width for long options); Skip is the last action and shares the last row beside the custom answer (or beside Submit in custom-answer mode), dropping to its own row only when the width cannot fit it; the restored small-text Skip all action (`dismiss_all_clarifying_questions_btn`) sends `allowed: true` with one `user skipped this questions` entry per question, and the Background tasks panel uses the same all-questions payload for question requests. Existing single answer/custom/skip keys and keyboard behavior stay stable; no close X.
- Secret card: reason, fields, plain vault notice (no extra shield glyph) and Skip / Save to vault in reading order, Save emphasised.
- Tool rows: `ToolRowLayout` reserves mark, scaled duration and icon-only action slots so durations align in one column; trailing controls keep their full touch targets (48×48 action, 44×44 interactive mark on phones) and hit-test across that full vertical touch area while `ToolRowLayout` still reports the compact slot height (<=30), so edge taps reach Send, Stop and the interactive mark; list rows carry the matching full-height hit area. Controls are disabled while the presented Agent is offline; Send appears only for a still-running call with no background state; moved calls show `Icons.layers` (tap opens Background tasks when reachable and advertised, otherwise quiet tooltip); a running background task gets icon-only Stop (`Icons.stop_rounded`, error colour), and settled rows get nothing. Long task ids and old badges/keys are removed.
- Background tasks list: sheet title shows a one-line summary of running and waiting counts; Waiting section renders the same answerable card inline (item keyed `waiting_request_item_<id>`, card keyed `waiting_request_card_<id>`, reveal target keyed `waiting_request_<id>`) with an unheld compact fallback; tapping the header area closes the sheet first and reveals the timeline card, and request-id keys preserve sibling drafts. Running section renders the shared one-line tool row with command title, ticking duration, mark and stop inside the conversation's own `ToolGroupTile` header, thin border and side chevron (using its optional `body`), plus expandable details. Section titles fit without ellipsis/overlap; the plain count and small-text Skip all / Stop all action sit directly after each title in reading order, not at the far edge, with existing confirmation rules; bulk Stop is disabled offline. Arabic waiting wording matches the pictures (`بانتظارك`).
- Activity bar: status indicator is one icon-plus-count pill beside the elapsed timer with the full localized sentence in semantics/tooltip; when the Agent is idle and waiting count is positive, the bar adds the leading raised-hand icon and localized "Waiting for you" label; with background work only it shows the pill alone, and an idle empty bar is hidden; `ConversationStatusBar` uses natural height with vertical padding instead of a fixed clipping box. No ellipsized indicator or clipped pill.
- Docs and contracts updated: `client/lib/features/conversations/presentation/AGENTS.md`, `docs/technical/background_tools_runtime.md`, `docs/technical/clarification_answer_payload.md`.
- Owner decisions (card 563), which override the older pictures where they differ: (1) tool row order, in the conversation and in the Background tasks list alike — the duration alone on the end side in one aligned column, and Send to background, the background mark and Stop on the start side directly after the tool name and its chevron (not before the tool icon) so the name keeps its place; a long name ellipsizes and never pushes them out; Stop uses the same grey as Send (`ConversationActionStyle.iconColor`), not the error or primary colour; icons, tooltips, keys, enabled states and touch targets stay. (2) A finished background tool is shown as the same tool again, with its result: for `shell_execute`, `system_request_secret` and a moved `system_ask_user`, the entry at the place where its result arrived is drawn by the same ordinary tool tile (same icon, name, arguments, duration, expandable output; question with its answer; secret names and outcome, never values), with the ordinary tool states for failed, cancelled, timed out and interrupted, while the first row stays settled without controls and does not repeat the result; the timeline pairs the entry with its call by task id, and an entry whose call is outside the loaded history window names the tool from its own additive `background_tool_name`/`background_tool_arguments` metadata (an entry without them keeps a plain readable row). The open points of review-894 (row height, Skip wrapping, Arabic permission labels, list chevron) and the button borders stay closed and are not touched.
- Owner decisions after the live test (card 568), limited to two visible changes and nothing else: (1) while a tool runs or waits in the background, its conversation row shows the real elapsed time and keeps moving, from the same clock and formatter the Background tasks list uses (the shared `RunningDurationText`), instead of a frozen time-to-move; a settled first row stays as before and the second row keeps the whole duration. (2) While a question's card is visible in the conversation, the question's tool row stays collapsed (the card asks it) and a tap still opens it; the answer opens the row again.
- Review-900 repairs (round 5), which fix only its three blocking findings: the second entry's metadata carries display-safe arguments only - the same projection the ordinary tool row and history use, names only for a secret request - and the call's whole-run duration from its settlement (`background_runtime_ms`), never the delivery time or the time to the move, so the second row's duration is the tool's real run live and after reload; the moved question keeps its ordinary header (background mark and Stop while it waits) with its waiting card unchanged, and a cancelled, timed out or interrupted question shows that outcome on its second row, never the wait's text as an answer. Local main (`6843e39c4`) merged keeping both sides and `fvm flutter gen-l10n` run after it; this round's tests ran with `fvm` directly so nothing was written under the runtime Home.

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
  - [x] Activity bar containment and waiting-only label/hand tests en/ar, including background-only pill without hand/label and hidden idle empty bar.
  - [x] Round 3 picture-parity tests: permission ARB labels/title and menu opening below action row; secret vault notice without shield; Skip sharing last row beside custom answer and Submit, dropping only on narrow width; phone edge taps across the full Send/Stop/mark touch target with compact `ToolRowLayout` height; list summary, inline section count/action proximity, grouped `ToolGroupTile` header/border/chevron and stop edge tap; Arabic waiting wording.
  - [x] Client guards (`test/guards`) passed; affected suites rerun only through the shared runner (`sanad-dev test`).
  - [x] Round 4 owner-decision tests: start-side order in en and ar (Send and mark-then-Stop before the end duration column), grey Stop, and the second appearance live and after reload for `shell_execute`, `system_request_secret` and `system_ask_user` (including an entry whose call is outside the loaded window and the ordinary terminal states).
  - [x] Round 5 review-900 repair tests: second-row arguments equal the ordinary display projection (secret request names only), the settlement duration on the live and history copies, the entry duration preferred over a partial call runtime with none when only identity metadata exists, the moved waiting question's background mark and Stop, and a cancelled question's outcome instead of its answer.
  - [x] Round 6 owner-approved live-test changes (card 568): a running or waiting moved row's duration ticks from the call start on the shared conversation clock (the same `RunningDurationText` the Background tasks list uses), and a waiting question's row stays collapsed while its card is visible, opening by tap.
  - [x] Round 7 review-906 repair: the conversation clock keeps ticking while a moved call is live (running or waiting), after the reply ended and after a reload, and stops when none is left; tested on the production clock and state, not a hand-driven clock.
- G3 — Live verification done (desktop only; no simulator and no phone run): driver inspection of real client rendered card/row states on the macOS desktop client and the live activity bar pill above the composer; manual visual pass on desktop light/dark in en/ar.

## Differences

- ElicitationRequestCard remains unchanged (rare server-initiated path; out of this redesign scope).
- A waiting task with no held card in the Client still renders a compact expandable fallback row in the Background tasks list.
- All round 2 picture differences in this redesign scope are closed (permission labels/title and menu placement, secret vault notice, list summary and grouped chrome with inline actions, Skip sharing its row, full touch hit testing, activity bar order/gating/empty state, Arabic waiting wording).

## Definition of Done

- [x] Shared frame, tool row, panel sections, status pill, status bar containment, sheet plumbing, and request dedupe implemented.
- [x] Existing stable keys and keyboard shortcuts preserved (including restored `dismiss_all_clarifying_questions_btn`); old badge/task-id keys remain removed.
- [x] English/Arabic ARB keys unchanged; generated localization kept out of commits.
- [x] Tests, analyzer, guards, docs, and task file updated; rounds 2-5 committed in branch without attribution or push; local main merged keeping both sides of the right-panel workspace test.
- [x] Live driver/visual rows listed in G3 completed outside this worktree (macOS desktop, 2026-12-27: Arabic dark and English light, conversation rows, Background tasks window, activity bar, restart; the ticking duration and the collapsed question row rechecked on cc7599bc4).

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal) | 30.3 | 65.9 | rework round | 4 attempts; route terminal-only; rework round 65.9m |
| reviewer r1 [review-900-tool-row-result] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.2 | 0.0 | - | route terminal-only |
| reviewer r1 [review-902-tool-row-result-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-904-tool-row-result-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.5 | 0.0 | - | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.5 (terminal) | 37.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-906-row-timer] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-908-row-clock] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.7 | 0.0 | - | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.5 (terminal) | 14.1 | 0.0 | - | route terminal-only |

Estimate vs actual: time - vs 110.8m wall; lines - vs -; weight - vs -; review rounds 5
