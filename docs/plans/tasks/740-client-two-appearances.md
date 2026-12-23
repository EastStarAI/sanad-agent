---
title: "252i: Client timeline - the two appearances of one background call"
status: "in_progress"
current_gate: "G3"
remaining_estimate: "20%"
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
- [ ] `fvm flutter analyze` and the focused widget tests; archive.
- [ ] **Commit:** `docs(252i): archive the task`.

## Acceptance criteria

- [ ] Two distinct rows for one background call, first never rewritten.
- [ ] The machine entry never looks like the user's message.
- [ ] A normal call still appears once.
