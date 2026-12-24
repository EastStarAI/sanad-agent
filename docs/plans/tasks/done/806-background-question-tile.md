---
title: "806: A waiting question shows its state, and the cards are translucent"
status: "completed"
current_gate: "G5"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: M
weight: 3
estimate_time: "90m"
estimate_lines: 320
estimate_rationale: "M by two Client surfaces (tool rows and pending cards) plus their tests; weight 3 because the tool row must decide only from the structured background block, and the shared surface must not slow a scrolling list."
---

# 806 - A waiting question shows its state, and the cards are translucent

Card 488.

## Goal

A moved clarification question shows its question and a localized
"Waiting for your answer" instead of the model-directed move notice, then the
real answer in the same row (live and after a reload); a cancelled, timed out
or interrupted request says so. The secret and permission rows show the same
waiting state instead of that notice. The pending cards in the conversation
look translucent like the composer, without a second copy of its values.

## Locked decisions and scope

- Decide only by the structured `background` block (`state`, `task_id`), never
  by matching the English move notice. The notice stays the model's text.
- No new card design (card 443 is out of scope).
- The card surface reuses the composer's own values through one shared owner,
  `ComposerSurface`. A backdrop filter inside the scrolling timeline is not
  used: the shared translucent fill is, so scrolling pays no per-frame
  `saveLayer`.
- An old history row without the block keeps its current safe fallback
  (`No answer provided.` when nothing readable is present).

## Root cause (file:line)

1. `client/lib/features/conversations/presentation/widgets/tools/ask_user_tool_tile.dart:47`
   rendered `event.toolOutput` as the answer. A moved call's first entry is
   `ToolBackgroundRegistry.firstEntryText()`
   (`agent/lib/engine/runtime/tool_background_registry.dart:115`), written for
   the model, so the tile printed it under "User Answer".
2. The durable state is already on the event: `CanonicalEvent.background`
   (`client/lib/features/conversations/domain/models/canonical_event.dart`)
   reads `metadata['background']`, whose `state` is the task status
   (`docs/technical/communication_protocols.md` §4.7). Nothing in the tile
   read it.
3. `client/lib/features/conversations/presentation/widgets/conversation_input/pending_interactive_cards.dart:91`
   painted every card with the solid `scheme.surface`; the composer's surface
   was `surface.withValues(alpha: 0.35)` plus a 15 px blur
   (`client/lib/features/conversations/presentation/widgets/conversation_input_panel.dart:803-851`).

## Gates

### G0 - Task file and root cause
- [x] Record the root cause as `file:line`, the scope and the estimate.

### G1 - Tool row states
- [x] `BackgroundToolState` reads the shared token vocabulary (running,
  awaiting_user, done, error, cancelled, timedOut, interrupted, delivered)
  through one normalized token, tolerating the snake-case older producers send.
- [x] `AskUserToolTile` shows the question plus `waitingForAnswer` while the
  block waits for the user, the real parsed answer once it exists, and the
  localized cancelled/timed out/interrupted line otherwise; it never renders
  the move notice.
- [x] A moved secret or permission row shows its localized waiting line instead
  of the move notice in every tool tile (`EventTile` owns the interception).
- [x] No other tool tile is left printing the move notice for an awaiting row.
  The one other movable tool is `shell_execute`; while it runs, its expanded
  terminal body keeps the first entry because that entry is also its partial
  output, and the second appearance row carries the outcome.

### G2 - Shared card surface
- [x] One shared `ComposerSurface` widget owns the composer's fill alpha, border
  alpha, radius and blur sigma; the composer uses it unchanged.
- [x] `PendingInteractiveCards` uses the shared translucent fill (no backdrop
  filter), keeps the revealed card's highlight and readable contrast in light
  and dark.

### G3 - Tests
- [x] Ask-user tile: awaiting, answered live, answered after reload, cancelled,
  timed out, interrupted, running, and the old row without a block, in English
  and Arabic (`clarifying_question_rtl_test.dart`).
- [x] Secret and permission rows: awaiting shows their localized line and no
  move notice (`tool_waiting_indicator_test.dart`).
- [x] The card surface is not opaque and equals the composer's shared fill
  (`pending_interactive_cards_test.dart`), and the shared surface stays
  translucent and readable in light and dark (`composer_surface_test.dart`).

### G4 - Documentation and archive
- [x] The owning Client contract states the rule for a moved interactive row
  (`client/lib/features/conversations/presentation/AGENTS.md`) and
  `docs/technical/background_tools_runtime.md` records the row and surface
  behavior.
- [x] This file is archived under `docs/plans/tasks/done/` with its
  `docs/llms.txt` line.

### G5 - Verification
- [x] `fvm flutter gen-l10n` (no message added) and `fvm flutter analyze`
  clean (7.2s).
- [x] Focused tests with durations: the three UI test files 55 passed (11.3s);
  surface plus pending cards 26 passed (21.1s); related conversation,
  background and composer suites 157 passed (29.8s).
- [x] `client/test/guards` 32 passed (13.6s).
- [x] `ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main` exit 0.
- [x] Report names what only a live run can prove.

## Acceptance Criteria

- [x] Given a moved question whose block says `awaiting_user`, when it renders,
  then the question and the localized waiting line are shown and the move
  notice is not.
- [x] Given the same row answered, when the real result arrives (live) or the
  conversation is reopened (reload), then the same row shows the real answer.
- [x] Given a cancelled, timed out or interrupted task, then the row says so in
  the active locale.
- [x] Given a moved secret or permission row awaiting the user, then it shows
  the localized waiting line and not the move notice.
- [x] Given a pending card, then its fill is translucent and is the composer's
  own fill value; a revealed card keeps its highlight.
- [x] No test matches the English notice to decide a state.

## Definition of Done

- [x] Analyzer, guards and focused tests pass with recorded durations.
- [x] Owning documentation is updated and the task file is archived.
- [x] Local commit only; no push, no PR, no tracker.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4 (terminal) | 33.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-806-background-question-tile] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 28.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 90m vs 62.9m wall; lines 320 vs 969; weight 3 vs -; review rounds 1
