---
title: "Sanad Client Interface"
description: "Current user experience for devices, workspaces, conversations, attachments, View Image media, providers, permissions, and active agent interactions."
---

# Sanad Client Interface

Sanad Client is the Flutter interface for local and remote Sanad Agent
devices. It uses the same interaction model on desktop, mobile, and web while
adapting navigation and controls to the available screen width.

## Device context

The selected device is the top-level context for the client. To add a device,
open **Settings**, then click **+** beside **Devices** in the Settings sidebar
to open **Add device**. Device management lets the user:

- switch between paired computers and servers;
- see connection and availability state;
- add a named remote device, then copy vertically stacked macOS/Linux and
  Windows command cards styled as compact code editors;
- rename or remove a registered device;
- retry, repair, start, or restart the applicable connection or local service.

Changing the selected device changes the workspaces, conversations, provider
configuration, and runtime state displayed by the client. It does not create a
new conversation.

The client remembers the last selected device. If that device cannot appear
(the cloud gateway is disabled for this client, the user is signed out, or the
cloud connection failed), the client selects the local device, or the first
available device, instead of showing no device. It keeps remembering the
previous device and switches back to it when it becomes available again, unless
the user has picked or opened another device in the meantime. While a cloud
device list is still loading, the client waits for it instead of switching.

The compact Home gateway/status bar is a native-desktop surface. Web and mobile
never render it, regardless of browser or viewport width. Its gateway and
optional worktree badge consume only the expandable leading region; desktop
mode and `SanadAgent` remain anchored to the trailing edge.

Desktop onboarding is local-first: installing the agent on the current computer
is the primary card action, while signing in or connecting a remote device is a
secondary text action. Mobile and web never offer local installation. When an
authenticated mobile or web user has no registered devices, onboarding presents
a `No devices connected` empty state with `Add a Remote Device` as its primary
action.

That mobile zero-device surface is still part of the application shell: it
offers the same side menu (the drawer) as Home, so Settings, Profile, and Sign
out stay reachable for an account that has not connected a device yet. Desktop
onboarding keeps its own local-first card and shows no drawer.

Creating a device lands on the install page for that device, which shows the
install commands and the creation-only pairing token and stays on screen while
the device is still offline. The client continues to Home on its own only when
the new device actually comes online, and the user can leave earlier through
`Continue to Home`.

When an empty device inventory is still being requested, the sidebar identifies
that request as loading rather than claiming that no devices exist. If the
request settles successfully, times out, or fails without returning a device,
the header changes to the settled `No devices` state. Local inventory events do
not prematurely end a cloud inventory request, and signing out does not leave a
stale request spinner behind.

## Conversation navigation

For the selected device, the navigation surface displays:

1. workspaces;
2. the conversations that belong to each workspace;
3. conversations that are not attached to a workspace.

Each section has independent pagination and cache-first loading. Cached content
remains navigable while a refresh is running or while the remote device is
temporarily unavailable. Recent user activity moves a conversation to the top
of its section without losing the current selection or scroll position.

On wide desktop and tablet layouts, navigation appears as a persistent,
resizable sidebar. The resize target follows the sidebar's visible edge,
including the macOS shell margin, and the selected desktop width is restored
from local client preferences on the next launch. The native-desktop header also
provides a phone-size toggle beside the sidebar pin control. A fresh normal
window prefers `1400 × 900`; the toggle changes it to a `450 × 900` logical
viewport. Compact and expanded modes persist independent screen positions, so
each mode returns to the last place where the user moved it; the first toggle
without a compact position inherits the expanded window's current origin. The
minimum supported macOS, Windows, and Linux window size
is `450 × 600`, allowing users on short desktop displays to reduce the height
without narrowing below the responsive design floor. Manually enlarging the window exits compact mode and updates
the toggle. In narrow native-desktop layout, the same restore action remains
beside navigation in both active-session and New Conversation headers; true
mobile and web builds never expose desktop window controls. On macOS these
application actions begin after the native traffic-light controls rather than
overlapping their title-bar region. Narrow native-desktop actions retain the
same neutral gray treatment as the wide sidebar controls. In the native desktop
compact-window mode, hovering the navigation menu button opens the navigation
drawer; it remains open while the pointer is over either the button or drawer
and closes shortly after the pointer leaves both. Click/touch drawer behavior
outside that mode is unchanged. On Windows and Linux,
the custom maximize caption observes native maximize and full-screen changes,
switches to the restore glyph while either state is active, and restores rather
than requesting maximize again.

The two Schedules pages use that same conversation content slot. Opening
**Schedules** from the navigation surface replaces the conversation with the
device's schedule list, and opening one schedule replaces it with that
schedule's detail. Neither page renders an app bar of its own, so a compact
layout gives each header a leading back control: the list's returns to the
device's conversations, and the detail's returns to the list. A wide layout
keeps the list header unchanged, because the persistent sidebar already carries
that navigation.

The sidebar's fixed top section carries **New session** with a compact search
icon beside it, then **Schedules**, then **Capabilities**. The search icon opens
the same conversation search as before, and Ctrl+F (Cmd+F on macOS) opens it
from the workspace as well. Capabilities opens the full capabilities page in
the main pane, in the same content slot as Schedules, so the connector, skill,
and tool surfaces no longer require a trip into Settings. The workspace and
conversation list scrolls under that fixed section, and creating a workspace is
an icon action explained by its tooltip.

Opening a conversation with active work shows its latest event so current
progress is immediately visible. An idle conversation resumes from the event
where the user last stopped after manually scrolling. If no saved reading
position exists, it opens at the latest user message; a missing saved event uses
the same fallback. Starting a new user turn discards the older reading position.
The first message in an empty timeline stays near the top. In an existing
timeline, a newly sent message does not move the view when it is already fully
visible; if the composer obscures it or it falls below the viewport, the client
reveals it by only the necessary distance and without animation.

Short conversations always remain aligned near the visible top; opening active
work never leaves an empty upper page with content attached to the composer.
Long active conversations may open at their latest event. New agent events enter
with a short visual fade-and-slide transition. If the user is already actively
following the tail, the page follows that new event with a brief smooth scroll;
otherwise the event animation does not move the reading position. Opening active
work at the tail, sending a new user message, or manually returning to the bottom
grants follow eligibility. Sending still performs only the existing minimum,
animation-free reveal; it does not jump the page to the tail immediately. While
following, a growing thinking, reasoning, final-answer, or grouped-tool row moves
the page only by the amount needed to keep its bottom above the composer.
Scrolling away revokes eligibility immediately, after which streaming growth and
later activity preserve the reading position.

## New conversations

New Conversation begins as an unsaved composition surface. The user chooses a
device and workspace before sending the first message. A persistent session is
created only after the first accepted send.

The same composer is used for a new conversation and an existing session. It
preserves per-device drafts and the selected workspace, provider, model, and
thinking mode. A first-time user with no thinking preference starts unset: a
model-scoped route then admits that route's own declared native default as an
ordinary option, while a legacy device-list route may initialize `balanced`.
Saved returning-user choices remain unchanged. When the runtime has an
authoritative provider/model route, the model selector is never
left empty merely because only the provider half was restored.

The thinking control remains visible for every selected model and route and is
never removed. It renders exactly the options the Agent descriptor supplies: a
selectable menu when the route resolves options, and otherwise a distinct
disabled control that separates a resolved no-control route, an unreported
(unknown) route, and a route whose device carries no thinking transport at all
(`Unavailable`). Loading and refresh-failure stay their own states, and a
disabled control never claims that the model cannot reason. The menu contains
exactly the declared native options and no synthetic `Default` entry: when no
valid explicit choice exists, the route's own declared native default (such as
`Medium`) is selected as that ordinary option and sent as the ordinary option,
while a valid explicit choice — including an explicit `Off` — always wins. The
declared default is disclosed only as a provider-default hint line inside the
expanded menu, below that option's own row; the chip, the persistent interface
and any other surface never claim a provider default, and a route whose declared
default is unknown or absent marks no row. Choices render strongest-first, which
reverses the declared order for display only and keeps every exact native id,
option set, dispatch value and native metadata unchanged. A
route whose declared default is unknown or absent stays unselected with an honest
localized prompt until the user chooses, and never guesses a tier or fabricates
`Off`; unknown evidence never rewrites a stored explicit choice. Selecting any
row dispatches exactly that declared id, so a declared option can never collide
with a reserved omission value. Switching conversations on an unchanged route
admits the newly opened conversation's own declared default when that conversation
has no valid explicit choice of its own: a conversation keeps its own choice, no
conversation inherits its sibling's admitted value, and the admitted value is
written for the conversation the composer currently owns.
Token-budget presets display their declared token value, and a preset whose
declared count is missing or fractional is still labelled as a budget without
inventing one. A budget is never presented as a vendor effort level, and boolean
native controls keep their `On`/`Off` labels. The menu, not the Client, owns the
level set: the Client adds no Tier, alias, or inferred budget.

When a return or reconnect moves the transport binding, the composer keeps the
last accepted thinking level, provider display name, model, permission mode and
usage fill visible only for the same conversation on screen and only while the
replacement snapshot reload is running. That kept display is display-only: it
never admits a route default and never changes what a send carries. Opening
another conversation, changing device, provider or model, or the reload failing
ends it: another conversation starts from its own values or the loading
placeholder, even when it is the one that starts the reload first, and a failed
reload shows the existing failure state with Retry at the same height. The kept
display belongs to the conversation that showed the accepted contents, not to
the conversation that requested the reload. The composer retries automatically
on the Agent's next Online
transition; Retry is also available. An accepted replacement snapshot applies in
one step. A never-known loading route shows a
fixed-size placeholder whose loading copy lives only in the tooltip and semantic
label, never as visible chip text. A pending permission reload keeps the
previous mode visible, styled and disabled until the new mode arrives.

Composer suggestions have distinct interaction types. A no-argument runtime
action is available only from a leading slash and executes as soon as the user
chooses it with Enter or the pointer. A skill can be inserted at any slash
position and remains in the draft until the next submit. These behaviors come
from the suggestion type rather than a hard-coded command name.

A newly presented New Conversation focuses the message field automatically, and
clicking any blank non-control area of the composer transfers focus to that field
so typing can begin without targeting the text line precisely. During a drag-over
action, the composer card displays a highlighted primary border and a matching
subtle background tint for clear visual feedback; raw path insertion no longer
exists.

The composer accepts files through image paste, drag-and-drop, and a File Picker
opened by the `+` button on the left beside Permission Mode, which now share one
behavior. On iOS and Android the `+` button first asks for the source: Camera,
Photo Library, or Files. Camera captures one photo with the system camera, Photo
Library uses the system photo picker and admits every chosen image, and Files
opens exactly the same File Picker as every other platform. All three converge on
the routing described below, so the attachment limits, ordering, and admission
are identical whichever source produced the file, and Android also re-admits a
capture the system kept while it destroyed the activity that started the camera
intent. Desktop and web show no source sheet and keep the direct File Picker.
Camera and gallery picks are bounded to a 2560 px long edge at JPEG quality 85,
because a full-resolution capture otherwise exceeds the 5 MiB attachment cap.
Provider-safe images (PNG, JPEG, WebP, GIF) up to 5 MiB become
attachment-rail items above the text field. Other image formats and non-image
files become inline file tokens (displaying a file-type icon and name) when the
active agent runs on the same machine; the token exports as a Markdown link (label: the file name;
destination: its `file:///…` URL) on send, with no count or size cap because nothing is uploaded. When targeting a
same-machine agent, an image above 5 MiB becomes a token instead of a rejection.
On a remote agent, those same files become attachment-rail items (up to 5 MiB,
with a clear rejection above). "Same machine" means a desktop client whose
active agent shares this machine's hardware identity; web and mobile clients,
and agents with unknown identity, are always treated as remote. Keyboard paste
(Cmd/Ctrl+V) uses this routing only while the message field has focus. On macOS
the window runner captures a plain-text paste at the key event and inserts it at
the caret, so a dictation or launcher tool that restores the previous pasteboard
right after posting the shortcut still lands its transcript; a pasteboard that
also carries a file or an image stays with the composer's routing. Elsewhere,
text paste inserts the text carried by the clipboard read taken for the paste
rather than the pasteboard again. File-token names and paths are escaped in the exported
link, so names with brackets and paths with parentheses survive send and draft
restore, where a saved draft turns its file links back into tokens.

Attachment limits (by default 5 MiB per file, at most four files, and 20 MiB
total per message, or the limits the agent advertises) apply to the rail only.
A rejected file shows a short localized message stating the limit that applied,
with a close control. The message is temporary: it disappears when dismissed,
when any attachment is removed, after the next successful add, on Send, and when
switching to another conversation, and it never comes back with a restored
draft. The inline message editor behaves the same way. Image tiles on the rail show a preview, and other files admitted to the rail use the same 72 pt tiles with a 30 pt file-type icon (the same file-type icon as file references) and an ellipsized file name. The rail is one horizontally scrolling row that starts on the reading side (right in Arabic); each tile carries a 22 pt remove control at its top-left, and the lookups are kept in per-tile tooltip and Semantics labels rather than visible text.

Sent messages and the inline message editor show non-image
attachments with that file-type icon too. Validation or remote transfer shows
progress (a determinate 28 pt ring when byte progress exists), and Send remains
unavailable until every attachment is ready. On an
image send, the composer enters its sending state immediately when Enter or Send
is pressed, keeps the image visible in the rail with the progress ring,
and blocks duplicate submission until admission settles; hosted uploads show a
determinate ring driven
by chunk acknowledgements that stay below 100% until the terminal acceptance
acknowledgement, while the single local admission request shows an
indeterminate ring. Image-only drafts send without text. A failed item preserves
the draft, clears the sending state, keeps every image as failed, and offers
manual retry by tapping anywhere on the tile or removal through its remove
control; non-image attachments keep their ready state and never
show image upload-failed copy. A failed file whose bytes are gone is named in
the rail with no retry action and stays removable. Retry resets the failed images of that failed
submission and re-dispatches the full retained submission (text and all retained
attachments) once with the original delivery intent, Enter/Send stays blocked
while failed, and nothing resends automatically. When more than one draft
attachment is retained, the status bar names the count at its row end even while
the Agent is idle; a new chat with no status bar shows no count. Drafted
attachments stay mounted and visible while dictation owns the bottom row. New-conversation, existing-conversation, and
steer image sends keep the same retained progress and immediate sending state.
On a remote device, the client never sends its local path as runtime input: the
file must be admitted on the agent first. Missing hosted attachment capability
disables remote attachment admission with a clear error rather than embedding
bytes in the conversation command.

A workspace created elsewhere in the client appears on the selector's first
opening; users never need to close and reopen the menu to refresh it.

## Active work

The account footer separates its navigation intents without changing other
Settings deep links: selecting the avatar or display name opens Profile, while
the dedicated gear opens General.

The conversation timeline renders Markdown, code, reasoning summaries, tool
activity, permission requests, recovery notices, and final responses. User
messages render ordered image thumbnails and file cards above their text;
activating an image opens an accessible lightbox, while supported files use a
safe preview and other files use an authenticated download. Single line breaks
typed with Shift+Enter stay visible as line breaks in the user message instead
of collapsing into spaces, and `file://` file references render as inert
icon-and-name chips (full path in the tooltip) that never navigate, while
ordinary `http`/`https` links keep their existing style and open behavior.
Chips, inline code spans, and links flow inline with the surrounding paragraph.
Inline code that fits on one line renders as a compact chip, while long code
spans wrap inline as highlighted monospace text without overlapping following
lines; in right-to-left messages inline code stays in that inline flow so the
surrounding sentence keeps its reading order. The collapsed "Read more" measure
counts a file reference by its displayed name rather than its raw URI. A
collapsed user message keeps the compact bubble width and start-aligned text
while clipping vertically, then expands to the full message on demand. Internal
agent paths and media credentials are never displayed.

A `view_image` tool row is titled `View Image` and places its thumbnail directly
below the title. It loads only near the viewport and opens the full image on
activation. Local and remote routes present the same row. A tool group that
holds viewed pictures never opens by itself and stays as the user left it;
under every group row, closed or open, each viewed picture shows a 72 pt cover
thumbnail in order, and tapping one opens the viewer at that picture. While a
view is running an empty tile shows the app's loading motion until the picture
replaces it; a failed view has no thumbnail and states its error only inside
the group. A single viewed picture without a group keeps its standalone card.
On a remote device the client asks the hosted relay for at most two images at a
time and queues the
rest, so a conversation holding many images no longer loses a subset of them. A
row states what it knows: media that is gone (a pruned or expired descriptor, or
a definite not-found answer) reads `Image no longer available` with no action, a
temporary failure reads that the image could not be loaded right now and offers
`Retry`, and any other failure keeps the neutral `Image unavailable` state with
no action. An attached image follows the same three states.

A generated picture (`generate_image`) never sits inside a tool group, has no 72
pt thumbnail under a group, and is not counted in a group's title; it stands at
its own place in the timeline outside every group, while the turn's ordinary
tools group exactly as if the generated calls were absent. The generated calls
of one turn collect together in call order, even when ordinary calls interleave
them. A call keeps today's tool group row until the Agent reports that execution
really started (an older Agent keeps it until the picture arrives); the loading
frame appears only then, never while permission waits. While the call runs, an
empty frame of the shape its `size` argument promised (square, portrait or
landscape) shows the app's loading ring over a faint border with a moving light,
and the finished picture replaces it in the same place, changing the frame at
most once if the result's shape differs. One picture takes the width of the
reply; several sit two in a row in call order, each appearing when it is ready,
and a tap opens the viewer at that picture. A picture whose descriptor is known
gone or whose load fails keeps its place and shows the same states as `view_image`
through the shared hydration owner: gone reads `Image no longer available` with
no action, a temporary failure reads that it could not be loaded right now and
offers `Retry`, and any other failure reads `Image unavailable`; the slot never
collapses to zero height. A cancelled call keeps its outside place with no
spinner and shows a short localized status in the same card style as a failure.
Raw output is available only in details. A failed call shows the localized failure title
(`imageGenerationFailed`) above its display error outside, with no frame, and
under the pictures when several share the run. The Agent hands the display error
and the model-directed 'Ask the user to resolve this before trying again.'
sentence apart, so no text is edited in the Client and an older result shows its
text unchanged; every generated call (picture, failure or cancelled) keeps its
whole tool output reachable through a details chevron like other tool rows. Live
and history rows look the same.

Activating any picture in a conversation — a `view_image` or screenshot result,
a generated picture, or an image attached to a message — opens the viewer over
the whole window on
the app's glass background, with the picture fitted to the screen and its
controls inside the safe area. The viewer walks every picture the conversation
holds, in conversation order, so it reaches pictures farther along the timeline
than the tile just pressed; messages not loaded yet are not included until they
are loaded. The `2 / 5` counter shows the full count at once, while each picture
loads only when it is shown or next to the shown one, and pictures that arrive
while the viewer is open never move the shown one. Escape, the close button, the
system back gesture, or a tap beside the picture closes it. The viewer shows
previous/next arrows and stops at the first and last image rather than wrapping.
Arrows follow reading direction, so in Arabic the next image is on the left,
and each arrow always points at its own edge of the screen (never mirrored); the
keyboard Left/Right arrows move toward the arrow on that side. A swipe changes
the picture in the reading direction, and pinch or double tap zooms it; while
zoomed, a drag pans the picture instead of changing it, and the zoom resets when
the picture changes. A single image shows no arrows or counter. A Download
button saves the
shown image to the Downloads folder on macOS, Windows, and Linux under its
attachment name, or `image-<date>-<time>` for tool images. An existing file is
never replaced: a ` (1)` style number is added instead. A short localized
message names the saved file or reports the failure. On Web the browser
downloads the image. On iOS and Android the image is saved to the device photo
library; denying photo access shows a localized message that directs the user
to enable it in Settings, and storage-full or unsupported-format failures each
have their own localized message. The button is hidden only when no saver is
supplied. Images already seen are
kept in a bounded in-memory cache per device, so returning to a conversation,
gallery, or lightbox shows them immediately without loading again. Images from
cloud devices are forgotten on sign-out or when another account signs in. Multiline
Markdown code blocks keep programming languages and untyped `Code` content LTR,
opening long lines from the left even when they contain Arabic strings. Fenced
`text` blocks detect their own content direction and open from the right for
Arabic-majority text or the left for English-majority text. A compact,
background-free header keeps the language at the block's left edge and the copy
action at its right edge without forcing short blocks to fill the message width.
Skill loading uses the same compact path-and-content presentation as File Read,
while
the loaded `SKILL.md` body renders as selectable README-style Markdown rather
than raw tool JSON. File Read results for `.md` and `.markdown` targets place a
`Raw | MD` switch beside the target path, default to rendered Markdown, and
preserve the existing line-numbered source view under Raw. Both modes share one
fixed-height scrollable viewport so switching never moves the surrounding
timeline. The compact 8px-radius selector marks the active mode with the
application primary color at 20% opacity and reuses the tool-surface border at
5% on-surface opacity. Other file types keep the raw
presentation without a switch. Dynamic event titles resolve their own
text direction;
Arabic ask-user headers mirror
the complete header row while English headers remain left-to-right. Event
runtime metadata uses milliseconds below one second, seconds below one minute,
minutes plus seconds below one hour, and hours plus minutes thereafter.

Tool activity is compacted as soon as at least two tool calls are contiguous.
Every call, including the latest running call in a parallel batch, enters the
group; one tool remains standalone. The icon-free collapsed title lists
skill loads first, then other non-file operations and file searches/reads, then the deduplicated
modified-file count, with green added-line and red removed-line totals last. It
uses no `Tool uses:` prefix and repeats the same transparent operation summary
inside the expanded body. The title reuses the existing tool typography,
spacing, border, and adjacent chevron without introducing new visual language.
Expanding the group does not expand its child tools: every child starts
collapsed and preserves its own expansion state, as does the group and
standalone tools when virtualized by scrolling. The collapsed body is not
built, and cached totals do not replay their animation when a row re-enters the
viewport. Every changed number animates over 750ms; added/removed values retain
the compact file-edit-title spacing, and the chevron matches the gray title.
Expanded content remains capped at 500 logical pixels with independent follow
behavior. One non-expandable conversation-activity row may appear only at the
current tail while authoritative attention is running/resuming. Its real
reasoning/tool candidate must remain latest for one full second before replacing
the text directly, without an Activity entrance or text-transition animation;
burst intermediates never render, while the last confirmed
text remains visible during same-round debounce until the stable replacement is
ready. The generic provider/tool gap reads `Working…`, while an explicit reasoning preview retains `Thinking:`. A standalone tool gets no duplicate. The row's trailing edge shows the authoritative elapsed wall time as `Working for 25s`, `Working for 1m, 25s`, or `Working for 1h, 35m`; seconds update below one hour and minutes update thereafter. The elapsed baseline belongs to session execution state, so leaving and reopening an active conversation resumes at the current value rather than restarting from zero.
Ask-user and non-tool events are hard placement boundaries, so later activity
never reappears under an old group. User attention, waiting, blocked/fatal,
stopping, interruption/idle, errors, ordinary answer text, and terminal state
remove the activity immediately, and no blank placeholder is reserved. When debounced Activity content becomes visible, the outer conversation follow reveals it only if follow remains active or eligible; manual conversation scrolling is the opt-out, and nested tool/group scrolling remains independent.
Clarifying questions divide groups: the running ask-user call remains hidden
while the composer presents the question, and completed question/answer content
appears without a redundant generic tool header.

Every tool without a dedicated view uses the fields view: its row names the real
service and tool plus the main input (`ClickUp: Get Task  TASK-12`), a deferred
call through `tool_call` reads that real name and arguments from inside the
bridge, and the opened body lists the inputs as readable name/value fields, a
thin divider, then the result as fields or text instead of JSON. Nested objects
show their telling value or indented fields and a list is one line per item; a
plain or unparsable result stays text, an MCP `content` block wrapper shows its
text, and long text renders through the Markdown renderer. `Show original JSON`
swaps the body for the raw input and output and back, with its Arabic
counterpart in the catalog. A
running tool shows its input as fields, and a bridged file, terminal, web,
question, skill or image call keeps the view of its real name when it works by
itself. Field names stay on the start side of the LTR tool body while each
value keeps its own text direction, and a very large result is bounded in the
fields view while the raw view stays complete. Group headers count a bridged
call under its real tool. Fields-view Markdown is inert; bridged dedicated
views keep their links but do not load inline Markdown images automatically.

While the agent is working:

- a normal send can steer the active run at the next safe boundary;
- `Ctrl+Enter` or `Cmd+Enter` explicitly adds work to the queue;
- `Shift+Enter` inserts a new line;
- the send button's hint lists the shortcuts one per line - `Enter` sends while idle or steers while a reply runs, the current platform's `Cmd` or `Ctrl` with `Enter` queues, and `Shift+Enter` starts a new line - with one single-line label for screen readers; a phone without a keyboard shows only “Send message”, including during a reply;
- queued work can be promoted to steering or removed, except that Steer is hidden while the conversation is parked or blocked and no live turn can accept it;
- Stop cancels active generation and restores unexecuted input to the draft;
- reconnect and restart restore the authoritative session state.

The interface never treats a temporary disconnect as proof that a remote run
has stopped.

## Reading an answer aloud

When the connected device can read aloud, a finished answer shows a speaker
icon beside Copy. Pressing it reads the answer sentence by sentence and
highlights the present sentence. The icon then pauses, and resumes from the
start of the paused sentence. Only one answer is read at a time, and changing
the conversation or the device, losing the connection, or starting a voice call
stops the reading; the speaker is hidden while offline or during a call.
Nothing is read without a press. A long press on the speaker opens the same one
voice window as the read-aloud Change action on the Models page: the local
Sanad voice and every connected provider in one glass list, with its search
field, sample play buttons and one mark for the chosen provider and voice. It
shows the last list read for this device at once, with a thin progress line
while the list quietly refreshes in place. Details:
[Read Aloud](../technical/read_aloud.md).

## Questions and permissions

When the agent calls the user-question tool, the composer area displays an
inline question card with the prompt, suggested answers, and a custom-answer
option. Submitting the answer resumes the same suspended turn.

Permission cards ask whether Sanad may perform the specific command, file,
search, or MCP action. The primary command, path, or `server / tool` identity
appears without a redundant label; only secondary inputs use readable labels.
Unknown tools retain a generic fallback prompt. The request content uses a darker surface than the prompt and choices. For file access outside the selected workspace, the card shows
the canonical target path without exposing write or edit content. Approval grants may cover once, session, or workspace; denial stops only the current invocation so a later request can ask again. Permission decisions remain distinct from ordinary clarification answers. A server-initiated MCP confirmation appears in the same composer area with bounded typed fields, masked secret-looking inputs, and Accept/Decline/Cancel; a plain confirmation with no fields can be accepted as-is, and server text is stripped of invisible display-spoofing characters. When the workspace's stored security policy is Full Access, a plain zero-field confirmation is auto-accepted by the daemon without showing a card; forms with fields, default-mode confirmations, and session- or turn-level broad approval without stored workspace Full Access still appear in the composer. While suspended, the matching running tool row shows a permission shield, or a question icon for `system_ask_user`, instead of indefinite progress.

## Providers and models

Provider settings are device-scoped. The user can create multiple provider
instances, including multiple accounts for the same provider, then select an
instance and model for a conversation.

The composer always offers its model/provider picker, including for a device
that has no provider configured yet and for a device whose capability snapshot
has not arrived. An empty catalog is a normal picker state: the picker states
that no providers are configured and keeps its Settings action, which opens
provider settings for the selected device. When the selected device is online
without any provider, Home opens the provider setup window first, and the
conversation behind it becomes usable once setup completes or the window is
dismissed. The gate differs by surface: on desktop the first-start card shows
the three-step Add provider flow inline with no close button on its list step
(closing a later step either verifies a ready chat provider and continues to
Home or restarts the steps, so there is no way into the app without a
provider); on a remote device the overlay keeps its own title and a single
Skip close on the list step, later steps show only the step header whose
close settles any pending save first and then routes committed chat through
readiness (`onReady`) or falls back to the same Skip. A readiness check that
gets no answer (a brief disconnect after saving) never restarts the steps:
the finished step stays and asks again after the reconnect or when its Done
button is pressed.

### Picker windows: the shared parts

Every picker window (chat model, read-aloud voice, transcription, search,
image generation) is built from one set of shared parts in
`client/lib/shared/widgets/picker/`, so all windows share one glass surface,
one sticky provider header, one group box and one row:

- `showPickerWindow(context, builder: (context, isSheet) => …)` owns only
  the presentation (glass, bottom sheet on a phone or centred dialog on a
  wide screen, insets); `PickerWindow` is the content frame it hosts —
  title, optional refresh and gear buttons, close, an optional search
  field with a text callback, an optional `scrollController` for its list
  (used to reveal the chosen row once), and a body of slivers; `isUpdating`
  shows a 2 px progress line in a constant-height slot under the search
  field while the list refreshes underneath, moving nothing. Because the
  content comes from the builder, a window whose state changes (loading,
  refreshing, progress) rebuilds in place. On mobile `showPickerWindow`
  opens without taking focus, and composer openers dismiss the keyboard
  first so closing the picker does not reopen it.
- `PickerProviderHeader` (+ `PickerProviderHeaderDelegate` for the sticky
  sliver form) — the coloured see-through provider tint: icon slot, name,
  a check only when something in the group is chosen, an error-sign slot,
  the usage slot, and the count anchored at the far edge (mirrored in RTL).
  Its tinted header band is clipped to the group's rounded top corners,
  including while pinned. While stuck it turns opaque
  so rows beneath stay unreadable; a name too long for the row ellipsizes
  but stays fully readable in its tooltip.
- `PickerGroup` — one rounded box holding a header and its rows with thin
  dividers, plus the optional "show more / show less" row, for a group
  that does not scroll. `SliverPickerGroup` is its scrolling form for a
  window body: one rounded, clipped, see-through box whose header sticks
  only while its own group scrolls (leaving as the next group arrives),
  with its tinted band clipped to the rounded corners in both the resting
  and pinned states,
  with lazily built rows (a 300-row list builds only what is near the
  viewport), dividers, the expand row, and the body's side padding and
  inter-group gap.
- `PickerRow` — one choice row: leading and trailing sign slots, title
  (with an optional `titleKey` for key-driven tests), optional second
  line, an optional `details` slot under it for badges, a description,
  facts or inline install progress, chosen tint and check,
  disabled/progress states, optional inset for a row nested under its
  parent (a voice under its model), expand arrow, keyboard highlight and
  semantics (the label is read once — by the texts, or by a custom
  `semanticsLabel` alone). Rows are at least 44 high; long titles wrap
  rather than being cut, and Latin names keep their order inside Arabic
  text.
- `PickerAddProviderRow` — the one shared **Add provider** row at the
  bottom of a picker window (voice, transcription, chat model, search):
  a single-row group with the add mark and localized label, shown only
  while the window's bound device is connected and the app exposes a
  `ProviderSetupClient`. Tapping it closes the picker and opens the
  shared Add provider flow on that window's ability filter for the same
  device. Chat, search, and transcription check the picker still belongs to
  that device and account at the tap, then close and open in the same step.
  Absence of the client, an offline device, an older Agent that
  cannot choose a transcription source, or a window without it shows no
  row. Image generation keeps its existing **Add a provider** action under
  the same visibility gate.
- `PickerUsageRing` — the usage ring, orange from 70% used and red from
  90%, with tap-to-reveal details.

Use these parts for any new picker window; do not build a private frame,
header or row for one surface. The image generation and web search windows
(`models_image_generation_change_sheet.dart`,
`models_search_change_sheet.dart`) are built on these parts: one group per
image provider (brand header with its usage ring only when the provider
reports usage, error sign when not ready, then the model row with its
paid-or-free line — subscription, your key, or the unavailable reason; a
provider with no model is one plain row with its icon), and one plain row
per search provider (DuckDuckGo free without a key, Serper with its
key-saved or needs-key line, the inline Serper key editor under its row,
and the managed-externally state disabling entry; the search window also
carries the shared Add provider row on its `search` filter while the
device is connected and a setup client is available). Both windows open at
once on the last answer read for that device in this run — held by
`DeviceSettingsClient`/`ProviderPageClient` per device, never by the
widget, and dropped when its device leaves the inventory or the account
signs out — and re-read quietly behind the 2 px progress line
(`PickerWindow.isUpdating`), keeping rows, scroll and any typed search;
a failed quiet read keeps the list, and a spinner or retry card appears
only when nothing was ever read for that device. The gear of both
windows leads to the Models and Providers page of this device, and opened
from that page itself it only closes the window. The read-aloud voice
window also uses these parts: one glass window with search, provider
groups, model rows and nested voice rows, showing the last list read for
the device before the quiet refresh. The chat, voice, transcription and
search windows place the shared Add provider row at the bottom of their
list; image generation keeps its existing **Add a provider** action under
the same visibility gate.

### The chat model window

One chat model window (`ModelPickerDialog`, built from the shared picker
parts) opens from the composer chip, the provider notice, turn retry actions,
and Settings → Models and Providers → chat **Change**. On a phone it is the
bottom sheet, fitting short content and scrolling at its height cap; on a
wide screen it is the centred dialog. It lists recently
used models first (up to five, `provider / model`, the chosen one tinted
without a second check), then each usable provider with its brand mark before
the header and before every model row, its usage ring, its error sign when it
is not runtime-ready, and the count of shown models (`shown of total` while a
group is folded, the total once all are shown). Each group shows five models
then **Load more** (**Show less** to fold); models are ordered by recent use,
search filters by model name and lists every match with no folding, arrow keys
move the highlight, Enter picks it, and a model row's trailing sign slot
carries the picture badge (a small square frame with a picture glyph) when
the Agent answered that the model accepts images — in the provider group and
in the recently-used rows, before the check, nothing for no or unknown; its
meaning is the localized "Supports pictures" line on hover, long press, and
for a screen reader. Exactly one check appears in the window: on the
chosen provider and its chosen model. The chosen provider comes first in the
Settings chat window without reordering the others, and the chosen model row
keeps the **Used now** line. Bare near-white brand marks (OpenAI, Ollama)
take the theme's onSurface colour on light themes (light and sepia) so they
stay visible; on dark themes they render exactly as authored, and white
inside a coloured or dark tile stays white in every theme.

The window is **list first** and **one window is one device**: it opens for
the device it was opened for and closes when that device changes or leaves the
inventory, instead of retargeting or swapping its catalog or save recipient.
An inventory refresh or brief disconnect alone does not close it. Saves and
recent writes always name the bound device. It opens at once with
the last catalog answer read for that device (kept per device by
`ProviderSetupClient`, never by a widget) and shows the thin 2 px updating line
under the search field while it reads again; reopening during a slow refresh
joins the same read, the loading spinner appears only when nothing has been
read for that device yet in this run, and a known empty catalog stays empty
even when the quiet read fails offline instead of turning into a retry
surface. A fresh answer replaces the rows in place, keeping the open groups,
the typed search and the scroll offset, and a failed quiet read keeps the
remembered list. Removed devices lose their kept answers and sign-out clears
every kept answer, including a retained local inventory, rejecting late reads. The Settings chat window keeps its own established
keys (`models_change_sheet_chat`, `models_change_close`,
`models_change_search_field`, `models_change_retry`, `models_change_error`,
`models_change_no_providers`, `ModelsChangeKeys.option` / `.group`), and the
conversation window keeps `model_picker_*`, `model_option_*`,
`recent_model_option_*` and `model_picker_load_more_*`. The shared Add
provider row sits at the bottom of the list, remains visible in the empty
and no-match search states, never joins the keyboard model list (so Enter
never selects it), and opens the Add provider flow on the `chat` filter for
the same bound device; it is hidden while the bound device is offline.

Instances that support account-usage queries expose a **Usage & limits**
section. ChatGPT Subscription currently reports its Session and Weekly
allowances and reset times through this interface.

**Settings → Models and Providers** (formerly Providers) opens with the
selected-device caption (`On device: {name}`) and two sections. **What Sanad
uses for each task** lists chat, transcription, read-aloud, web search, image
generation, realtime (apart from chat), and decisions only when Sanad actually
uses a decisions model. Read-aloud, image generation, and realtime show
**Coming soon** with no control; transcription that is off, unsupported, or
unavailable shows **Not ready** with the Agent's own reason and no control,
while other unexecutable rows say **Not ready**; chosen rows show their model
and, only for **Local server** or **Inside Sanad**, a place badge (cloud rows
show no place label), and a task with no assignment says **Not chosen yet**.
For transcription the chosen row shows the source in use: the local model
from Sanad as before, or the connected provider's name when audio goes to
the cloud, and an invalid or vanished source says a source must be chosen.
Change/Choose opens that task's dedicated change sheet (chat, transcription,
or web search). The chat sheet notes that a new conversation starts with the
last-used model (including the one saved during setup), and that this choice
sets the Agent's default for implicit model routing.
Transcription uses one shared glass picker window — opened by a mic
long-press, a first-use press, transcription **Change**, or the built-in
Sanad row's **Models** action. It lists the local Sanad models under a
Sanad provider heading (audio never leaves the device) and, on an Agent
that can choose the source when it has a connected provider or the Add
provider row, a **With your key** section: one provider
heading with its icon and count per connected provider usable for
transcription, each row showing how the text arrives (batch or while
speaking), and the check on the chosen provider heading and row. No
cloud chip, place label, or brand icon before a model appears; Sanad is
a provider heading like the others. On that source-selecting Agent one
shared **Add provider** row sits at the bottom of the list and opens the
Add provider flow on the `transcription` filter for the same device,
whether or not Groq or Deepgram is already connected; it is hidden when
the device is offline or the app has no setup client, and the **With your
key** heading and cloud cost note appear only when a provider row or the
button shows; an older Agent that cannot choose a source shows no such
row. Pressing
a provider row chooses it and closes on confirmation; pressing a Sanad
model goes back to the internal model. A first-use press that confirms a
choice continues straight into recording. The window re-reads on open and
refresh behind a 2 px updating line, renders the last answer cached for
that device immediately, replaces the list in place when the new answer
arrives, and shows a full loading view or an empty catalog sentence only
when no answer for that device exists yet in this run; a failed quiet
read keeps the list. A blocked or preparing state shows its localized
reason with repair or refresh cadence, a failed load or save shows its
localized reason with Retry, and install rows keep download progress,
percentage, remaining time or phase and Cancel; installed models keep
**Use**, and hosted installed models not in use offer **Delete** after
confirmation. Gear opens provider settings, Refresh re-reads, and Close
dismisses. The old Sanad models page is gone; its list and delete action
live in this window. **Providers** lists the built-in Sanad row
first (installed-model count, transcription chip, not removable) then stored
instances in repository order. Each row shows the name with its **Default**
mark when it is the chat default (and, on wide layouts, its **Local server**
or **Inside Sanad** place badge beside the name; cloud entries show no place
label), then the account sign-in or the default model under the name (the
built-in row shows its installed-model count there; a row with neither shows
no second line, and no row carries a connection-state word), then the ability
chips beside that line on wide layouts and under it on phone width. A provider
that supports usage then shows one line per usage window — window name
(session, week, or month), bar, percent left, and time until the reset — using
the same window row as the manage page, so every bar in the list starts and
ends at the same place whether a provider reports two windows or three; on
wide layouts the lines sit in the fixed middle column, and on phone width
they span the row under the ability marks. The percent is what is left: at
20 percent or less the bar and percent turn amber, and at the manage page's
lowest band they turn red. Above the list, only while at least one row shows
usage, one sentence says the percent is what is left with the reset time
beside it. Under the marks, a row that needs attention shows one line:
sign-in ended in red (the row action is **Relink**), setup not complete in
amber (the row action is **Complete**), or usage could not be loaded with a
blue **Try again** that retries only that provider. A provider without usage
support shows no usage lines and no empty space, and no row says connected,
ready, or cloud. Usage loads after the list itself through the shared usage
owner — one request per supported provider per page opening, whether or not
another page covers the list, a cached snapshot shown at once, and no silent
retry of an already failed row when returning from Manage — so returning
from Manage after a relink or a delete shows the new state. Returning from
Manage, the transcription picker, a Change sheet or Add provider re-reads the
list quietly: the content on screen, the scroll position and the active
filter stay while the answer arrives, and the new answer replaces them in
place (a failed quiet read keeps the on-screen content; the full loading
view appears only before the first answer for a device or on a device
change). **Manage**
opens the provider manage page for that instance, **Models** opens the
transcription picker, **Relink** a sign-in that needs auth, and **Complete** an
unfinished setup: a header with back, the provider name, and rename; a connection card that adapts to the key, account, or server-address shape (status and detail, key editor or reconnect, and for address shapes the editable server address and connection type; the address Edit action appears only when the Agent announces it can change address and credential together, and an older Agent shows the address with a localized reason it cannot be edited here). When an account's usage reports that sign-in is required, its connection card shows red **Sign-in ended** with **Relink** and no green Connected mark, even if the stored instance is ready. A stored state of `needs_auth` on its own still shows **Sign in required**, and API-key connections never show **Sign-in ended**; the usage panel then keeps its message without a second reconnect button, a confirmed relink returns the card to **Connected**, and displaying the ended sign-in never changes the stored instance status; the reusable usage panel with refresh and reset-credit actions when the provider supports usage; settings for the chat switch (turning chat off on the default provider offers only replacement providers that can run — chat-enabled and runtime-ready per the Agent's shared readiness decision — and when none is ready offers only leaving chat unassigned with its warning), the default model picker, and the per-provider auto-failover switch; Test connection with the shared test-result notice, where a failed test shows as one short amber line carrying the reason alone in place of the green success line; and Delete with the default-provider warning, or, for the only provider, a warning that no provider will remain. Every change saves immediately through the existing provider clients, a failed save reverts its switch and names the cause, and an address origin change with a stored key asks for the key again or offers saving without a key (which removes it). **Add provider**
opens the three-step Add provider surface even when instances exist, and is hidden
while the inspected device is offline. It opens the same
shared bottom sheet as the other phone picker windows on phone (frame, drag,
height cap and scrolling inside) and a small centered window on desktop. For
the same device it opens at once with the remembered template list and
connections, then refreshes quietly; that remembered list never shows for
another device, and a failed quiet refresh keeps it. Step 1 opens on the ability filter
for the surface it was opened from — All from the Models and Providers page,
read-aloud from a voice window, and image generation from an image window — and
the user can switch filters while it searches templates by ability, grouped
into account/key, local server, and another OpenAI- or Anthropic-compatible
address; rows mark accounts already added and allow another account for the
same provider. Step 2 shows only what
the provider needs — API key with show/hide and a where-to-find link only for a
provider with a documented key page, sign-in code with copy and waiting state,
local server address with optional key, or address, connection method, and
optional key. Step 3 shows the chat model and one Use row per executable task
it serves, plus a transcription row (the source in use, with a Use button)
whenever the Agent advertises transcription-source selection and the
provider is bound to a transcription wire — beside the chat row for Groq.
A transcription-only provider (Deepgram, task 1277: listed as
“Transcription while you speak”, connected by API key, last step with no
chat model) shows only that transcription row, and its Done changes
nothing. If the key check cannot reach the provider or the provider is
unavailable, the last step explains the failure and offers a retry. Use
stays disabled until the key check succeeds. Its Manage page shows no Chat
switch, no default model and no
auto-failover switch; the key editor, Test and Delete remain.
The default is never set at create, not even on an empty chat slot: a pressed
Use changes only that task and commits the provider (closing afterwards keeps
it), while Done changes no task unless the chat slot is empty on the target
device at that moment, in which case Done assigns it. Back, X, or choosing
another provider ends the attempt first, so a late answer never changes a
newer attempt; a failed removal of the incomplete provider shows a localized
line and keeps the entry. Refused keys, expired codes,
and a missing model list keep what was typed and offer recovery (retry, New
code, reload, or type the model name), and closing before Done leaves no
provisional instance, default, or secret. On phone width each provider row puts its action at the row end beside the
name, with long names and account addresses ellipsized so the button stays
whole; task rows put **Change** at the row end beside the name and its text,
with any place mark under the text, so the six rows stay short. On wide layouts every provider row uses the same
fixed columns — name and marks at the start, a fixed middle column holding
the usage lines, and the action in a fixed end column — inside one framed list with
thin dividers between rows. The **Providers** heading and **Add provider**
share one line at every width. Filter chips (All, Chat, Transcription,
Speech, Search, Images) narrow the
list by enabled declared ability without writing anything; they stay on one
horizontally scrolling line so no label is cut on narrow widths. The provider
auto-failover switch stays below the list. Opening the page only reads, and
against an older Agent answer it renders the chat-only fallback from the old
instance list instead of an empty catalog. All copy is localized in English
and Arabic with RTL checked. In Add provider, navigation icons follow reading
order and the external-link icon keeps its up-right direction. Solid actions
use the Models and Providers button color with white labels and icons. Use is
outlined. The template names ChatGPT, Ollama, LM Studio and llama.cpp are
shortened here without changing template identifiers or user-entered names.

Runtime recovery cards let the user retry, choose another provider manually,
or accept an eligible automatic failover. Route changes remain visible and do
not silently substitute a different model. The message the Agent sent is the
card's main text, with one localized hint derived from the failure reason (a
reason without a hint shows none). While an automatic attempt is scheduled the
card shows its countdown beside the Agent's attempt counter (`2 of 5`). For an
unavailable model, Change model/provider leads the actions while Retry remains
available.

Failed-turn cards are durable terminal error cards in the timeline: they render
the daemon's message as primary text and any provider message as secondary
labeled text, with localized action labels. Retry appears on the latest active
root's card for every failure class and is never gated by the descriptor's
retryable flag; Change model/provider appears only when that class's existing
`change_provider` action is present (unchanged per-class `uiActions`
behavior); older failed cards stay read-only
with a localized unavailable label. A failed-turn card is never rendered in the
composer and is removed with its superseded tail after accepted replay.

## Workspaces and settings

The Settings sidebar groups the selected device's destinations under **Device settings**.

Settings distinguish:

- account Client sessions and connected Agent devices, including current session, authoritative presence, Last active, and confirmed revoke;
- application preferences, such as appearance;
- device-level provider, connector, custom-server, skill, and runtime configuration;
- workspace-specific context, capabilities, and permissions.

In **Capabilities → Connectors** (opened from the sidebar), reviewed connectors and custom servers appear in one device-scoped directory with search, a category filter, and state filters (**All**, **Connected**, **Needs attention**, **Not connected**). Needs-attention entries sort first and disabled connectors fold into Not connected. Entries are grouped under category headings with a one-line description, custom servers last, in two columns on a wide directory and one list on a narrow one. Each card shows its icon, name, one-line description, and only the state or action that needs attention: a subtle status dot, a small icon-only Connect/Reconnect action, the enable switch, and an overflow menu. Selecting a card opens a detail dialog with Overview, Authorization, Settings, and Tools sections; Settings stays above a separately scrollable, bounded tool list whose search and visible/enabled count remain fixed. Each reviewed catalog row resolves a bundled colored local brand mark (SVG or PNG) from its real catalog id; the monochrome Material icon and first-letter fallback stay reserved for unknown or custom servers. The header provides add-custom-server and manage-servers icons. Visiting another capabilities tab and returning preserves the Connectors state instead of re-reading it, and returning from custom-server management without an edit neither changes the selected tab nor reloads the directory.

In **Settings → Capabilities → Tools**, the Agent's tool groups and one row per connector state their effective, device-wide, and workspace state for the inspected scope. The device page writes the device-wide baseline; a workspace's own Capabilities tab writes that workspace's narrowing and reports a baseline-disabled group as locked, because a workspace can only take capability away. Group details list the group's tools, each with its own switch where the group allows it, and computer use adds its OS permission state and the single grant action. Connector rows stay read-only for the connector's own enablement and hand off to the Connectors tab. The **Skills** tab marks a skill unavailable when the effective policy blocks it and offers the same scoped switch per skill.

Workspace configuration can override a user-level capability with the same
name. Inherited entries remain identifiable so the user can see their origin.
Workspace Overview offers record-only removal behind a confirmation that
explicitly preserves the host folder, its files, and existing conversations.
On a device reached over the cloud, Add New Workspace opens an in-app folder
browser that stays inside that device's workspaces folder: the user can
browse, create, rename and delete folders there and pick any nested folder as
the workspace. A folder that holds a workspace cannot be renamed or deleted.
A local device keeps the native folder picker.

## Connection states

The Client presents local Agent and hosted-relay state without blocking cached
navigation. Depending on the target and platform, available actions include
sign in, retry, start, repair, and restart.

Desktop can use a direct local connection or a hosted remote connection.
Mobile and web act as remote controllers for paired agents.

After a remote device record is created, the installation view keeps both
platform paths visible at once: macOS/Linux first and Windows PowerShell below
it. Each compact editor card has a platform label, one generated command,
horizontal overflow for long tokens, and an independent copy action. The POSIX
card follows the conventional `curl -fsSL ... | bash -s -- --pairing-token`
shape; the Windows card invokes the downloaded PowerShell script block with
`-PairingToken`. Running either command installs the agent, prepares the
creation-only pairing token, and starts the service. The view continues
automatically when the authoritative
inventory reports the new device Online. If Online status arrives before the
new row is present in the current inventory snapshot, the Client immediately
reconciles authoritative inventory; the resulting device row then triggers
capability loading so model and thinking controls do not require an Agent
restart. A correlated null capability response received before the device is
Online is not cached as a valid capability set; the Online transition retries
the request.

## Accessibility and responsive behavior

Context compaction appears as one centered timeline separator per logical
operation. Manual and automatic/overflow labels remain distinct, running state
uses progress, and terminal success or failure replaces that same tile. The
centered label alone owns a localized interaction target of at least 44 logical
pixels and opens the same redacted multiline metrics through desktop hover,
touch/click, or keyboard focus. Hovering or clicking the divider space does
nothing; narrow layouts may wrap the label but must not overflow.
The flat detail card omits lifecycle `Type`, `Trigger`, and `Status` rows. It
shows before, after, reclaimed context, retained tail, automatic threshold
and full window. Before, after and threshold percentages use the full window
`W`, the daemon's public denominator for the threshold and the complete-request
target (Task 118); the internal usable input budget is not shown. A before
value above `W` is labelled as history. Reclaimed percentage uses the before
value. A `/compact` that finds nothing to compact shows a neutral notice, not a
failure. Once provider
reconciliation arrives, after uses the confirmed value, marks it `Confirmed`,
suppresses the superseded estimate, and recomputes reclaimed context from it.
Persistence may retain the provisional estimate for bounded diagnostics.
The separator dividers consume the full conversation width around the intrinsic
centered label in both LTR and RTL layouts.

Primary actions provide semantic labels and tooltips. Narrow layouts retain
touch-friendly targets, and the composer grows for multiline input without
hiding send, stop, permission, provider, model, or thinking controls. The
composer card is one 8 pt frame from the conversation edges with a 26 pt top
radius and a bottom radius of `max(26, displayCorner - bottomGap)`; its bottom
gap follows the real inset: 8 pt with no inset, 28 pt for a 34 pt inset, and
otherwise at least the full inset so system controls stay clear. Its distance
from the screen bottom stays the greater of the keyboard inset plus 8 pt and
its rest gap during the keyboard's transition, leaving 8 pt above the
keyboard when fully open and settling onto the rest place in one motion. The text
field and controls share one composer surface border. Its bottom row is a
single fixed 48 pt-tall row in every state and through every animation frame,
with 5 pt gaps and no wrapping: add, optional permission chip, free space, the
thinking control directly beside the fixed model/provider chip, optional
dictation control, and send/stop (mirrored in RTL). Entering or leaving dictation never
changes the row height: the add button rotates into an x (which aborts the
session and keeps the typed text), the typing chips stay mounted while they
fade, sink and scale out in place, and the live dictation meter grows in the
same middle space. A press during the change reverses from the current
position; reduced motion changes at once. While dictation owns the row the
typing chips follow the painted fade: at half opacity or above they stay
tappable, focusable and screen-reader visible, and once faded past it they
cannot be tapped, focused or read in either direction of the change. The mic and
Send/Stop controls are 36 pt circles in both modes and keep their keys, taps and
semantics. When the row is narrower than 600 pt or the platform is mobile, the
permission and thinking controls collapse to 36x36 icon-only buttons that keep
their tooltips and semantic labels; wide desktop rows keep word labels.
While the conversation status bar shows above the composer (activity, a waiting
indicator, or more than one drafted attachment), the bar and composer frame
share one width and one continuous outline: the bar rounds the top corners, the
composer squares its top corners and drops its top seam edge, and the outer
outline runs unbroken around both. The model/provider chip has a fixed width (168 pt on compact phone rows, 240 pt
on wide desktop rows) and shrinks only when a narrow phone row has no room; it
never changes width with the model name. It measures with the real text scaler:
when both fit it shows one LTR line `provider | model` with a thin dim vertical
divider; otherwise it stacks the model over the smaller provider. A long model
ellipsizes at the end, and at large text scale the fixed 36 pt chip keeps one
ellipsized model line. The full route name remains in the chip tooltip and
semantic label. Usage fill follows the inner chip edge, not the label
inset. Permission and thinking icons and the non-recording mic use the
default-permission neutral grey; Full Access switches to the warning amber
(`ColorScheme.warningColor`, #FBBF24 on dark and golden amber #996B00 on light).
The schedule editor retains its own chip layout. Phones are
portrait only, on iPhone and Android alike; iPad and Android 16+ tablets keep
every orientation, while Android before 16 also locks tablets to portrait.

On desktop, double-clicking a conversation title in the sidebar opens the same
capability-gated `Rename Session` dialog as choosing `Rename` from its options
menu. The gesture belongs to the title only; the options control and relative
timestamp keep their existing interactions.

Realtime voice exists as a separate experimental path and is not part of the
stable interface described here. See
[Experimental Realtime Voice](../technical/voice_streaming.md).
