---
title: "Task 547 — Recent Conversations Across Devices and Sidebar View Modes"
issue: "https://github.com/EastStarAI/sanad-agent/issues/547"
status: planned
current_gate: G0
remaining_estimate: 100%
reference_grounding: "required"
evidence_id: "E547"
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

- [ ] Confirm the client-side aggregation point (`SessionSectionCache.sessionsForDevice`), the
      six-item per-section page size that makes the sidebar cache insufficient for a 20-item list,
      and the exact `Session` fields available for the row (title, device, workspace, last message).
- [ ] Confirm no existing `Tab`/`Ctrl+Tab` binding, and that `workspace_shortcut_handler.dart` is the
      single owner for the new chords.
- [ ] Confirm the sidebar section order (`Schedules` → new mode switch → `Workspaces`) and that the
      list body is a `CustomScrollView` whose scroll offsets must be kept per mode.
- [ ] Author the `E547` reference-grounding packet and record its fingerprint in the task frontmatter.
- [ ] Record that the refresh bugs #542 and #510 are not made worse by the new mode.

### G1 — Aggregate list and cubit

- [ ] Add the per-device recent-conversations fetch (limit 10) with a monotonic request token so an
      older answer can never overwrite a newer one.
- [ ] Merge and deduplicate by session id, sorted by the shared recency comparator; offline devices
      fall back to cached sessions.
- [ ] Add a dedicated cubit and state (initial, loading, partial, error, retry) in a new file; do not
      grow `session_cubit.dart`, which is ratcheted at 1216 lines.
- [ ] Unit coverage: merge/dedupe/order, offline contribution, one failing device leaving the others
      intact, stale response rejection.

### G2 — All-devices switcher window

- [ ] Overlay presentation: dialog on desktop, full-height bottom sheet on compact layouts, reusing
      the conversation-search pattern.
- [ ] Row: title, device name, workspace name under it, running/attention marker, and a disabled
      state with a reason for devices that are offline.
- [ ] Keyboard: `Ctrl+Tab` / `Ctrl+Shift+Tab` with tap-jump, hold-to-reveal at 220 ms, commit on
      Ctrl release, `Enter` commit, `Esc` cancel; `includeRepeats: false`; `Tab` intercepted before
      focus traversal while the overlay is open.
- [ ] Cross-device open: switch active device, select the session, route to it; never leave the
      route and the presented conversation describing different devices.
- [ ] Widget coverage: overlay open/cycle/commit, chord mapping, missing key-up recovery.

### G3 — Sidebar view modes

- [ ] `Recent` control beside the device selector; mode switch `Workspaces` ⟷ `All conversations`
      pinned outside the scrolling list.
- [ ] Rename the unscoped section to `No workspace` and keep the string key ownership in
      `app_en.arb` / `app_ar.arb`.
- [ ] Persist the selected mode as an app-level sidebar preference and restore it at startup; keep a
      separate scroll offset per mode.
- [ ] Flat mode rows carry the workspace name under the title and keep the existing row keys used by
      tests and automation.
- [ ] Coverage: mode switch, persistence, row composition, and no conversation rendered twice inside
      either mode.

### G4 — Verification

- [ ] `fvm flutter analyze` clean in `client/`.
- [ ] Focused unit/widget tests for G1–G3, and the full client fast suite if the sidebar or shortcut
      surface proves broad.
- [ ] Live UI gate per `sanad-client-tester`: launch the driver-enabled runtime for this worktree,
      require `sanad-dev status` to prove the worktree badge, then snapshot → tap the `Recent`
      control by key → verify both modes render and rows show workspace and device names →
      `Ctrl+Tab` cycle with auto-repeat suppressed → release commits and routes → confirm an offline
      device row is visible and not openable; capture screenshots as evidence.
- [ ] Update `docs/product/client_interface.md`, `docs/technical/client_conversation_navigation.md`,
      `docs/llms.txt`, and `docs/technical/client_multilanguage.md` when the string inventory changes.
- [ ] Run `graphify update .`.

## Acceptance criteria

- [ ] Given two connected devices with recent conversations, when the user opens the switcher, all
      cached conversations render immediately and each device's newest ten appear after its response
      arrives, ordered by newest user message.
- [ ] Given a device that is offline, when the switcher is open, its cached conversations are listed
      and cannot be opened, with a visible reason.
- [ ] Given the switcher is open, when the user presses `Ctrl+Tab` repeatedly and releases `Ctrl`,
      the highlighted conversation opens on its own device.
- [ ] Given the switcher is open, when the user presses `Esc` or the release event never arrives, the
      overlay closes without changing the open conversation.
- [ ] Given the sidebar, when the user switches to `All conversations`, every conversation of the
      active device appears exactly once with its workspace name, and switching back restores the
      workspace tree unchanged.
- [ ] Automated coverage proves the aggregation order, the offline fallback, the stale-response
      rejection, and both responsive presentations.

## Definition of Done

- [ ] All gates closed with recorded evidence.
- [ ] Analyzer and focused tests green; broad suite run when the change surface requires it.
- [ ] Live UI evidence captured for both surfaces and both layouts.
- [ ] Owning docs, `docs/llms.txt`, and localization strings updated in the same session.
- [ ] Graph updated.
- [ ] No protocol, persistence-schema, or file-size-ratchet regression.
