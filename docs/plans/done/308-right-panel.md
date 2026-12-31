---
title: "Plan 308: Right Panel - Foundation, Conversation Details, Files and File Viewer"
description: "One right panel for the conversation workspace: a typed tab controller with instance ids, one controller above both presentations, a 380-wide dock that shrinks to 320 while the conversation keeps at least 360 px (otherwise a bottom sheet), and Android/iOS always on the sheet. The first slice carries the phone behavior and short Conversation details; then a Files tree fed by the existing workspace-tree command, a Client-addressable read-file command bounded by caller/device/workspace authorization, file viewer tabs, opening a file from the conversation, and a sidebar-style resize handle. Read-only."
status: "completed"
current_gate: "Completed 2026-12-23; follow-ups on cards 404 and 405"
priority: "normal"
depends_on: "None. Continues the foundation locked in 252k; the Background tasks tab stays in Plan 252."
related_to: "Plan 252 (right panel foundation); docs/technical/communication_protocols.md; docs/technical/workspace_identity_protocol.md; docs/technical/workspace_folder_mutation_protocol.md"
---

# Plan 308: Right Panel

## 1. Goal and scope boundaries

The owner asked for a right panel in the conversation workspace and, as its first
content, the details of the open conversation. The scope now includes the file
tree and the file viewer: the panel shows who/where the conversation is
(Conversation details), what files the Agent's workspace holds (Files), and one
opened file (file tabs). This plan is read-only - no editing, writing, terminal
or background tasks (those stay in Plan 252).

The panel is one surface with one controller:

- Typed tabs with instance ids: kinds `conversationDetails` and one unified
  `files` kind (updated 2026-12-24); several Files tabs are allowed; browser-
  like open/close/activate; one file tab per workspace-relative path.
- A builder registry maps a kind to its widget, so later plans add tabs without
  touching the host.
- One host at a time: docked at the logical end of the workspace Row while the
  conversation keeps enough width, otherwise the bottom sheet. The phone
  behavior ships in the first slice, not in a separate task.
- The tree and every remote file fact come from the Agent: a phone, web or
  remotely connected Client shows that Agent's workspace. Superseded for the
  desktop same-machine case by the owner's 2026-12-24 decision (card 493, task
  829): the desktop Client reads a workspace file directly from its own disk
  when the selected Agent is on this machine and the workspace root exists here,
  so images render and large text is not split by the connection.

Out of scope: editing, file watching, image preview, cross-restart persistence.
The tree filter field added by task 808 is not a separate in-panel content
search. The live platform matrix is the release gate of the plan, not a task.

## 2. Locked decisions

1. **Typed tabs with instance ids.** `RightPanelTab` carries a kind and a stable
   id; `open`, `close`, `activate`; several tabs of one kind. A file tab keys by
   the workspace-relative path, so reopening activates instead of duplicating.
2. **Builder registry.** `kind -> WidgetBuilder`; a new kind is one registration.
3. **Docked host with a width budget.** Preferred 380 logical px; shrink to 320
   minimum while the conversation keeps at least 360 px after the actual pinned
   sidebar and divider; otherwise the sheet. There is no fixed 900/1100 rule:
   the guard counts real widths. This replaces the fixed 900 of 252k.
4. **No resizable host in 721.** The sidebar-style drag handle is its own small
   task (726) with its own tests and preferences.
5. **One controller above the presentations**, keyed by device + conversation.
   Native Android and iOS (tablets included) use the sheet at every width;
   other platforms use the sheet when the width guard fails. On resize or
   rotation swap only the presentation, preserving open intent, tabs and
   selection; never two hosts, never reopen a dismissed sheet.
6. **The phone sheet is a modal sheet route only.** No separate conversation
   screen and no URL change. Replaced by the owner's 2026-12-23 decisions
   (task 760): two fixed stops via `DraggableScrollableSheet` (`2/3` and full
   height below the status bar, never content-derived); drag down from full
   goes to `2/3` first, then closes keeping tabs; switching tabs never changes
   the stop. One compact top row replaces the "Panel" title and the back
   chevron on both sheet and dock: registry-driven `+` menu at the start edge,
   horizontally scrollable tabs, fixed close button at the end (36 px high on
   dock; visual chips 32–36 px and >= 48 px touch targets on phone). Android
   Back closes the active file tab when another file tab remains, otherwise
   dismisses the sheet without popping the conversation. Keyboard insets
   respected, controls mirrored, active strip item visible. Escape dismisses
   the desktop sheet or closes the active docked file tab, never global
   navigation. Portrait only: no landscape support or test (task 760).
7. **Nothing changes when the panel is closed.** No host, no reserved space.
8. **One file source, two ways (2026-12-24, card 493).** The tree always comes
   from the Agent. One `WorkspaceFileSource` reads a file either directly from
   the disk (desktop, same-machine Agent, workspace root exists here) or over
   the connection as today; phone, web and a remote Agent are unchanged, and no
   Agent, cloud server or protocol change is made. Any direct failure falls back
   to the Agent path without an error, secret/key/`.env` files keep the Agent
   path, containment compares resolved real paths without following links, and
   images of Flutter-native formats up to 5 MB render from disk (larger ones
   show the localized too-large message).
9. **The read command authorizes the caller, not the model.** Required: the
   caller may use this device and session, the workspace is registered and
   trusted, the path is inside it (workspace-relative on the wire, no symlink
   out), `.env` redacted, known key/credential files refused, size/time/
   concurrency limits. The model's permission mode neither grants nor blocks.
   No new policy engine.
10. **Errors are states**, not dialogs: outside workspace, binary, too large,
    missing, truncated, unsupported Agent.
11. **Panel state is per conversation and in memory**; an app restart starts
    closed.
12. **RTL is logical.** The dock is the Row's last child (physical right in LTR,
    physical left in RTL); controls mirror; paths and code stay LTR.

## 3. Closed by the coordinator

1. **Phone behavior is in 721**, and 308f/308g are gone as tasks.
2. **The live matrix is the release gate**, not a writer cycle.
3. **Short details first**: title, state, workspace, device, model, context use.
   The richer list is a gate at the end of 721 only if it fits.
4. **723 authorization**: caller/device/session/registered-trusted-workspace,
   workspace-relative path, no symlink out, `.env` redaction, known key/
   credential files refused, limits; no model permission intersection and no
   new policy engine. Split into two if the estimate reaches 8.
5. **Width**: 380 preferred, 320 minimum, conversation >= 360; no owner
   question about 900 or 1100 - the picture shows the result.
6. **725**: same open intent and tab identity as the tree; Agent path semantics;
   outside paths refused; grouped and standalone callers; no Markdown-link
   interception.
7. **Task numbers 721-726** (free: the highest existing task file is 717), one
   English file per task, no reference-project names in them.

## 4. Forms and platforms

One controller, two presentations:

- **macOS, Windows, Linux, web** (including a phone browser): dock while the
  width guard holds, otherwise the sheet.
- **Android and iOS, phone or tablet**: the sheet at every width, including
  landscape. `app_platform.dart:13-18` answers "native Android/iOS", not
  "phone", so it is used as a platform check, never as a device-class check.
- **Exact boundary**: `home_screen.dart:246,581-600` uses a strict
  `maxWidth > 900` and does not even build the workspace Row at exactly 900, so
  the panel's presentation decision is owned by the composition owner, not only
  by `conversation_workspace_layout.dart:296-310`.
- **Open button**: one action in the conversation app bar
  (`conversation_app_bar.dart:28-39`), on every platform.
- **Shortcuts**: Cmd/Ctrl+B stays the sidebar toggle
  (`workspace_shortcut_handler.dart:62-76`); the panel adds no shortcut, only
  Escape handling inside the panel.
- **Remote Agent**: all content comes from the connected Agent, so the phone
  shows the workspace of the machine the Agent runs on; details names that
  device.

## 5. Today's path in Sanad, and what is missing

### 5.1 Workspace tree - exists, reuse it

- UI today: `workspace_browser_dialog.dart:42-58` (callbacks), `:350`
  (directories-only filter), `:563` (truncation notice); opened from
  `workspace_picker_helper.dart:121`.
- Client path: `conversation_cache_repository.dart:498` ->
  `socket_conversation_repository.dart:525` -> `socket_conversation_client.dart:606`
  -> `workspace_commands.dart:87-108` (`browse_workspace_tree`).
- Agent: `workspace_command_handler.dart:174` ->
  `local_workspace_runtime_service.dart:300-310` (wraps the browse) ->
  `workspace_file_system_coordinator.dart:64-100` (path admission),
  `:130-161` (managed workspace), `:198-254` (snapshot; `truncated` at `:236`,
  entry fields at `:245-254`).
- Facts that shape 722: an unscoped local request can browse system roots, so
  the panel always sends the registered workspace id; a managed workspace skips
  links; the 200 cap limits returned rows, not listing or sorting work.

### 5.2 File content - missing, one new command

- No Client-addressable read command exists. The model's `file_read`
  (`agent/lib/capabilities/runtime/tool_builders/workspace_file_tools.dart:42-75`)
  can pass an approved external root, and `FileReadHandler`
  (`file_read_handler.dart:34-55`, `:143-162`) resolves the path and then
  separately stats, probes and reads the whole file. Its `.env` handling is a
  name/assignment redactor (`project_env_redactor.dart:13-33`), not a credential
  policy. `workspace_command_handler.dart:167-192` is tree admission, not
  content authorization; `workspace_policy.dart:81-89` is daemon-owned.
- Missing for the panel: content read, paging, binary/image states,
  outside-workspace behavior, live update.
- No competing path: 723 adds one bounded reader used by the command, and does
  not reuse the model's authority.

### 5.3 Rendering - exists, reuse it

`AppMarkdownRenderer` (`app_markdown_renderer.dart:21`, `MarkdownBody`
`:77-89`), `CodeHighlightCache` (`code_highlighting.dart:18`, cache
`:38-65`, `:73-108`), `FileToolTile` (`file_tool_tile.dart:17`, read view
`:261`, markdown toggle `:333-350`, read-view switch `:369`, code block `:421`,
span building `:485-493`, `_isMarkdownPath` `:367`).

## 6. Tasks

Every task is one write-and-review cycle: write, run its tests, then the review
gate (a critic pass over the diff against this plan and the cited evidence)
before the next task starts. Size is S/M/L; weight is the risk score and stays
below 8. Every task names a phone-width check and, when it renders UI, an RTL
check. Each surviving task also archives itself, updates `docs/llms.txt` when it
adds a doc, and records timing and UI evidence.

### 721 - Right panel foundation, phone presentation and Conversation details
- **Size:** M · **Weight:** 5 · **Order:** 1 · **Depends on:** none ·
  **Lands alone on `main`.**
- **Goal:** Tab model/controller/registry; one host at a time with the width
  budget (380 preferred, 320 minimum, conversation >= 360); the docked host in
  the workspace Row at the composition owner's boundary; the bottom sheet on
  native mobile and narrow non-mobile widths; the full phone behavior of
  decision 6 (Back, swipe-down, chevron, keyboard, strip, 48 px, RTL, rotation
  re-parent); and the short details tab (title, state, workspace, device, model,
  context use).
- **Extends:** `conversation_workspace_layout.dart:296-310` (Row) and `:88-160`
  (existing inline sidebar handle, read only), `home_screen.dart:246,581-600`
  (strict boundary), `conversation_app_bar.dart:28-39`, `app_platform.dart:13-18`,
  `sidebar_composition.dart:34-44`, `workspace_shortcut_handler.dart:62-76`,
  `session.dart:5-26`, `llm_usage_snapshot.dart:2-12,46-52`,
  `session_execution_snapshot.dart:11-31`, `device_config.dart:2-22`.
- **New:** `client/lib/features/right_panel/` (tab model, controller, host,
  strip, sheet, registry, details tab).
- **Done when:** two tabs of one kind with distinct ids; the 390x844 Arabic RTL
  test opens the sheet with no separate conversation screen or URL change and
  no route beyond the modal sheet, Back priority passes, a 300 px inset is
  respected, iOS swipe preserves tabs, native landscape stays a sheet, and a
  non-native resize crossing the guard swaps presentation without losing tabs;
  at the boundary widths the dock is 380, then 320, then the sheet; closing
  leaves the Row identical to today; the details list shows the short fields.

### 722 - Files tab: the workspace tree
- **Size:** M · **Weight:** 5 · **Order:** 2 · **Depends on:** 721 ·
  **Parallel with:** 723.
- **Goal:** A Files tab showing the registered workspace as a lazy expandable
  tree through the existing command, always with the selected workspace id;
  files and directories; icons; size/mtime; loading/empty/error/truncated
  states; refresh; tapping a file opens one file tab (placeholder until 724).
- **Extends:** `workspace_commands.dart:87-108`,
  `conversation_cache_repository.dart:498`,
  `socket_conversation_repository.dart:525`,
  `socket_conversation_client.dart:606`, `workspace_tree_snapshot.dart`,
  `workspace_tree_entry.dart`, truncation wording
  `workspace_browser_dialog.dart:563`.
- **New:** `right_panel/tabs/files_tab.dart`,
  `right_panel/widgets/file_tree_row.dart`.
- **Done when:** a missing or unscoped workspace shows an unavailable state and
  no request is sent unscoped; lazy folder requests share the repository and its
  in-flight ownership; dismiss/rotation keeps the expanded tree and scroll
  position; truncation is shown; a file tap opens exactly one tab and a second
  activates it; the 390x844 RTL test passes with 48 px rows.

### 723 - Agent: the bounded workspace file reader
- **Size:** M · **Weight:** 5 ·
  **Order:** 2 · **Depends on:** none · **Parallel with:** 722.
- **Goal:** A Client-addressable `read_workspace_file` (workspace id,
  workspace-relative path, offset, limit) that authorizes the authenticated
  caller for the target device and the active session's registered, trusted
  workspace, then returns bounded text. No model permission check, no new policy
  engine.
- **Required policy:** static confinement of a regular file before bytes or
  metadata (workspace-relative path, no symlink/reparse component, traversal,
  out-of-workspace path, special file or protected Agent state) plus one
  best-effort change check; the reader serves the owner on his own Agent, so
  hard links and swaps by a program with the owner's own rights are a written
  limit, with no operating-system-bound open and no snapshot guarantee; `.env`
  redaction before paging; refuse known private-key/credential files; no
  logging, persistence or history of content; private, request-correlated
  replies; refuse where static policy cannot be enforced.
- **Limits:** 10 MiB actual read ceiling, 2000 lines, 2000 chars/line, 50k output
  chars, a wire-byte cap, an Agent-side deadline and bounded concurrency; a
  timeout must not accumulate abandoned I/O.
- **Contract:** zero-based logical-line offsets, strictly advancing next
  offsets, page truncation distinguished from clipped lines, a revision token
  that refuses mixed revisions, negotiated support (or a proven old-Agent
  response) and never a fallback to a model turn or a local file.
- **Extends:** `file_read_handler.dart:11-14,34-55,69-75,143-162`,
  `project_env_redactor.dart:13-33`, `workspace_path_resolver.dart`,
  `workspace_tools_utils.dart`, `workspace_policy.dart:81-89`,
  `session_workspace_scope.dart`.
- **New:** `agent/lib/interfaces/runtime/workspace_file_content_reader.dart`,
  `agent/lib/capabilities/runtime/workspace_tools/workspace_file_content_policy.dart`.
- **Done when:** tests cover caller refusals with no content or metadata
  (absent, untrusted, wrong device/session, ambiguous), symlink swaps, file
  growth, secret fixtures, slow I/O, binary, paging, and the caps; the model
  tool's output and directory listing behavior are unchanged; the remaining
  swap risk is documented.

### 727 - read_workspace_file command and Client transport
- **Size:** M · **Weight:** 5 · **Order:** 3 · **Depends on:** 723 ·
  **Parallel with:** 724.
- **Goal:** Expose the reader as one negotiated gateway command and one Client
  model/transport/repository method, with one clear state per outcome and no
  model turn or local file fallback.
- **Required policy:** the handler builds the caller from the authenticated
  transport (stamped authority, bound device, envelope session); managed/remote
  admission stays the existing owner; additive capability negotiation; typed
  errors only on refusal; content never logged, persisted or in history; a
  wire-byte cap in addition to the reader's output cap. The threat model states
  the owner-only stance: static confinement plus best-effort change checks, no
  operating-system-bound open, no snapshot guarantee, and hard links or swaps
  by a program with the owner's own rights are a written limit.
- **Extends:** `workspace_command_handler.dart:174`,
  `canonical_events.dart:214-215,338-344`,
  `canonical_command_translator.dart:26`, `sanad_protocol_bridge.dart:572`,
  `server_sanad_gateway_platform.dart:47`, `capabilities.dart`,
  `workspace_commands.dart:87-108`, `conversation_commands.dart:698-701`,
  `socket_conversation_client.dart:606`,
  `socket_conversation_repository.dart:525`,
  `conversation_cache_repository.dart:498`.
- **New:** `client/lib/features/conversations/domain/models/workspace_file_content.dart`.
- **Done when:** the command round-trips through the real handler; a real
  Agent handler response feeds the real Client decoder; each error maps to a
  state; an old Agent shows one unsupported state; the threat model and
  protocol are documented and security review is required; the 390x844 panel
  smoke test still passes (no UI here).

### 724 - File tabs and the file viewer
- **Size:** M · **Weight:** 5 · **Order:** 3 · **Depends on:** 722, 723, 727.
- **Goal:** The real viewer behind the placeholder: Markdown in the existing
  renderer's safe mode (no automatic images, network or local resource loads),
  highlighted code only for small known-language inputs, lazy plain rows for
  large code/Markdown, one page at a time appended once with scroll preserved and
  stale replies dropped, a named cumulative display cap, and explicit states for
  binary/image, empty, truncated/load more, outside workspace, missing,
  unsupported and retry. Refresh re-reads from zero.
- **Extends:** `file_tool_tile.dart:261,333-350,367,369,421,485-493`,
  `app_markdown_renderer.dart:21,77-89`, `code_highlighting.dart:18,38-65,73-108`,
  `workspace_file_content.dart` (727), `right_panel_controller.dart` (721).
- **New:** `right_panel/tabs/file_viewer_tab.dart`,
  `right_panel/widgets/file_content_view.dart`,
  `client/lib/shared/widgets/code_content_view.dart`.
- **Done when:** each state renders once, paging appends without reprocessing
  earlier pages, a stale reply is ignored, the sheet's vertical drag still works
  while code scrolls horizontally and stays LTR, and the profile gate near the
  caps on a low-end phone and a fast host records frame misses, CPU and peak
  memory before any smoothness claim; the 390x844 test opens the viewer at the
  sheet's 2/3 stop (superseded by task 760) with Arabic Markdown RTL and code
  LTR.

### 725 - Open a file from the conversation
- **Size:** S · **Weight:** 3 · **Order:** 4 · **Depends on:** 724.
- **Goal:** A file name on a file tool row opens the same tab as the tree, with
  the same workspace-scoped open intent and tab identity; path semantics come
  from the Agent path model, not the phone OS; an outside path shows refusal,
  never a rebase; the panel opens if closed (at the sheet's 2/3 stop on a phone
  per task 760).
- **Extends:** `file_tool_tile.dart:17,261,369`, `tool_group_tile.dart:207`,
  `event_tile.dart:857`, `brain_activity_view.dart:1299-1344`,
  `right_panel_controller.dart`.
- **New:** the `onOpenFile` wiring from grouped and standalone rows into the
  panel.
- **Done when:** read/write/edit rows, grouped and standalone, open exactly one
  tab (second tap activates), dismiss/back behaves, no Markdown-link
  interception, no tool payload used as viewer content, and the 390x844 RTL
  test opens the sheet at the 2/3 stop with the file active.

### 726 - Panel resize handle
- **Size:** S · **Weight:** 3 · **Order:** 4 · **Depends on:** 724 ·
  **Parallel with:** 725 (host/handle files only).
- **Goal:** A sidebar-style drag handle for the docked panel: 320-380 range
  clamped by the conversation budget (>= 360), the correct opposite delta in
  RTL, keyboard and semantics, its own preference (not the sidebar's), and the
  pointer/divider treatment of `conversation_workspace_layout.dart:88-160`
  without extracting that inline widget.
- **Extends:** `right_panel_host.dart`, `conversation_workspace_layout.dart:88-160`.
- **New:** `right_panel/widgets/right_panel_resize_handle.dart`.
- **Done when:** dragging left/right grows and shrinks the panel within the
  clamp in LTR and mirrors in RTL; the conversation never goes under 360; the
  width persists for the session; keyboard and semantics tests pass; the
  390x844 test finds no handle in the sheet.

## 7. Parallel groups and release gate

- **Group 1:** 721.
- **Group 2:** 722 and 723 (different trees: Client panel vs Agent reader).
- **Group 3:** 724 and 727 (Client viewer vs the gateway command and Client
  transport).
- **Group 3:** 724.
- **Group 4:** 725 and 726 (tiles/controller vs host/handle).
- **Release gate (not a task):** the live matrix against a real daemon:
  macOS/Windows/Linux/web, native Android/iOS including landscape, narrow and
  wide, RTL, and a remote Agent with a restricted caller; the full-suite queue,
  not parallel direct runs; required cells must pass; fixes route back to the
  owning task; screenshots and the timing record live in the run workspace.

No task exceeds weight 5. The critical path is 721 -> 722 -> 724 -> 725.

## 8. Owner decisions

2026-12-22: the owner approved the proposed look (desktop dock, phone sheet, tabs) as shown.
2026-12-23: after trying the panel on the phone, the owner replaced the sheet sizing and header (task 760): two fixed stops (`2/3` and full height below the status bar) via `DraggableScrollableSheet`, one compact top row (`+` registry menu at start, scrollable tabs, fixed close button at end) with no "Panel" title and no back chevron, shared by the dock (36 px) and the sheet (visual chips 32–36 px, >= 48 px touch targets).
2026-12-24: task 808 unified the Files tree and file viewer behind one `files` tab kind (cards 480 and 497, owner card 478): the open file sits beside its tree on wide panels (tree at the logical end, search above it, name-only rows with the shared file icon library, resize handle with a 140 minimum, hide/show toggle, per-session width/visibility), a tree tap opens in the same tab, a conversation file open adds/fronts a file tab, and narrow/phone layouts are one column with the tree first and the file opening over it with a back control. Review-804 repair in the same change: the app bar reserves fixed toggle clearance on phones/narrow windows, the hidden dock and the sheet's non-presenting dock build no tab body (superseding the 804 kept-mounted body claim), `RightPanelWidths.dockWidth` is gone, and a widget test guards that an opening animation frame rebuilds neither the conversation nor the tab body.

2026-12-24 (round 2, review 808): the Files tab now has one shared header bar above both wide columns — LTR workspace-relative path with dim folders and bright basename (folders ellipsize first), copy path (disabled when no file), thin divider, collapse all (disabled with nothing open, keeps search), active-filled list-icon tree toggle, and refresh — plus the visible thin divider between file and tree. The viewer's own header, refresh, and close X are gone, leaving the tab-strip X as the only close control; no root-path row remains, the rounded filled search is first in the tree column, folder rows are chevron+name only, file rows are type-icon+name aligned beside their icon in RTL, and Arabic tooltips/targets match. Card 515 reserves 200 px for the file side beside the tree, with or without an open file, so the select-a-file hint keeps a readable width. The Files search hint uses the tree row font size. Tree taps on a file held by another Files tab front that tab. Search still filters loaded snapshots only: workspace-wide search inside unopened folders is explicitly blocked because the Client has no workspace file search command and no new protocol or whole-tree walk was added.

2026-12-24 (card 493, task 829): the desktop Client reads a workspace file straight from the disk when the app is on desktop, the selected Agent passes the one shared `isSameMachineAgent` check, and the workspace root reported by the Agent exists on this disk. The tree still comes from the Agent; phone, web and a remote Agent keep today's connection read, and the Agent, cloud server and protocol are unchanged. Flutter-decodable images up to 5 MB render from the local bytes and a larger image shows the clear localized too-large message. Every direct read compares resolved real paths without following a symlink component, refuses `.sanad` and the Sanad home, and rechecks path and stat around the opened handle so the check and the read concern the same file on macOS, Windows and Linux. Secret/key/`.env` files and private-key text keep today's Agent path: the Client cannot change or import the Agent rule, so it mirrors that rule in one module and a guard test parses the Agent's own source and fails on any drift. Any direct failure or revision mismatch falls back silently to the connection path; text keeps the 10 MiB ceiling, binary detection, paging/clip rules and changed-since behavior, and `dart:io` stays behind the existing conditional import so the Web build never includes file access.
