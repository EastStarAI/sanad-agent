---
title: "New Conversation, Composer, and App Bar QA"
description: "Focused Plan 32d scenarios for unified composition, device-scoped drafts, responsive actions, and atomic session presentation."
---

# New Conversation, Composer, and App Bar QA

## First-run defaults

- With no saved thinking preference, New Conversation displays and sends
  `balanced`; the first capability-list item must not implicitly become the
  default.
- A non-empty saved thinking preference is restored unchanged.
- A provider-only or model-only restored preference is incomplete. A successful
  authoritative readiness pair fills both selector values.
- A complete saved provider/model pair remains unchanged unless an explicit
  authoritative replacement flow owns the update.

## Scope

This matrix validates the Plan 32d client surface without changing daemon authority. It covers the shared composer used before and after session creation, draft ownership transitions, and the session metadata shown above conversation content.

## New Conversation

| Scenario | Expected result |
|---|---|
| Open Home without an active session | `Sanad Agent`, the help text, context selectors, and the unified composer appear; no Conversation App Bar appears. |
| Select or clear an optional Workspace | The selection updates the current device draft without creating a session. |
| Attempt a first send while Workspace is required but absent | Dispatch is blocked and a clear validation message is shown. |
| Complete first-run provider setup with no prior composer route | The provider setup overlay closes automatically; the authoritative active provider instance and model appear in the composer immediately and are retained for that device. |
| Complete first-provider setup while retired client preferences reference a deleted provider UUID | The authoritative new provider UUID and model replace the stale pair atomically; the composer shows the provider display name plus model and the first send targets the new instance. |
| Complete provider setup while a composer route already exists | The existing provider/model selection remains unchanged. |
| Skip provider setup and attempt to send without a provider or model | Dispatch and eager session creation are both blocked, the draft remains available, and `Select a provider and model before sending a message.` is shown. |
| Send the first message with or without a Workspace | The session is created eagerly before dispatch (unified session-creation path), the view navigates to the new session immediately, and the first message is sent on that session id. There is no deferred daemon-side draft creation. |
| Press the top-level New Session action | The selected device's last opened session supplies Workspace, provider, model, and thinking context; no other device's context is used. |
| Let cache and draft updates settle after pressing New Session | The route remains `/conversations/:deviceId/new`, the previous session stays unselected, and its history is not requested again. |
| Reconcile the same New Conversation device and Workspace route | Route reconciliation is idempotent: new-session initialization and Workspace-policy loading are not repeated. |
| Open an existing session while New Conversation contains draft text | The target session composer binds immediately and never renders the New Conversation text during history loading; the New Conversation draft remains preserved. |
| Select a Workspace from its sidebar plus action | New Conversation opens with that Workspace overriding any previous draft Workspace, while provider/model/thinking restore from the same device's last session; no create-session request occurs before send. |
| Restore or switch a New Conversation Workspace | Permission is loaded from the target Workspace policy. Draft restoration never sends `workspace.set_permission_mode` and never inherits another Workspace's permission. |

## Draft Ownership and Acceptance

| Scenario | Expected result |
|---|---|
| Type and send before the debounce interval expires | The complete text is persisted before dispatch and survives a failed send. |
| Receive an unrelated sidebar/cache snapshot while typing | The in-progress editor text remains unchanged. |
| Switch devices while both devices are on New Conversation | The previous device draft is flushed under its own id and the target device draft replaces the editor text. |
| Switch sessions or dispose the composer during the debounce window | The last edit is flushed under the identity being left. |
| Receive canonical acceptance with the matching request id | Only the matching draft and editor text are cleared. |
| Edit again after dispatch, then receive acceptance for the older request | The newer text remains because its pending marker no longer matches the old request. |
| Restore a New Conversation draft | Text plus Workspace, provider, model, and thinking return for the same device; permission is re-read from Workspace policy rather than the draft. |

## Conversation App Bar

| Scenario | Expected result |
|---|---|
| Open an existing session with empty history | The App Bar still renders the session title while the empty content is ready. |
| Open a Workspace session on desktop/tablet | Workspace and session titles render in hierarchy and truncate without overflow. |
| Open an unscoped session on mobile | Menu and session title render with no empty Workspace subtitle. |
| Open an active scoped session on phone/narrow width | The second line reads the device operating-system icon, the device name, a chevron, then the workspace name, matching the sidebar device dropdown row. |
| The active device is connected | The operating-system icon renders in the app primary color, exactly like the sidebar device dropdown icon. |
| The active device disconnects | The same icon turns muted grey while the rest of the context line stays readable. |
| Read the context line in Arabic versus English | The device leads on the reading-start side and the chevron mirrors (`›` in English, `‹` in Arabic). |
| Switch the interface to Arabic and open an active session on phone/narrow width | The menu affordance mirrors to the right, titles align to the start edge, and the header reads right-to-left instead of staying pinned left-to-right. |
| Open the same session in Arabic on a narrow macOS window | The App Bar keeps its physical window-edge inset on the right instead of hugging the window border, and nothing runs under the traffic lights on the physical left. |
| Switch back to English on the same narrow surface | The menu returns to the left and titles align left, with no residual RTL padding. |
| Selected-session metadata temporarily differs from active content | The App Bar waits for metadata matching the active session id; it never shows the other session title. |
| Update title or Workspace metadata for the same session id | The App Bar refreshes without requiring a session-id change. |

## Composer Responsiveness and Accessibility

| Scenario | Expected result |
|---|---|
| Render permission/model/thinking controls at a narrow mobile width | Controls remain bounded and horizontally reachable without a RenderFlex overflow. |
| Expand the editor beyond eight visible lines | The editor stops growing and scrolls internally. |
| Tap once in the message list on iOS/Android while the composer holds focus | `ComposerTapDismissRegion` dismisses composer focus and keyboard only after a deliberate single-primary-pointer tap-up that is the only active contact anywhere on screen (a held pointer on the composer, inline editor, or outside the region blocks it), with maximum displacement within `computeHitSlop(kind, MediaQuery.maybeGestureSettingsOf(context))` and hold < `kLongPressTimeout`; secondary mouse buttons and drags never dismiss, no text input stays attached, and only explicit composer interaction raises it again. |
| Tap once outside the composer on macOS/Windows/Linux/web while the composer holds focus | Main behavior is unchanged: no mobile classifier runs and no outer `TextFieldTapRegion` groups the controls; `TextField.onTapOutside` calls `chatFocusNode.unfocus()` on pointer-down, including pointer-down on Send or a chip before it activates, clears the scope's remembered children, and Send still dispatches on activation. |
| Tap or drag the New Conversation header while its autofocused field is active on mobile | The header block is wrapped in `ComposerTapDismissRegion`, so a deliberate tap dismisses and a drag keeps focus; New Conversation composer controls stay outside that region and keep focus. On desktop/web the wrapper is a pass-through and main's outside pointer-down behavior applies. |
| Tap a message while the composer holds focus, then scroll that message out of the viewport | Focus stays dropped and the recycling message cannot restore the composer or keyboard (#488); permission and clarifying-question cards keep requesting focus on desktop only. |
| Drag or scroll the conversation on iOS/Android | Timeline `keyboardDismissBehavior` stays at the default manual: scrolling never starts dismissal. On iOS only dragging the finger into the keyboard pulls it down interactively through the vendored `InteractiveKeyboardDismiss` (UIKit `.interactive`; shallow release restores, deep pull dismisses). If native control is refused or missing, the keyboard never dismisses mid-drag: only release inside the keyboard area may close it, while reversed or cancelled drags restore. If native `end` fails or returns no decision, the keyboard restores unless UIKit affirmatively reported dismissal. Android scrolling never dismisses. Programmatic scrolls never dismiss. |
| Press and hold text to select it, drag a selection handle, tap an inline link, or toggle Read more / See less | The raw `Listener` plus global pointer tracker never joins the gesture arena, so native Flutter selection, link, button, and toggle behavior stays intact; held presses and selection handle drags never trigger classifier dismissal. Native `SelectionArea` long-press selection can take its own focus and detach the composer IME; that is accepted native iOS behavior and is not a continuous-composer-focus guarantee. |
| Tap inside the inline message editor or its attachment/Send/Cancel controls on mobile | On mobile the inline editor column is wrapped in `TextFieldTapRegion`, so the classifier's hit test ignores its `EditableText` group and the editor keeps focus and keyboard; tapping elsewhere in the message list still dismisses it. Desktop/web keep main without that wrapper. |
| Press Send, Stop, dictation, or any composer control (model, thinking, permission, workspace, attachment, voice, or the card blank area) and open/close its dialog, menu, or sheet on mobile | The mobile `TextFieldTapRegion` groups the entire focus surface and every control as inside. Mobile composer overlays without their own text field opt out of route focus (`requestFocus: false` on the attachment sheet, model picker dialogs, full-access/dictation-model dialogs, the remote workspace browser dialog opened by `WorkspacePickerHelper.openRemoteFolderBrowser`, and thinking/permission/workspace/agent popup menus). The attachment sheet, model picker dialogs, full-access/dictation-model dialogs, and thinking/permission/workspace/agent popup menus dismiss the composer keyboard on open (`dismissComposerKeyboardForOverlay`), so `chatFocusNode.hasFocus` and the live `TextInput` connection are false while the overlay is open and stay false after it closes; a cancelled mobile file picker also stays false while an attached file returns focus; the remote workspace browser keeps them true; the model picker's own search field is the explicit text-field exception once focused, and the browser's nested create/rename folder-name `AlertDialog` remains its text-entry exception because it owns an autofocus `TextFormField`. Starting, stopping, or ending dictation never unfocuses the composer or reopens a dismissed keyboard. The mobile-only tail pin keeps the newest message above composer plus keyboard. On desktop/web the controls stay outside the field and pointer-down unfocuses like main; overlay routes keep their default focus policy. |
| Open the side drawer (menu button or edge swipe) while the composer holds focus on mobile, then close it | The drawer takes focus while open; after it closes the composer keeps no focus and the keyboard stays down until the composer is tapped (#488). The drawer's search field still takes focus when tapped, a half-way drag keeps the draft, and desktop keeps main's focus restore. |
| Activate a message with VoiceOver/TalkBack while the composer holds focus | `ComposerTapDismissRegion` observes real `SemanticsAction.tap` only (long-press actions are ignored) and requires the asserted point to hit this region outside the `EditableText` tap group, while ignoring synthetic actions during any physical pointer contact. Semantics activation of Send/chips/composer controls stays outside the region/group and keeps focus. |
| On a physical iPhone with the software keyboard visible, run the interactive keyboard checklist on final head | Record evidence for: ordinary scrolling keeps the keyboard; partial pull follows the finger and a reversed/cancelled drag restores without closing; deep pull dismisses; quick taps dismiss; Send/Stop/chips/dictation/New Conversation controls keep it; the thinking, model, attachment, permission, workspace, agent, full-access, and dictation surfaces hide the keyboard while open and after close (only a field tap raises it again); inline editor controls keep their keyboard; diagnostics report a found Flutter view, installed/enabled recognizer, ≥1 region, and visible keyboard; navigation/host replacement leaves no stale pan. Known deferred scope in PR #571: native pan eligibility is the whole registered shell region (a drag starting in the app bar, composer, or a covering route can still pull the keyboard if it reaches the keyboard); timeline-only eligibility and covering-route exclusion are not implemented. |
| On Android, repeat the message-list tap, scroll, Send, chip, and tail-pin checks | Scrolling never dismisses; tapping the message list dismisses through the mobile shared classifier; Send/Stop/chips never dismiss; the interactive plugin is disabled and the newest message stays above composer plus keyboard. |
| Navigate send, stop, and voice actions by keyboard or screen reader | Each action is focusable, labeled, and has a 48-by-48 logical target. |
| Use a device without voice-call capability | The voice action remains hidden; the disabled capability is not presented as available. |
| Send with hardware Enter or the send button on desktop while execution is `running` or `resuming` | Both dispatch `auto`; the daemon may classify the message as pending steer and the UI shows the running-only steer hint (`Enter: steer the reply`, `Cmd+Enter: add to queue` on macOS or `Ctrl+Enter: add to queue` elsewhere, `Shift+Enter: new line`). |
| Press software-keyboard Enter on Android or iOS | A newline is inserted and no message is dispatched; the visible send button remains the submission action. |
| Press Shift+Enter on desktop | A newline is inserted and no message is dispatched. |
| Press Control+Enter or Command+Enter | The composer dispatches explicit `queue` intent without inserting an unintended newline. |
| Use Enter while the session is idle, waiting, blocked, queued, or stopping | The client still sends intent rather than deciding steer locally; only a live steerable run may receive a pending steer. |
| Press Enter on a draft with an image and optional text in a new conversation with a slow remote upload | The send indicator appears at once, the image stays visible in the rail with a thin progress bar (determinate with percentage only from hosted chunk acks, staying below 100% until terminal acceptance), duplicate Enter/Send is blocked, and the rail clears only after admission and dispatch. |
| Send the same image draft in an existing conversation and as an auto-intent steer while a turn is running | The retained image progress and immediate sending state behave the same as New Conversation; exactly one dispatch occurs. |
| Send an image to a same-machine local agent while `attachment.admit` is pending | The image stays visible with an indeterminate progress bar and no percentage; the send indicator shows immediately until admission settles. |
| Fail an image admission or transport before `think` | The image stays in the rail as failed with Retry, the text and all retained attachments remain, the sending indicator clears, no `think` or optimistic user row is emitted, and nothing resends automatically; Enter/Send is blocked while failed. |
| Tap Retry on a failed image | Exactly one manual re-dispatch of the full retained submission starts through the same save/acceptance path and original delivery intent (explicit queue stays queue; steer stays steer), with no automatic second attempt; non-image attachments stay ready without image Retry/failed copy. |
| Press Enter or tap Send with an image and empty text | The image-only message dispatches like a text send and clears only after acceptance; an empty text-only draft remains blocked. |

## Conversation Opening and Reading Position

| Scenario | Expected result |
|---|---|
| Open an idle session without a saved viewport anchor | The latest user message is placed at the opening anchor. |
| Manually scroll an idle session, leave it, and reopen it | The top visible event recorded when scrolling settled is restored. |
| Open a session whose saved event is absent from loaded history | Opening falls back to the latest user message without an error. |
| Open a running, queued, waiting, blocked, resuming, or stopping session with an older saved anchor | Authoritative active work wins and the latest event is shown. |
| Open the keyboard while following the timeline tail on mobile | `Scaffold` resizes the body (including the iOS plugin's finger-tracked `MediaQuery.viewInsets` rewrite during interactive drags); the mobile-only `ScrollMetricsNotification` pin moves to the tail only when the previous metrics were within the bottom-follow threshold and the viewport shrank, keeping the newest message above the composer with no overflow and no extra `viewInsets` padding. |
| Resize the window or change keyboard insets on desktop/web while following the timeline tail | Main behavior is unchanged: the mobile tail pin does not run, so the timeline offset stays where it was while the viewport changes and layout remains intact. |
| Open the keyboard while scrolled up reading older messages | The timeline does not jump to the tail; the visible older message stays anchored and the layout remains intact. |
| Close the keyboard | The composer returns to the bottom and layout stays intact; a tail-following timeline keeps the tail visible. |
| Stream new content while the keyboard is open at the tail | Active follow keeps the newest message above the composer above the keyboard. |
| Open New Conversation with the keyboard visible | The focused input stays above the keyboard through Flutter's built-in caret scrolling; no timeline tail logic is involved. |
| Let programmatic follow-tail scrolling or layout growth occur | No manual reading anchor is recorded. |
| Send and receive canonical acceptance for a new user turn | The older reading anchor is removed. |
| Delete the session or device | Its viewport anchor is removed with the other session-owned cache state. |

## Automated Coverage

- `conversation_input_panel_rebuild_test.dart` covers unrelated snapshot protection, immediate-send flushing, canonical cleanup, device switching, disposal flushing, context metadata persistence, and missing provider/model presentation validation.
- `conversation_input_cubit_test.dart` covers authoritative empty-route initialization, preservation of an existing route, route preference persistence, defense-in-depth dispatch rejection, and #649 retained image uploading/progress, send-created scope move/removal (never an unrelated active session), mixed image/non-image failure state, manual Retry target/batch behavior, failed-send blocking, image-only send, and steer.
- `image_upload_send_feedback_test.dart` covers the composer surface for #649: immediate sending indicator and retained image progress after Enter, snapshot/rebind protection, failed image Retry with Enter blocking, original-intent Retry, mixed-submission Retry payload, and image-only Enter/Send dispatch.
- `sanad_socket_service_test.dart` covers hosted chunk-ack progress, the empty-bytes (`chunkCount == 0`) path, rejection with no progress after failure, and terminal acceptance completion.
- `delayed_readiness_startup_test.dart` covers propagation of the authoritative readiness snapshot through the onboarding host; the first-start hosts group in `add_provider_flow_test.dart` covers completion into Home only when a chat provider is ready.
- `conversation_input_composer_toggle_test.dart` covers responsive bottom controls, auto/queue keyboard intents, running-only tooltip behavior, runtime stop behavior, and accessible action targets.
- `composer_tap_outside_focus_test.dart` covers mobile deliberate pointer-up refusal/dismissal, drag and drag-return/long-hold non-dismissal, manual keyboard behavior, desktop pointer-down `onTapOutside` parity (message, Send, model chip) and activation, #488 recycled-message non-restoration, mobile `TextFieldTapRegion` grouping for Send/Stop/model/thinking/permission/workspace/attachment/voice/card blank-area controls, IME dismissal (focus and `TextInput` connection dropped, never restored on close) for the model dialog, attachment sheet, thinking/permission/workspace/agent menus, full-access dialog, and dictation sheet, mobile and mouse parity, semantics outside-tap dismissal, inline editor `TextFieldTapRegion` controls, Read more pass-through, and New Conversation header tap/drag behavior.
- `workspace_browser_focus_test.dart` covers the mobile remote workspace browser dialog opened from a focused composer/probe field: focus and the live `TextInput` connection stay intact while the browser dialog is open and after cancel; the nested folder-name `AlertDialog` is the documented text-entry exception.
- `composer_tap_dismiss_region_test.dart` covers pointer-up-only dismissal, drag/drag-return/long-hold/cancel rejection, global active-contact tracking across region and `EditableText` boundaries, reordered multi-pointer release unpinning, all-contacts-lift requirement, secondary mouse button and precise-pointer short-drag rejection, mouse drag/tap, `EditableText` group exclusion, child button and long-press pass-through, semantics tap-only dismissal with long-press rejection, outside-region semantics ignore, physical-pointer duplicate suppression, and desktop/web pass-through.
- `conversation_keyboard_inset_test.dart` covers mobile keyboard-inset tail pinning, scrolled-up anchoring, keyboard close, streamed follow while the keyboard is open, scroll keeping focus with inset removal, incremental inset pinning, New Conversation focused-input visibility above the keyboard, and explicit desktop parity without the mobile tail pin. Native iOS interactive keyboard motion is covered by the physical iPhone checklist, not widget tests.
- `interactive_keyboard_dismiss_fallback_test.dart` covers the vendored iOS plugin fallback: refused begin has no mid-drag dismissal and only release inside the keyboard closes (reversed/cancelled restore), late refused begin after release, missing-plugin begin fallback, system-driven failed native end restores, affirmative native dismissal closes, and native cancellation restores.
- `interactive_keyboard_dismiss_channel_test.dart` covers begin/end/diagnostics channel errors (`PlatformException` and `MissingPluginException`) and system decision parsing.
- `dictation_composer_row_test.dart` covers the row swap plus mobile composer focus and live text-input connection across dictation start/stop/end (including no focus restoration after the user dismissed the keyboard during dictation) and desktop main focus handoff parity.
- `conversation_app_bar_test.dart` covers empty active sessions, long desktop labels, and the unscoped mobile layout.
- `brain_activity_view_scroll_test.dart` protects last-user fallback, persisted idle-session anchors, active-work latest-event precedence, manual-scroll recording, shared composition, and long-history behavior.
- `conversation_cache_store_test.dart` and `conversation_cache_codec_test.dart` protect anchor scoping, invalidation, cleanup, and restart persistence.
- `session_selection_sync_test.dart` covers the unified first-send session-creation path: eager `createSession` with and without a Workspace, immediate `selectedSession`/`activeSessionId` synchronization, and single-session continuity across follow-up sends.
