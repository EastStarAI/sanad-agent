---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 140
estimate_time: 2h
estimate_rationale: "S by one mobile-only keyboard rule at three composer entry points plus one helper and docs; weight 3 by flipped widget tests, an existing desktop-parity suite to keep green, and a physical iOS/Android check no widget test can replace."
---

# Card 64 - hide the phone keyboard when a composer picker opens

## Goal

On Android and iOS, opening the thinking-level menu, the model picker, or the attachment source sheet from the composer hides the software keyboard; taps on the composer itself keep it. Desktop and web behaviour does not change.

## Locked decisions and scope

- The introducing change is `010d3aa6` (#571); `bf4da6a5` (#494) is not the cause (evidence: the study 64 report on the card).
- The keyboard does not return when the picker closes; only an explicit composer tap raises it again (the #488 rule).
- After a file is attached, focus returns as today: `attachFiles` requests focus, so the keyboard comes back once the native picker hands files over.
- The fix is gated by `AppPlatform.isMobile`; web is not mobile (`kIsWeb` is excluded), so web keeps the desktop branch.
- Keep #571's `requestFocus: false` on the covered mobile overlays and #571's `ComposerTapDismissRegion` classifier unchanged.
- The dismissal is one reusable helper, `dismissComposerKeyboardForOverlay()`, called at each composer entry point, so every covered overlay reuses the same call instead of a second rule.
- Owner decision (12-22, Decision card 183): the same dismissal also covers the remaining composer overlays on mobile - the permission, workspace, and agent menus, the full-access confirmation, and the dictation model sheet. `DictationModelSheet.show` is also used by the settings card, so that caller gets the same mobile dismissal.
- In scope: thinking selector, composer model chip picker (both composer entry points), attachment source sheet, permission menu, workspace menu, agent selector menu, full-access confirmation, dictation model sheet.
- Out of scope: the failed-turn picker (`turn_replay_actions.dart`) and the remote workspace browser (`workspace_picker_helper.dart`), kept as follow-ups below; also whether `attachFiles` should re-request focus after a file is chosen.
- Physical verification is the owner's iPhone check. This task runs no simulator, emulator, or device.

## Follow-ups (outside this task)

- Failed-turn picker: `turn_replay_actions.dart:287` keeps `requestFocus: !AppPlatform.isMobile`.
- Remote workspace browser: `workspace_picker_helper.dart:120` keeps `requestFocus: !AppPlatform.isMobile`.

## Gates

### G0 - Discovery

- [x] Read `client/AGENTS.md` and the keyboard row of `client/lib/features/conversations/presentation/AGENTS.md`.
- [x] Confirm the lines to change still belong to `010d3aa6` (`git blame` / `git log -L` on `composer_container.dart`, `composer_model_chip.dart`, `route_thinking_mode_selector.dart`, `attachment_source_sheet.dart`).

### G1 - Red tests first

- [x] Flip the expectations in `client/test/widget/composer_tap_outside_focus_test.dart` for the model selector, the thinking selector, the attachment control, the permission selector, the full-access dialog, and the workspace selector to `chatFocusNode.hasFocus == false` and `tester.testTextInput.hasAnyClients == false` while open and after close.
- [x] Add the missing coverage: an agent selector menu case and a dictation model sheet case (`dictation_model_sheet_test.dart`), each proving the input connection drops on mobile and stays on desktop.
- [x] Add `after a picker closes, only an explicit composer tap raises the keyboard again`.
- [x] Run the files and record that the new expectations fail on current main because the input connection is still attached.

Red run: `sanad-dev test test/widget/composer_tap_outside_focus_test.dart test/widget/dictation_model_sheet_test.dart` - exit 1, 9 failures, each `Expected: false / Actual: true` (focus and input connection still attached), 16.0 s test time plus 90.6 s queue wait, log `1797902171050-63415-249ce.log`.

### G2 - Implementation

- [x] Add `dismissComposerKeyboardForOverlay()` to `composer_helpers.dart`: mobile-only `FocusManager.instance.primaryFocus?.unfocus()`.
- [x] Call it in `composer_container.dart` `_handleAddAttachment` before `showAttachmentSourceSheet`.
- [x] Call it in `composer_model_chip.dart` `_openModelPicker` before `showDialog`, and in `conversation_input_composer.dart` `_showProviderSelection` before its `showDialog`.
- [x] Add `onOpened: AppPlatform.isMobile ? dismissComposerKeyboardForOverlay : null` to the thinking `PopupMenuButton` in `route_thinking_mode_selector.dart`.
- [x] Add the same `onOpened` dismissal to the permission menu (`composer_permission_mode_chip.dart`), the workspace menu (`composer_workspace_chip.dart`, keeping its existing refresh callback), and the agent selector menu (`conversation_context_chips.dart`).
- [x] Call it before the dialog in `FullAccessConfirmationDialog.show` and in `DictationModelSheet.show`.

### G3 - Desktop and web parity

- [x] Keep `desktop outside pointer-down still dismisses through onTapOutside`, `desktop Send pointer-down unfocuses before dispatch exactly like main`, and `desktop model chip pointer-down unfocuses like main and still opens the dialog` green.
- [x] Keep `the card blank area keeps composer focus` and the mobile timeline tap/drag classifier tests green.
- [x] Confirm the new calls are unreachable when `AppPlatform.isMobile` is false, and state in the report that web shares that branch (no chrome run by default).

### G4 - Documentation

- [x] Update the keyboard row of `client/lib/features/conversations/presentation/AGENTS.md`: the covered composer overlays now dismiss the IME on mobile; the rest keep the live connection.
- [x] Update `docs/qa_maintenance/new_conversation_composer_app_bar_qa.md` rows 84 and 86 and the `composer_tap_outside_focus_test.dart` automated-coverage line.
- [x] Update `docs/llms.txt` only if a page is added or renamed.

### G5 - Verification and owner check

- [x] `fvm flutter analyze` in `client/` is clean.
- [x] `sanad-dev test test/widget/composer_tap_outside_focus_test.dart` passes.
- [ ] Owner's iPhone check (recorded on the card): for the thinking, model, attachment, permission, workspace, agent, full-access, and dictation surfaces - the keyboard hides on open, the surface is not covered, it stays hidden on close, and a field tap restores it; iOS interactive pull still works and Android back closes without restoring.

Green run: same command - 43 passed, exit 0, 10.8 s (10.0 s after merging `main`), log `1797902594472-74803-e4465.log`. Analyzer: No issues found.

## Acceptance Criteria

- [x] Given the mobile composer holds focus, when the thinking selector opens, then the `EditableText` input connection is closed and the menu is not behind the keyboard.
- [x] Given the mobile composer holds focus, when the model picker opens, then the input connection is closed and the keyboard is hidden.
- [x] Given the mobile composer holds focus, when the attachment source sheet opens, then the input connection is closed and the sheet is fully visible.
- [x] Given a picker was opened and then closed without a selection, when nothing else is tapped, then focus and the keyboard stay down; tapping the composer field raises them again.
- [x] Given desktop or web, when the same controls are used, then behaviour is identical to main: pointer-down `onTapOutside` dismissal, default route focus, no `TextFieldTapRegion` on the composer.
- [x] Given Send, Stop, the dictation mic, a non-overlay chip, or the card blank area is tapped on mobile, then the keyboard stays up.
- [x] The analyzer is clean and the targeted widget test file passes.

## Definition of Done

- [x] All acceptance criteria checked with evidence.
- [x] No change outside the brief surfaces (the three named plus the owner's 12-22 steer set); any adjacent finding is a one-line follow-up.
- [x] `client/AGENTS.md`-owned docs updated as in G4 (code and docs in the same change).
- [x] Desktop parity tests unchanged and green; no mobile gate removed.
- [ ] Owner's iPhone check recorded on the card.
- [ ] Task file moved from `docs/plans/tasks/` to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Roles with no seat in this task: browser, issue writer (out of scope).

Estimate vs actual: time -; lines -; weight -; review rounds -
