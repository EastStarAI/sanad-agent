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
- After a file is attached on mobile, focus returns as today so the keyboard comes back with the attachment; a cancelled picker returns no focus and leaves the IME hidden. Desktop and web keep main's unconditional refocus.
- The fix is gated by `AppPlatform.isMobile`; web is not mobile (`kIsWeb` is excluded), so web keeps the desktop branch.
- Keep #571's `requestFocus: false` on the covered mobile overlays and #571's `ComposerTapDismissRegion` classifier unchanged.
- The dismissal is one reusable helper, `dismissComposerKeyboardForOverlay()`, called at each composer entry point, so every covered overlay reuses the same call instead of a second rule.
- Owner decision (12-22, Decision card 183): the same dismissal also covers the remaining composer overlays on mobile - the permission, workspace, and agent menus, the full-access confirmation, and the dictation model sheet. `DictationModelSheet.show` is also used by the settings card, so that caller gets the same mobile dismissal.
- In scope: thinking selector, composer model chip picker (both composer entry points), attachment source sheet, permission menu, workspace menu, agent selector menu, full-access confirmation, dictation model sheet.
- Out of scope: the failed-turn picker (`turn_replay_actions.dart`) and the remote workspace browser (`workspace_picker_helper.dart`), kept as follow-ups below.
- Physical verification is the owner's iPhone check. This task runs no simulator, emulator, or device.

## Follow-ups (outside this task)

- Failed-turn picker: `turn_replay_actions.dart:287` keeps `requestFocus: !AppPlatform.isMobile`.
- Remote workspace browser: `workspace_picker_helper.dart:120` keeps `requestFocus: !AppPlatform.isMobile`.
- Pushed routes over the conversation (a settings/other page, a dialog from a message, an app bar popup menu) can restore the composer IME on return when the field was still focused before the push. This is Flutter's default focus restore and the same as before this task; if one of them bothers users, call the dismissal helper before that push (no navigator observer needed).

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
- [x] Owner's iPhone check (recorded on the card; both rounds passed 12-22, Android not checked on a device): for the thinking, model, attachment, permission, workspace, agent, full-access, and dictation surfaces - the keyboard hides on open, the surface is not covered, it stays hidden on close, and a field tap restores it; iOS interactive pull still works and Android back closes without restoring.

Green run: same command - 43 passed, exit 0, 10.8 s (10.0 s after merging `main`), log `1797902594472-74803-e4465.log`. Analyzer: No issues found.

### G6 - Review rework (12-22)

- [x] Drop the wait-then-open mechanism: no `openComposerMenuAfterKeyboardHides` / `waitForSoftwareKeyboardHidden`. The menu opens immediately and the framework re-anchors its popup as the keyboard inset animates down, so there is no gate to test.
- [x] Read the inset with `View.of(context).viewInsets.bottom > 0`: `Scaffold` strips the bottom inset from the body's `MediaQuery`, so `MediaQuery.viewInsetsOf` reads 0 inside the composer.
- [x] Move the dismissal out of the shared chips into the caller: `ComposerModelChip` and `ComposerWorkspaceChip` take `dismissComposerKeyboardOnOpen` (default false); the composer passes true, the schedule editor keeps the keyboard.
- [x] In `attachFiles`, request focus only when `!AppPlatform.isMobile || items.isNotEmpty`.
- [x] Rewrite the menu tests as one per menu that opens with the inset up, animates it down (200/100/0), and asserts the menu ends beside its chip; each is a desktop-branch test, no chrome run.
- [x] Update `client/lib/features/dictation/AGENTS.md` (the model sheet no longer keeps a live input connection when the composer opened it) and the chip contract row of `client/lib/features/conversations/presentation/AGENTS.md`.
- [x] Re-run the analyzer and the four touched test files, then the client guard tests after the final merge of `main` (evidence appended below when run).

Rework runs (after merging `main` at `87c1c2c3`): `fvm flutter analyze` - No issues found. Touched files - 97 passed, exit 0, 9.8 s, log `1797906146660-16961-4f087.log`. Client guards (`test/guards`) - 24 passed, exit 0, 4.3 s, log `1797906164552-17394-3edcd.log`.

Known framework limit: with a one-frame inset jump (old Android) the popup keeps its pre-jump anchor; the owner's iPhone check covers it and `MenuAnchor` is the fallback if a device shows it. A menu test therefore proves the animated case, not the instant one.

### G7 - Side drawer (same card, after the owner's iPhone check)

- [x] Red first in `home_keyboard_dismiss_wiring_test.dart`: with the composer field focused and the IME inset up, opening the drawer by its button or by an edge swipe and closing it restored the field focus (2 failures, `Expected: false Actual: true`).
- [x] `dismissComposerKeyboardForDrawer()` in `composer_helpers.dart`: mobile-only `primaryFocus?.unfocus()`, intentionally without the inset gate because a swipe takes focus at drag start and the IME may already be hiding; called once from `HomeShellScaffold`'s `Scaffold.onDrawerChanged`, which the framework fires for the button and the swipe.
- [x] Green: same file - 9 passed. The existing desktop no-op test also asserts the drawer helper's gate.
- Audit of the other exits (throwaway probe, deleted): returning from a pushed page, closing a dialog opened from a message, and closing an app bar popup menu all restore the composer IME. The review found this is Flutter's default and unchanged by this task; a confirmed entry point only needs the helper before its push - listed as a follow-up.

Runs after merging `main` at `bf0db332`: analyzer clean; `home_keyboard_dismiss_wiring_test.dart` + `composer_tap_outside_focus_test.dart` - 42 passed, exit 0, 9.6 s (`1797908473716-85021-950ee.log`; 20.3 s before the merge, `1797908225824-57765-b1d91.log`); client guards - 24 passed, exit 0, 9.2 s (`1797908491517-85465-df7e3.log`).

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
- [x] Owner's iPhone check recorded on the card.
- [x] Task file moved from `docs/plans/tasks/` to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| study | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 11.7 | 0.0 | - | route terminal-only |
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 99.8 | 26.7 | rework round | 3 attempts; route terminal-only; rework round 26.7m |
| reviewer r1 [review-64-phone-keyboard] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 8.6 | 0.0 | - | route terminal-only |
| reviewer r1 [review-64-phone-keyboard-r2] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 4.0 | 0.0 | - | route terminal-only |
| reviewer r2 [review-64-phone-keyboard-r2] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 4.5 | 35.9 | rework round | route terminal-only |

Roles with no seat in this task: browser, issue writer (out of scope).

Estimate vs actual: time 120m vs 145m wall; lines 140 vs 745; weight 3 vs -; review rounds 3
