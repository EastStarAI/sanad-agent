---
title: "Task 547 — Recent Conversations Across Devices and Sidebar View Modes"
issue: "https://github.com/EastStarAI/sanad-agent/issues/547"
status: in_progress
current_gate: "G4 — live acceptance ran: five behaviors passed, one blocked (multi-device proof); both defects it found were repaired and re-reviewed"
remaining_estimate: 15%
reference_grounding: "required"
evidence_id: "E547"
packet_fingerprint: "sha256:8f1034e285dd2fbb0591c999afdd9ea87c8f74aba2b2252ef369438d0fbb62fe"
---

# Task 547 — Recent Conversations Across Devices and Sidebar View Modes

## Goal

Let a user reach their newest conversations in one step, on the current device and across every
connected device: a flat "all conversations" sidebar mode for the active device, and a VS
Code-style all-devices switcher opened by a small `Recent` control and by `Ctrl+Tab`.

## Locked decisions

- **Two surfaces, one data path.** Both read the same merged, recency-sorted conversation list; only
  the scope label differs.
- **Naming is fixed and each label names one axis:**
  - sidebar toggle: `Workspaces` ⟷ `All conversations`
  - renamed unscoped section: `No workspace` (was `Conversations`)
  - floating window: `All devices`
  - no view is named after time, and no label is reused for two scopes.
- **No protocol change.** The daemon already answers a device-wide recency query
  (`get_sessions` without `workspace_id`, ordered by `last_user_message_at DESC`). The client's
  `SessionQueryRequest` already expresses it.
- **Cache first, then refresh.** The list paints from the client cache immediately. Opening the
  switcher issues one `get_sessions` request per **online** device with `limit = 10` and merges the
  answers. Offline devices contribute their cached sessions only. No empty-state spinner replaces
  visible content, and no new persisted cache slice is introduced.
- **Ordering.** Newest user message first in both surfaces. The switcher ring uses the same order
  (Hermes desktop precedent), not MRU.
- **Shortcut.** `Ctrl+Tab` forward and `Ctrl+Shift+Tab` reverse, matching the reference client:
  a quick tap jumps immediately; holding Tab past ~220 ms, or pressing Tab again while Ctrl is
  down, reveals the window; releasing Ctrl commits the highlighted conversation; `Enter` commits and
  `Esc` cancels. A missing key-up must never strand the overlay.
- **Navigation-only surfaces.** No rename, delete, or load-more inside the new views; conversation
  management stays where it is.
- **Cross-device open.** Choosing a conversation owned by another device switches the active device,
  selects the session, and routes to it. Offline devices stay visible and are not openable.
- **Out of scope:** date dividers, filters, token/cost/pull-request ordering, manual ordering, a
  pinned section, and always-on per-device session subscriptions.

## Reference grounding

- Hermes desktop client (Electron), evidence packet `E547`:
  - `store/session-switcher.ts` — reveal/commit state machine, `SWITCHER_REVEAL_MS = 220`,
    `commitOnCtrlUp`, `switcherJustClosed`.
  - `lib/keybinds/actions.ts` — `session.next` / `session.prev` default chords and macOS
    alternatives.
  - `app/hooks/use-keybinds.ts` — keydown/keyup wiring and the missing-key-up guard.
  - `app/chat/sidebar/filter-menu.tsx`, `i18n/en.ts` — naming by grouping dimension, `No workspace`
    label.
- Adopt: reveal/commit semantics, chord set, naming discipline. Reject: interval polling, token and
  cost orderings, filters, manual ordering.

## Gates

### G0 — Discovery and evidence

- [x] Confirm the client-side aggregation point (`SessionSectionCache.sessionsForDevice`), the
      six-item per-section page size that makes the sidebar cache insufficient for a 20-item list,
      and the exact `Session` fields available for the row (title, device, workspace, last message).
- [x] Confirm no existing `Tab`/`Ctrl+Tab` binding; the new chords are owned in one place,
      `recent_switcher_host.dart`, while `workspace_shortcut_handler.dart` keeps the sidebar
      shortcuts.
- [x] Confirm the sidebar section order (`Schedules` → new mode switch → `Workspaces`) and that the
      list body is a `CustomScrollView` whose scroll offsets must be kept per mode.
- [x] Author the `E547` reference-grounding packet and record its fingerprint in the task frontmatter.
- [x] Record that the refresh bugs #542 and #510 are not made worse by the new mode.

### G1 — Aggregate list and cubit

- [x] Add the per-device recent-conversations fetch (limit 10) with a monotonic request token so an
      older answer can never overwrite a newer one.
- [x] Merge and deduplicate by session id, sorted by the shared recency comparator; offline devices
      fall back to cached sessions.
- [x] Add a dedicated cubit and state (initial, loading, partial, error, retry) in a new file; do not
      grow `session_cubit.dart`, which is ratcheted at 1216 lines.
- [x] Unit coverage: merge/dedupe/order, offline contribution, one failing device leaving the others
      intact, stale response rejection.

### G2 — All-devices switcher window

- [x] Overlay presentation: in-app `Stack` overlay — a top-anchored panel at 96 px on desktop,
      a bottom-anchored sheet capped at 70 % height on compact layouts.
- [x] Row: title, device name, workspace name under it, and a disabled state with a visible reason
      for devices that are offline.
- [x] Row running/attention marker — the row's leading slot is the shared
      `ConversationStateIndicator`, so a question, a permission request, a
      blocked, waiting, stopping, queued or running session reads exactly as it
      does in the sidebar. Evidence: `test/widget/recent_conversation_row_test.dart`
      (every state at the sidebar's `16 px` slot and `14 px` icon, with its theme
      role) and the architecture guard in
      `test/unit/conversation_state_indicator_test.dart`.
- [x] Workspace label: registered workspace name, then the reported name when it is human, then the
      workspace folder name, and the segment is omitted when none exists. A raw identifier can never
      reach a label. Evidence: `test/unit/workspace_display_name_test.dart`,
      `test/widget/recent_switcher_host_test.dart` ("an unresolved workspace never renders its
      identifier in a row"), `test/widget/sidebar_view_mode_test.dart` ("an unresolved workspace
      shows its folder, never its identifier").
- [x] Keyboard: `Ctrl+Tab` / `Ctrl+Shift+Tab` with tap-jump, hold-to-reveal at 220 ms, commit on
      Ctrl release, `Enter` commit, `Esc` cancel; `includeRepeats: false`; `Ctrl+Tab` resolves to
      the switcher instead of focus traversal.
- [x] Cross-device open: switch active device, select the session, route to it; never leave the
      route and the presented conversation describing different devices.
- [x] Lost-release recovery is bounded at `900 ms` and never waits while the user is looking at a
      stale overlay: window blur and focus loss close on the same frame, and `Esc` cancels with or
      without the modifier, including a press the Client never saw released.
- [x] Widget coverage in `test/widget/recent_switcher_host_test.dart`: overlay open/cycle/commit,
      chord mapping, cross-device commit, both responsive presentations, missing key-up recovery
      through all three guards, and `Esc` without a modifier.

### G3 — Sidebar view modes

- [x] `Recent` control beside the device selector; mode switch `Workspaces` ⟷ `All conversations`
      pinned outside the scrolling list.
- [x] Rename the unscoped section to `No workspace` and keep the string key ownership in
      `app_en.arb` / `app_ar.arb`.
- [x] Persist the selected mode as an app-level sidebar preference and restore it at startup.
- [ ] Keep a separate scroll offset per mode — not implemented: each mode builds its own scroll view
      at the same tree position, so the offset resets on every switch.
- [x] Flat mode rows carry the workspace name under the title and keep the existing row keys used by
      tests and automation.
- [x] Coverage: mode switch, persistence, row composition, and no conversation rendered twice inside
      either mode.

### G4 — Verification

- [x] `fvm flutter analyze` clean in `client/`.
- [x] Focused unit/widget tests for G1–G3, and the full client fast suite if the sidebar or shortcut
      surface proves broad.
- [ ] Live UI gate per `sanad-client-tester`: launch the driver-enabled runtime for this worktree,
      require `sanad-dev status` to prove the worktree badge, then snapshot → tap the `Recent`
      control by key → verify both modes render and rows show workspace and device names →
      `Ctrl+Tab` cycle with auto-repeat suppressed → release commits and routes → confirm an offline
      device row is visible and not openable; capture screenshots as evidence.
- [x] Update `docs/product/client_interface.md`, `docs/technical/client_conversation_navigation.md`,
      `docs/llms.txt`, and `docs/technical/client_multilanguage.md` when the string inventory changes.
- [ ] Run `graphify update .` — the `graphify` CLI is not installed on this host; deferred to the delivery environment.

## Acceptance criteria

- [ ] Given two connected devices with recent conversations, when the user opens the switcher, all
      cached conversations render immediately and each device's newest ten appear after its response
      arrives, ordered by newest user message.
- [ ] Given a device that is offline, when the switcher is open, its cached conversations are listed
      and cannot be opened, with a visible reason.
- [x] Given the switcher is open, when the user presses `Ctrl+Tab` repeatedly and releases `Ctrl`,
      the highlighted conversation opens on its own device. Evidence:
      `test/widget/recent_switcher_host_test.dart` — "holding the chord opens the window and
      releasing commits the highlight", "a second press opens the window and cycles instead of
      navigating", "releasing Ctrl opens a conversation owned by another device".
- [x] Given the switcher is open, when the user presses `Esc` or the release event never arrives, the
      overlay closes without changing the open conversation. Evidence: the same file — "Escape
      cancels without changing the open conversation" and the three "a lost key-up closes the
      window …" cases (window blur, focus loss, bounded timeout).
- [x] Given the sidebar, when the user switches to `All conversations`, every conversation of the
      active device appears exactly once with its workspace name, and switching back restores the
      workspace tree unchanged. Evidence: `test/widget/sidebar_view_mode_test.dart`.
- [x] Automated coverage proves the aggregation order, the offline fallback, the stale-response
      rejection, and both responsive presentations. Evidence:
      `test/unit/recent_conversations_cubit_test.dart` (five cases) and the presentation case in
      `test/widget/recent_switcher_host_test.dart`.

## Definition of Done

- [ ] All gates closed with recorded evidence.
- [ ] Analyzer and focused tests green; broad suite run when the change surface requires it.
- [ ] Live UI evidence captured for both surfaces and both layouts.
- [ ] Owning docs, `docs/llms.txt`, and localization strings updated in the same session.
- [ ] Graph updated.
- [ ] No protocol, persistence-schema, or file-size-ratchet regression.

## Execution Record

Date: 2026-12-14
Gate: G0 → G1 → G2 → G3 → G4 (static) complete; live gate open.

Files added (client):

- `lib/features/conversations/domain/models/recent_conversation.dart`
- `lib/features/conversations/domain/utils/session_recency.dart`
- `lib/features/conversations/presentation/bloc/recent_conversations_cubit.dart`
- `lib/features/conversations/presentation/bloc/recent_conversations_state.dart`
- `lib/features/conversations/presentation/bloc/sidebar_view_mode_cubit.dart`
- `lib/features/conversations/presentation/widgets/recent/recent_conversation_row.dart`
- `lib/features/conversations/presentation/widgets/recent/recent_switcher_machine.dart`
- `lib/features/conversations/presentation/widgets/recent/recent_switcher_overlay.dart`
- `lib/features/conversations/presentation/widgets/recent/recent_switcher_host.dart`
- `lib/features/conversations/presentation/widgets/sidebar/sidebar_recent_conversations_section.dart`
- `lib/features/conversations/presentation/widgets/sidebar/sidebar_view_mode_switch.dart`

Files changed (client):

- `presentation/widgets/sidebar/device_workspace_sidebar.dart` — pinned view-mode switch, flat body, new-conversation/selection wiring.
- `presentation/widgets/sidebar/sidebar_device_header_bar.dart` — `recent_conversations_btn` beside the device selector.
- `presentation/widgets/sidebar/conversation_sidebar_scope.dart` — provides `SidebarViewModeCubit` and `RecentConversationsCubit`.
- `features/home/data/sidebar_preferences.dart` — persisted `SidebarViewMode`.
- `features/home/presentation/screens/home_screen.dart` — wraps the shell in `RecentSwitcherHost`.
- `lib/l10n/app_en.arb`, `lib/l10n/app_ar.arb` — new keys; `conversationsSection` now reads `No workspace` / `بلا مساحة عمل`.

Tests:

- `test/unit/recent_switcher_machine_test.dart` (9 cases) — tap/hold/second-press, wrap both directions, release commit, lost release, escape, enter, single-item guard.
- `test/unit/recent_conversations_cubit_test.dart` (5 cases) — merge/order/dedupe, offline cache fallback with no query, one failing device keeps the others, stale generation rejected, loading→ready.
- `test/widget/sidebar_view_mode_test.dart` (6 widget cases + persistence) — tree mode, flat mode with workspace metadata and exactly-once rendering, the flat list showing the live conversation state, restore, an unresolved workspace never showing its identifier, remembered preference.
- `test/widget/recent_switcher_host_test.dart` (17 cases) — quick tap, hold, second press, chord mapping, `Enter`, `Esc` (open, pending press, and with no modifier), cross-device commit, both responsive presentations, the three lost-release guards, the unresolved-workspace row label, and the window rendering the sidebar's question vocabulary.
- `test/unit/workspace_display_name_test.dart` (17 cases) — identity shapes, folder fallback, `exec_root` labels, registered-name precedence, and ingestion through `Session.fromJson` / `withOwnedSessionUpdate`.
- `test/widget/device_workspace_sidebar_structure_test.dart` — heading assertions updated for the two `Workspaces` labels and the renamed `No workspace` group.
- `test/unit/conversation_state_indicator_test.dart` (4 cases) — the one state mapping (question vs permission, every execution state) and the architecture guard that the state icons live only in the shared indicator and the device identity is reused, never rebuilt.
- `test/widget/recent_conversation_row_test.dart` (8 cases) — macOS and Windows glyphs, the device name, the green online dot, the grey offline dot with an unopenable row, and every state visual (question, permission, running, blocked, waiting, stopping, queued, normal) at the sidebar size.

Verification evidence:

- `flutter analyze` → `No issues found!`
- `flutter test` (full client suite) → `+3044 ~3 -0`, all passed; 3 skips are the browser-only web guard.
- `flutter test test/guards/file_size_ratchet_guard_test.dart` → passed; `home_screen.dart`
  stays under the limit at 956 lines after reverting an accidental formatter pass.
- `resolve_packet.sh 547` → `status=ready`, fingerprint `sha256:8f1034e2…62fe`.

Live-verification fixes (2026-12-14, second round):

- **Opaque workspace id in the row subtitle.** A live run rendered `1w · c4963f85-…` where a
  workspace name belongs. Root cause: `workspace_name` from the Agent can be the workspace's opaque
  id, and the Client's synthesized workspace for an unregistered workspace used the id as its name.
  Fix: one resolver (`domain/utils/workspace_display_name.dart`) in a fixed order — registered
  workspace name, reported name when human, workspace folder name, then omit — applied at ingestion
  (`Session.fromJson`, `Session.withOwnedSessionUpdate`), in the recent projection (with the cache's
  registered names), and in every label surface (row, sidebar group header, search results,
  conversation context line, composer chip, New Task title, workspace inventory parsing).
  Before/after: with the fix reverted, both the sidebar and switcher row tests find the raw id
  (`Found 2 widgets with text containing c4963f85-…`) and the `Session` tests read the id back.
- **Slow lost-release fallback.** The fallback was `10 s`, so a desktop that grabbed the chord
  (XFCE/Windows `Ctrl+Esc`) could leave a stale overlay on screen. Fix: the fallback is
  `900 ms`, window blur and focus loss already close on the same frame, and `Esc` now cancels an
  open window or a pending press without consulting the modifier. Before/after: with the old
  constant the bounded-timeout test fails on `Duration(0:00:10)` and the pending-press `Esc` test
  finds the revealed window.

Presentation unification (2026-12-14, third round):

- **Device identity.** The window named the owning device as a bare string. One widget,
  `DeviceIdentity` (`client/lib/features/devices/presentation/widgets/device_identity.dart`), now
  renders the operating-system glyph, the name and the reachability dot (green online,
  `0xFF9E9E9E` offline), and the sidebar header, its device menu, the conversation context line and
  the window's metadata line all use it. The dot is now painted for offline devices as well — the
  deliberate behaviour change that makes "offline" a colour on every surface instead of only an
  absent action. `RecentConversation` carries the owning `DeviceConfig` (its id, name and
  reachability are projections), so the glyph follows the platform metadata instead of a guess.
- **Conversation state.** The window's static chat glyph is gone. `ConversationStateIndicator`
  (`client/lib/features/conversations/presentation/widgets/conversation_state_indicator.dart`)
  holds `ConversationVisualState`, `conversationVisualStateOf` and the busy dot, and both the
  sidebar rows and the window read it at a `16 px` slot with a `14 px` icon. The sidebar keeps
  `sidebar_session_busy_indicator`, `sidebar_busy_dot_static` and `sidebar_busy_dot_animated`; the
  window uses `conversation_state_*`. `RecentConversationAttentionRow` binds a row to
  `SessionState.attentionStateFor` and is used by both surfaces, so neither decides the state.
- Tests: mapping + architecture guard (4), row identity and every state (8), one window case, one
  flat list case. The architecture guard fails if either consumer reintroduces a state icon or a
  `buildIcon` call.

Review repairs (2026-12-14, independent review):

- **A stray `Ctrl` release dismissed a pointer-opened window.** `openFromButton` never arms
  the lost-release guard, but the modifier key-up handler did not check that, so any `Ctrl`
  press/release while the window was open ran `releaseModifier()` and closed it — with the
  highlight committing whenever it had moved. The handler now returns early unless a `Tab`
  press put the window under the modifier's control, so a pointer-opened window is dismissed
  only by `Esc`, a row, or the barrier. Evidence: `test/widget/recent_switcher_host_test.dart`
  — "a Ctrl release does not dismiss a window the pointer opened" fails with the guard absent
  and passes with it.
- **`home_screen.dart` wrapper indentation.** The `RecentSwitcherHost` wrap left
  `HomeShellScaffold`'s arguments and its closing parenthesis at the previous nesting level.
  Whitespace only; the file stays at 956 lines and inside the ratchet.

Notes:

- The daemon needed no change: `get_sessions` without `workspace_id` already returns a device-wide recency list.
- `flutter pub get` and `flutter gen-l10n` ran in this worktree; generated localization files are git-ignored.
- The live UI gate (G4) ran: five behaviors passed, one is blocked (the multi-device path), and the two defects it found were repaired and re-reviewed (see the live-verification fixes and the independent review below).
- The four absences the implementer declared are judged: an offline device's cached row is represented
  by reachability (grey dot, `Offline`, inert tap), not by a current state, and that is documented;
  "no snapshot" and `idle` deliberately render nothing; a withdrawn request cannot be mistaken for a
  permission because `SessionAttentionVisualState.userQuestionOrPermission` is produced only while a
  request is pending (`session_attention_state.dart`); and the dense identity is the same widget with
  smaller `iconSize`/`dotSize`, not a second composition.
- Consequence of the short fallback: a user who opens the window with the chord and then holds `Ctrl` without pressing any key for `900 ms` is dismissed without navigating. That is the intended bound for a grabbed chord; a pointer-opened window is not armed at all.

Live-verification fixes (2026-12-14, fourth round — two defects found by live acceptance):

- **The window went empty while the daemon held the conversations.** Observed: no rows for about
  thirteen minutes while all three sessions stayed in the store and in the sidebar, and no
  `get_sessions` request in the device log even though the window was opened repeatedly. Root cause
  reproduced: the projection was rebuilt only on construction, on a refresh intent, and on a device
  registry change; it never followed the store, and `_publish` can only render a device it knows
  from the registry. In the startup/reconnect/inventory frame the registry reports no agents, so the
  projection empties while the store still holds every conversation, and `refreshAll` finds no
  online device to ask — which is exactly the missing request. The cheap read had the second half of
  the defect: `getSessions` answers from the transport's session-query cache, so re-opening could
  replay the empty answer with no socket command at all.
  Fix: the cubit subscribes to the cache snapshot stream (republishing only when the projection
  actually changes), remembers every device config the registry has reported and keeps rendering a
  device whose sessions the store still holds, drops that memory only when neither the registry nor
  the store knows the device, and issues the authoritative `refreshSessions` on open whenever the
  projection is empty or a device failed last time. A chord press with fewer than two known rows now
  refreshes instead of returning silently, and an empty projection the device failed to refresh
  renders `conversationsUnavailable` instead of `noRecentConversations`.
  Evidence: with the cubit reverted, four cases fail — "a session that reaches the store after
  construction appears without a device query", "a device registry gap never blanks rows the store
  still holds", "an empty projection re-reads the device instead of trusting the cached answer", "a
  device that failed last time is re-read authoritatively on the next open" — and the widget case
  "opening the window shows conversations the store holds while the device registry is empty" finds
  zero rows instead of four. All pass with the fix.

- **`Ctrl+Tab` was dead while a permission card owned focus.** Reproduced: the permission card takes
  focus when it appears, and answering it removes the card without returning focus to the composer,
  so the primary focus falls to the route's own `FocusScopeNode` — above the shell's `Shortcuts`. A
  focus-scoped binding only fires while a focused widget inside the host subtree has the host as an
  ancestor, so the chord did nothing until the user clicked something focusable ("clicking elsewhere
  restores it"). Fix: the host claims `Ctrl+Tab` / `Ctrl+Shift+Tab`, `Enter` and `Esc` in its global
  `HardwareKeyboard` handler, which runs before the focus system dispatches the event, and claims the
  chord only while the shell's own route is current so a pushed route or a dialog keeps its keys.
  The `Shortcuts`/`Actions` mapping and its two intent classes are gone, so there is one owner and no
  double step; auto-repeat is a `KeyRepeatEvent` and is not a second press; plain `Tab` traversal,
  letters, and composing are untouched.
  Evidence: "the chord opens the window after an answered permission card drops focus" finds no panel
  with the host reverted and the panel after the fix; "a focused composer field keeps its typing and
  plain Tab" passes in both directions.

Not proven here: the multi-device live path (a second real device) stays a declared blocker, and the
exact live focus state that killed the chord was reproduced as the state an answered permission card
leaves behind (focus on the route scope), not from a recorded session trace.

Independent review (2026-12-14):

- Reverting the four source files to `05fdac9e` reproduces every claimed failure: the cubit cases read
  `Expected: ['sidebar-1'] / Actual: []`, `Expected: an object with length of <1> / Actual: []`
  (`has length of <0>`), `Expected: <0> / Actual: <1>` on the cheap read, and
  `Expected: ['flaky-1', 'cached-1'] / Actual: ['cached-1']`; the two widget cases read
  `Found 0 widgets with type "RecentConversationRow"` instead of four and
  `Found 0 widgets with key [<'recent_switcher_panel'>]`.
- Two laws the fix states had no coverage, so the review added them:
  "a route pushed above the shell keeps the chord" (fails with `Found 1 widget with key
  [<'recent_switcher_panel'>]` when the route gate is removed) and "an auto-repeated Tab is a held
  key, not a second press" (fails with the highlight reading `s2` instead of `s4` when a repeat is
  treated as a press).
- The `Shell Keyboard` bullet in `client/lib/features/conversations/AGENTS.md` claimed route
  currency for `Esc` and listed `Enter` nowhere, and named a dialog as a case the global handler
  fixes while the same sentence keeps it out of the chord's reach. It now states the gates the code
  implements: the chord is route-gated, `Enter` holds only while the window is open, and `Esc` while
  the switcher holds an open window or a pending press. `docs/technical/client_conversation_navigation.md` carries the same correction, and its
  "a registry gap can never empty a projection" now names the precondition that makes it true — the
  registry has reported the device at least once, because a never-seen device has no identity to
  render.

