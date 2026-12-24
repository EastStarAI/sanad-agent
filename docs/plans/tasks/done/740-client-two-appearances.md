---
title: "252i: Client timeline - the two appearances of one background call"
status: "done"
current_gate: "done"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
depends_on: "252gj, 252cd"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: S
weight: 3
estimate_time: "1.5h"
estimate_lines: 160
estimate_rationale: "S by files; weight 3 because a wrong projection merges the two rows or renders a machine entry as the user's message."
---

# 252i - Client two appearances

## Goal

The conversation shows the call twice: where it started or moved to the
background, and where it ended, timed out or was cancelled. The first row is
frozen; the second is a machine row, never a user bubble.

## Locked decisions and scope

- Projection goes through the existing `EventStatus` plus metadata; no new
  Client status enum.
- The first entry renders as a background tool row (background chip, task id,
  time) at its original position and is never replaced in place.
- The second entry renders as its own notification row from the machine-origin
  metadata, styled as a system row, not a user message bubble.
- Group counters and ordering stay correct with two rows sharing one tool call
  id; they never merge into one group.
- A foreground call still renders once.
- The model-facing history is untouched by this task.

## Reference map at head (repository-relative)

- `client/lib/features/conversations/presentation/utils/conversation_timeline_projection.dart` - grouping and activity.
- `client/lib/features/conversations/presentation/widgets/tools/tool_group_tile.dart`, `terminal_tool_tile.dart` - rows.
- `client/lib/features/conversations/presentation/widgets/event_tile.dart` - generic tiles.
- `client/lib/features/conversations/domain/models/canonical_event.dart:19-24` - `EventStatus`.
- `client/lib/features/conversations/domain/stores/conversation_state.dart:589-595` - terminal guard.
- `client/lib/features/conversations/data/mappers/unified_device_mapper.dart:135,630-646` - additive wire field to `EventStatus`.

## Gates

### G1 - Projection
- [x] **Red:** one call with a background block and a later machine entry projects two rows with distinct ids in order; a foreground call projects one; the group count is right.
- [x] **Implement:** the projection.
- [x] **Green:** the projection test.
- [x] **Commit:** `feat(252i): project the two appearances`.

### G2 - Rendering
- [x] **Red:** the machine row is not a user bubble, the background row shows the chip and id, and the first row does not change when the second arrives.
- [x] **Implement:** the row widgets.
- [x] **Green:** the widget tests.
- [x] **Commit:** `feat(252i): render the background and result rows`.

### G3 - Verification and archive
- [x] `fvm flutter analyze` and the focused widget tests; archive.
- [x] **Commit:** `docs(252i): archive the task`.

### G4 - Review round 1 repair
- [x] **Live second appearance (review block).** The machine entry's commit now publishes the canonical `background_result` event on the family channel (running-turn `onAppended` and idle append), with `message_id: background:<taskId>` and the same fields as history; history projects the entry as `background_result`, not `user_message`, so an older Client ignores it instead of showing a user bubble. Evidence: `background_result_delivery_test.dart`, `background_second_entry_turn_test.dart`, `session_history_projector_timestamp_test.dart`; Client `canonical_event_test.dart`, `terminal_tool_tile_test.dart`; joint `background_tool_wire_test.dart` (the real Agent probe decoded by the real Client mapper).
- [x] **First row is no longer controllable at settle.** The Client settles the moved row's `background` metadata from the second entry (place and text unchanged), so the stop control disappears live as after a reload. Evidence: `canonical_event_test.dart` ("the second entry settles the moved row in place and folds once") and `terminal_tool_tile_test.dart` (no `tool_cancel_call_call-bg` after the second entry, and after reload).
- [x] **One state token on the wire.** `docs/technical/communication_protocols.md` now lists the durable enum spelling (`timedOut`), which is what the Agent sends; Client mapper and label tests cover `cancelled`, `interrupted`, and `timedOut`.

## Acceptance criteria

- [x] Two distinct rows for one background call, first never rewritten (reopened in review round 1 for live delivery; re-closed in G4).
- [x] The machine entry never looks like the user's message.
- [x] A normal call still appears once.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 81.9 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 14.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-740-two-appearances-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 5.6 | 1.8 | seat wait | route terminal-only |
| reviewer r1 [review-740-two-appearances] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 12.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 90m vs 118.8m wall; lines 160 vs -; weight 3 vs -; review rounds 2
