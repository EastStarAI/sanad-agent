---
title: "726: panel resize handle"
status: "todo"
current_gate: "G1"
remaining_estimate: "100%"
priority: "normal"
parent_plan: "../308-right-panel.md"
depends_on: "724"
base_branch: "plan/308-right-panel"
merge_into: "plan/308-right-panel"
size: S
weight: 3
estimate_time: "3h"
estimate_lines: 180
estimate_rationale: "S by files; weight 3 because the clamp, the RTL delta and the keyboard/semantics behavior are easy to get subtly wrong."
---

# 726 - Panel resize handle

## Goal

Let the owner resize the docked panel between 320 and 380, clamped so the
conversation keeps at least 360 px, with the sidebar handle's feel but its own
preference.

## Locked decisions and scope

- Pointer drag on the divider; the delta is inverted in RTL exactly like the
  sidebar handle.
- Range 320-380, further clamped by the conversation budget (>= 360).
- The width persists for the session, separately from the sidebar width; do not
  reuse the sidebar's stored preference.
- Keyboard and semantics: an adjustable value with labels, arrow keys, and a
  visible divider state.
- The sheet has no handle.
- This task owns the host/handle files only, so it can run beside 725.

## Reference map at head (repository-relative)

- `client/lib/features/home/presentation/widgets/conversation_workspace_layout.dart:88-160` - the existing inline sidebar handle (read for behavior, not extracted).
- `client/lib/features/right_panel/right_panel_host.dart` (721).

## Gates

### G1 - Drag and clamp
- [ ] **Red:** dragging grows/shrinks within 320-380; the clamp stops at a 360 conversation; RTL mirrors the delta; the sheet has no handle.
- [ ] **Implement:** the handle and the width owner.
- [ ] **Green:** widget test at both directions and at the clamp.
- [ ] **Commit:** `feat(726): resize the right panel`.

### G2 - Keyboard and semantics
- [ ] **Red:** arrow keys change the width; the semantics node reports the value and min/max; focus is visible.
- [ ] **Implement:** shortcuts and semantics.
- [ ] **Green:** accessibility test.
- [ ] **Commit:** `feat(726): make the handle accessible`.

### G3 - Persistence for the session
- [ ] **Red:** switching conversation and back keeps the width; an app restart resets it.
- [ ] **Implement:** session-scoped storage.
- [ ] **Green:** controller test.
- [ ] **Commit:** `feat(726): keep the panel width for the session`.

### G4 - Verification and archive
- [ ] `fvm flutter analyze`, focused tests, archive with timing and UI evidence.
- [ ] **Commit:** `docs(726): archive the task`.

## Acceptance criteria

- [ ] The conversation never goes under 360.
- [ ] RTL drags in the expected direction.
- [ ] No handle on a phone; phone-width test at 390x844 passes.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
