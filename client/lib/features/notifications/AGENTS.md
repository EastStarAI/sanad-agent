# Notifications Feature Contract

## Scope
This contract applies to `client/lib/features/notifications/`.

## Authority
- The Agent owns every Agent-notification decision: whether an event notifies, its
  kind, its urgency, its copy, its redaction, its collapse identity, its expiry,
  and its target. This feature projects that decision and never derives one from
  conversation content, session state, or a run outcome.
- The taxonomy has exactly six Agent-owned kinds in Settings order:
  `permission_request`, `user_question`, `completed`, `failed`,
  `scheduled_result`, and `background_task_done`. The Client raises no kind of
  its own. Retired `blocked` and `provider_quota` tokens fold into `failed`;
  retired Client-only `connection_lost` and `auth_required` are removed from the
  taxonomy, Settings, and copy.
- Desktop delivery is local. No push provider, no token, and no relay call exists
  for a desktop Client; the event arrives over the existing local or cloud socket
  and the Client presents it.
- Mobile delivery is a wake-up only. The hosted relay resolves a target to device
  tokens; the Client owns the token lifecycle and the foreground decision. No
  provider credential or `google-services.json` is committed in the public
  repository (Android compiles `firebase-messaging` and applies
  `com.google.gms.google-services` only when `google-services.json` exists;
  without it Firebase stays uninitialized and no device registers), and the token
  never reaches the Agent, a log line, or workspace state.
- Web delivery adds a browser wake-up, never a decision. A visible tab receives
  the envelope and decides with the same display policy; with no visible tab the
  owned worker renders the Agent's already-redacted copy from the payload alone.

## Pipeline Ownership
- `NotificationPayload.fromEvent` is the only parser of the Agent payload, and it
  is tolerant by design: an unknown field is ignored, an unknown kind or a
  missing session identity rejects the whole notification.
- `NotificationDisplayPolicy.decide` is the only place that answers "does this
  reach the operating system?". Its inputs are injected, so the matrix is proven
  by tests rather than by a socket, a window, or a platform. The service passes
  `seenByUser` from `NotificationSeenOwner`, so local display and the mobile
  foreground policy use the same answer; the presence fallback remains for a
  caller with no owner (an ask requires its session and pending request, a
  result only the visibly mounted conversation).
- `NotificationSeenOwner` is the one Client owner that decides whether the user
  is seeing an item (`docs/product/notification_policy.md` §2): the conversation
  is in front (open, window visible, lifecycle resumed), the item is on screen
  (conversation end at bottom, or visible ask card), and on desktop/web the user
  interacted with Sanad within the last minute; on a phone the first two are
  enough. The timeline end starts unknown (`atEnd == null`) until the timeline
  reports its real scroll position, so an unreported surface never counts as
  seen. It is evaluated continuously with an injected clock/timer, not only on
  arrival. A result ends when seen; an ask seen holds silently while still seen
  and resumes the normal path when the user leaves or the last seeing device
  disconnects. Explicit use (opening a conversation, sending a message, or a
  notification tap) always reports device used to the selected Agent that owns
  the action, not the previous viewport's Agent; passive interaction stays
  throttled but reports again after another device's coarse `last_used`
  handoff. A capable Client sends `notification.device_used` with
  `announce_only: true` once per connection when a transport becomes ready, so
  a restarted Agent learns a connected watcher without treating the connection
  as use or publishing last-used. `NotificationPolicyReporter`
  reports only `seen: true` / `seen: false` changes and last-used device to the
  owning Agent, only after it advertises `notification_policy_v1`, never raw
  pointer/scroll/key activity; an unsent `seen: true` is retried once when
  transport and capability become ready if the item is still seen, a stale
  report is rechecked and dropped immediately before sending, and a dropped
  report clears the owner's reported mark so returning reports again. An older
  Agent receives nothing and keeps the earlier behavior without an error.
- `NotificationService` owns the single path both transports feed. It dedupes by
  canonical `event_id` through a private `EventDeduplicator` called without a
  payload fingerprint: the transport-shared instance keys on `event_id` plus a
  payload hash and therefore cannot prove that two route copies are one
  notification. The identity is claimed by a step that is actually
  presented, or retired by the withdrawal of that exact ask even when nothing
  was shown, so a suppression (on screen, another target, the replay window, a
  permission, a preference) leaves the ask free for its later escalation while
  two route copies of a shown step still collapse to one; a late copy of a
  retired ask cannot ring, a newer ask keeps its own identity and stays
  eligible, and the durable ask record is the same claim across a restart on
  every platform. A temporary `notification.withdraw` with reason `seen` is
  not a retirement only for an ask: its identity and seen record are forgotten
  so the Agent's resumed dispatch can display again, and the ask stays tracked
  in the owner until answered or ended so leaving still reports
  `seen: false`. The same `seen` withdrawal for a finished-work result retires
  its identity so a late copy cannot ring. A silent
  `notification.visibility_check` is answered through the owner without
  displaying anything, and the Client never shows the query; a positive answer
  for an ask registers it in the owner as already reported so leaving still
  reports `seen: false`.
  addressed to another Client instance (`NotificationPayload.isAddressedTo`);
  an unreadable, absent, or unknown target is kept so an older Agent never
  loses a notification. A one-shot `escalation` or `immediate` step bypasses the
  post-connect replay window, which the still-replayable `origin` step keeps.
- `NotificationCollapseKey` owns replacement identity: `session_id + kind`
  derives one OS notification id, and an Agent-supplied key is accepted only when
  it matches that derivation.
- `NotificationQuietWindow` suppresses the OS notification after every socket
  connect. It never suppresses in-app state: the conversation path does not
  consult it.
- `NotificationAskRegistry` is the Client's bounded record of pending asks, so an
  approval from a notification can fail closed without a mounted conversation
  surface. It is fed by live ask events and by the cold-start `session_history`
  reply's `pending_permission_requests` list and legacy
  `pending_permission_request` singleton; a snapshot never overrides an existing
  or proven-resolved ask. A `stopped` event with non-empty `kept_request_ids` keeps a matching
  pending ask pending and does not mark the session terminal; a non-kept ask is
  resolved by its own request id only, and the Agent's withdrawal remains the
  one owner of ending a kept ask's notification.

## Mobile Delivery Ownership
- `MobilePushMessage` reads only the canonical `sanad_envelope` JSON (§7.11) so
  `NotificationPayload.fromEvent` remains the only parser on every transport; a
  second parser or flat-key fallback is not allowed.
- `MobilePushTransport` is the only push platform boundary. It carries messages,
  interactions, and the device token, and it decides nothing. A build with no
  provider resolves a total no-op.
- `MobilePushTokenRegistrar` owns the token lifecycle: register after
  authentication, refresh on rotation, re-register on reconnect (an unchanged
  acknowledged token is announced again, because the relay resolves the account
  from the authenticated socket), and withdraw on
  logout, session revocation, and account deletion. A withdrawal is durable: it
  is recorded before it is sent and flushed on the next authenticated connection
  ahead of any registration, because the account lifecycle tears the cloud socket
  down before this pipeline sees the logout. The record is the only persisted form
  of the token, it is bounded, and it is deleted once the relay accepts the
  withdrawal; diagnostics use the fingerprint alone.
- `MobileNotificationCatalog` owns the channel and category inventory. Every
  channel is created high importance before any delivery, one per kind, and a
  payload hint is honoured only when it matches the identity the Client owns.
- `MobileForegroundPolicy` is the only foreground rule, and it reuses
  `NotificationPresence.showsAsk` rather than re-deriving presence. The exact
  visible session is in-app only; any other session is a heads-up banner.
- `MobilePushService` adds sequencing only: an arrival goes through the existing
  display pipeline (so preferences, permission, collapse, quiet window, and
  `event_id` dedupe against the socket copy apply unchanged), and an interaction
  requires an authenticated session and goes through the existing action router.
  A terminated Client renders from the payload alone and answers nothing until
  its pending ask arrives in a live event or the session's `session_history`
  reply. On both phones, an open tap still waits on
  `GatewayConnectionCubit` bootstrap readiness, matches its explicit `device_id`
  against exactly one inventory row, verifies session membership strictly
  against that origin device (refreshing via
  `ConversationRepository.refreshSessions` on a cache miss), and rechecks
  account/session generation and expiry. An Allow or Deny decision is instead
  decided by the ask itself: the pending ask from either source must carry the
  notification's exact session and request id, its own device scope routes the
  response, and the device inventory never gates it on either iPhone or Android.
  While a decision waits, the ask's own session is read once the connection is
  ready through the non-activating `get_session_history` query (smallest page),
  whose reply feeds the registry on the socket streams without activating or
  storing that session in the open conversation.
  The ask wait is bounded (`MobilePushService.askWaitTimeout`, 15 s) from the
  moment the app takes the press (draining the native queue at start or
  receiving the live interaction), not from a native press timestamp; a
  proven-resolved or expired ask stays stale. A press while offline or before
  the devices are known retries inside that same bound and sends once when it
  can; when the bound ends without a sent answer, the ask's conversation opens
  through `openVerifiedPushSession` (never the active-device fallback), and if
  even that cannot open, the press stays unacknowledged for the next start.
  `answered` is returned only after the command left for the ask's own Agent,
  and `opened` only after a conversation was really opened; otherwise the press
  is neither acknowledged nor marked sent. A repeated press for the same ask
  sends no second decision in the same run. Nothing is persisted across a
  process close: the ask stays pending on the Agent and the user answers it in
  the conversation. A sign-out or account switch during the wait drops the
  press without answering or opening. The native queue keeps a press until its
  decision was answered or its conversation was opened, and only then
  acknowledges its `tap_id`; a dropped, stale, expired, signed-out, or
  account-switched press is not acknowledged. Drained and live interactions
  share one serial lane so acknowledgement order equals tap order; the pending
  snapshot reserves that lane first, so a live tap arriving while it is read is
  handled after the drained taps, and each tap keeps the account generation,
  origin device, and request id it arrived with. Desktop and browser presses
  keep the zero-wait behaviour: a decision with no pending ask stays stale and
  never falls back to opening a conversation.
  Android launcher
  intents strip `flutter_local_notifications` action/extras when `sanad_envelope`
  is present (keeping local-only intents unchanged), pass only `sanad_envelope`
  with `action_id = \"open\"` (ignored when Firebase is unconfigured), and hold
  unhandled taps in a bounded in-process FIFO until the active engine
  acknowledges each handled `tap_id`. iOS holds one bounded FIFO in
  `SanadPushCore`: sink, drain, and acknowledgement belong to the active engine
  binding, and a superseded engine's calls are ignored. A pressed Allow or Deny
  action also holds the system completion handler and an iOS background task,
  keyed by its `tap_id` on the process-wide bridge, until Dart acknowledges it,
  the FIFO drops it, a 25 s limit passes, or the background task expires; an
  ordinary tap answers at once. Legacy local, desktop,
  and web paths keep `NotificationSessionOpener` unchanged.
- A withdrawal is silent and native-first: the relay sends identity only
  (`sanad_instruction`, `session_id`, `kind`, `event_id`, `request_id`), and the
  bridge removes the delivered notification by item identity without an engine
  (iOS `UNUserNotificationCenter` under the `remote-notification` background
  mode, ordered through `SanadAskCopyLane`; Android cancelling every tray entry
  tagged `session_id:kind@request_id`). A newer item of the same session is
  never removed, a withdrawal naming neither event id nor request id cancels
  nothing, and a withdrawal that arrives first or twice is harmless. Explicit
  result withdrawals and mobile foreground/socket deliveries remove result
  copies too: on Android `removeMatchingDeliveredAsks` matches explicit result
  identity (falling back to request id when a tray entry has no event id) while
  a terminal whole-session sweep stays asks-only; iOS removes the matching local
  native copy. A result ends when `NotificationSeenOwner` reports it seen, and
  the Agent withdraws it account-wide; an older Client's legacy
  `conversation_opened` marker remains compatible. Opening a conversation never
  removes an unanswered ask, and a no-read focus/restore sends no pending-result
  probe; pagination, background refresh, and reconnect reads never carry the
  marker. Sending a real user message from any Client still cancels the
  conversation's pending results on the Agent side, asks untouched. A result
  shows once per device: the bounded seen-event memory (the existing durable
  store, cleared on logout/account switch) dedupes results across origin,
  escalation, and replay, leaving ask handling unchanged.
- **Approved phone notification states (Task 785):**
  - App closed or in the background: one notification.
  - App opened from its icon: nothing new is shown (bounded ~400 ms tray
    read-back before local ask show skips matching delivered entries; a read
    error or timeout still shows).
  - Left the app seconds before the ask: one notification.
  - Conversation open in front of the user on this device: none.
  - Another conversation open: one.
  - Open on one device, another device does not show it: a notification on the
    other only after 90 seconds without an answer; an answer before that shows
    nothing there.
  - Conversation opened, not answered: the notification stays.
  - Question, permission, or secret moved to the background: the notification
    stays through the turn end, Stop of that turn, and a new turn; it is removed
    once at that request's answer, cancel, timeout, or conversation deletion
    (including after an Agent restart).
  - Answered on any device, or the request ended: removed from every device
    (including copies painted while the app was closed, scoped by `kind`,
    `device_id`, and `event_id`/`request_id`).
  - Phone was offline when it was answered: removed on open/resume only after
    authenticated bootstrap and its own device's authoritative proof (replay or
    a complete loaded open-ask snapshot); offline, unloaded, stale, or
    post-account-switch states remove nothing.
- On open/resume, `MobilePushService.reconcileDeliveredAsks` compares each
  delivered ask with its own connected device's loaded complete
  `pending_permission_request_ids` snapshot (`pendingStateKnown`). Resume,
  disconnect, and transport-scope switches invalidate loaded snapshots, and an
  in-flight reply to a read issued before that boundary does not restore proof,
  so a fresh snapshot decides. A session known only from the list, a missing or
  late snapshot, a waiting/blocked execution without its pending list, a
  still-open or newer ask, and an id-less copy while any ask is pending are all
  kept. Opening a conversation's fresh snapshot re-runs the pass through the
  attention-state listener; desktop is unchanged.
- The same pass registers each delivered finished-work entry with
  `NotificationSeenOwner` (open, resume, attention change, conversation
  surface change), so a reply that arrived while the app slept reports seen
  through the normal path as soon as its end is on screen and leaves the
  local tray at once — even when the Agent no longer knows the item.
  Another conversation or a scrolled-up end stays registered, unreported,
  and in the tray. Live and tray copies sharing a request or event id are
  one item; completed tray keys are remembered for the run so a repeated
  listing never reports twice. A tray read failure/timeout, sign-out, or
  account switch during the read registers and removes nothing. A
  same-session surface re-report preserves tail and visible-ask state, and
  an ask-card reporter's disposal defers its clear past a replacement's
  next-frame report, so route/history rebuilds never flicker a visible
  question seen-then-not-seen.
- Never suppress a local ask because "push is active" (the phone cannot know
  relay configuration, token liveness, or provider delivery). Durable bounded
  event-id dedupe (`notifications_seen_event_ids`; the legacy
  `notifications_seen_ask_event_ids` key is read once and migrated, cleared on
  logout/account switch) prevents dismissed asks from re-notifying after
  restart; the record is persisted on desktop as well, so a desktop restarted
  inside the escalation window stays as silent as a phone.
- On iOS, `NotificationService` posts local copies natively under the relay's
  `collapse_key` identifier via `SanadAskCopyLane` (`SanadPushCore.swift`) for
  asks and tagged results alike. Posts, removals, and silent withdrawals share
  one serial FIFO with bounded waits and once-only replies; a late `add`
  callback after timeout reconciles against exact-event withdrawals recorded
  since. Locally posted copies carry `sanad_local_ask = "1"` so `willPresent`
  keeps one presentation across resume instead of re-emitting a consumed event
  id, and plugin fallback ask taps convert `userInfo["payload"]` into a
  canonical `sanad_envelope` so cold-start taps travel the single replay FIFO.
  On Android the native bridge posts the same copy under the relay's `(tag, 0)`
  identity (`SanadAskCopyCore`/`SanadPushBridge.postAskCopy`) with the ask's own
  `PendingIntent` request codes; its taps and Allow/Deny buttons re-enter the
  existing interaction FIFO as `sanad_local_ask` intents with the canonical
  envelope and action id. Desktop delivery stays unchanged.

## Presentation and Platform
- `NotificationPlatformAdapter` is the only platform boundary. The native
  implementation is the only library that imports `flutter_local_notifications`;
  a web target resolves a browser adapter and a push client through the same
  conditional import, and mobile composes the same adapter behind its own push
  transport.
- Android channel importance is fixed at creation, so the adapter creates every
  channel at high importance at initialization and never recreates one lower.
  The Client's ask copy is posted by the native bridge under the relay's tray
  identity `(session:kind@request_id, 0)`, with one `PendingIntent` request code
  per ask and action; the finished-work kinds the relay tags (`completed`,
  `failed`, `scheduled_result`) post the same way — no action buttons, using
  the same Android tag and the relay `collapse_key` identifier on iOS — so one
  entry replaces rather than stacks and a withdrawal naming the result retires
  both copies on both phones, including a numeric-id copy an older version
  left; `background_task_done` stays untagged.
  `flutter_local_notifications` keys those intents by
  numeric tray id, so it remains only the fallback for a copy without a tag or
  a refused native post. The fallback offers no approval buttons and cannot
  answer an ask. A callback in a running Client can request navigation only;
  the Client does not consume Android plugin launch responses.
- iOS fixes a notification's buttons in the registered category, so the categories
  are registered at initialization with the payload contract's action set. Every
  iOS approval action requires the phone to be unlocked
  (`DarwinNotificationActionOption.authenticationRequired`); the plain tap does
  not, because it only opens the app.
- The iOS foreground hook is a notification-center delegate installed at launch,
  before the engine exists, that answers per event from the mirrored visible
  session and preserves the previously installed chain. Each system handler is
  owned by the first delegate that responds to it, even when that delegate
  answers later; the bridge completes it itself only when nobody responds, so it
  never answers early with an empty result. A globally silent foreground is
  rejected.
- A permission read is ordered after platform initialization, and the first one
  is published before any display path decides. Every adapter builds the objects
  it answers a read with inside `initialize`, so `NotificationService.start()`
  awaits an `onPlatformReady` hook between initialization and stream subscription;
  the bridge supplies it, completes `NotificationPlatformReadiness` there, and
  loads Settings from it. The three display paths are then ordered by their own
  owner: the socket and web-push copies arrive through those subscriptions, and
  the mobile push wake-up starts only after that start returns
  (`NotificationBridge._startPushAfterPipeline`), because `MobilePushService`
  hands an arrival straight to `NotificationService.handleEvent` outside them.
  `NotificationPlatformReadiness` is also what a read that arrives first waits
  on, so a surface opened earlier cannot observe a capability the platform has
  not built; that wait is bounded, and a platform that never answers is reported
  as `unavailable` instead of holding Settings open forever. Without the ordering
  the cold-start read throws, is reported as `unavailable`, and the display
  policy refuses every Agent-raised notification until something else refreshed
  the permission — the Settings page being the surface that did.
- On macOS, Windows, Linux, and web, permission is requested only from an
  explicit Settings action. On iOS and Android, Sanad asks once automatically
  after sign-in while in the foreground when permission was never asked, and
  never asks automatically again after a refusal; Settings stays the way to turn
  it on. Nothing asks on first event or first notification. A refusal or a
  revocation is reported as it is; nothing rewrites the in-app switch on the
  user's behalf.
- Web owns one root-scope service worker (`client/web/sw.js`), registered from
  `client/web/flutter_bootstrap.js`; the Flutter-generated worker is a
  self-unregistering tombstone and is never registered. The worker presents both
  page-decided and push-decided notifications, so one collapse tag and one click
  path exist.
- The web worker resolves the session and request from every shape the product
  sends — the family `device_event` envelope, the documented transport body, and a
  bare instruction block — in the same precedence as `NotificationPayload.fromEvent`.
  A shape the page accepts is never silently dropped by the closed-tab path.
- `WebPushSubscriptionService` is the only owner of the browser permission and
  subscription lifecycle. Permission is requested only from the explicit Settings
  action, a subscription is registered to the authenticated account, and logout
  revokes it with the token captured while the session was valid. Its reported
  state is the relay acknowledgement, never the browser subscription alone: only
  the relay can reach an endpoint, so an unacknowledged registration is a failure
  with a retry, and the persisted record is the acknowledgement that clears it.
- Browser approval buttons are not offered: browser action limits cannot carry a
  three-way approval set without hiding a decision. A click opens the exact
  session, and a decision is answered only through the in-app prompt and
  `tool_permission_response`.
- `NotificationBridge` and `NotificationPresenceReporter` are composition only:
  they supply dependencies and report what is on screen. They contain no display
  rule.
- Window visibility has one deterministic owner: `DesktopLifecycleManager`
  publishes every hide and show it performs, and
  `NotificationWindowPresenceReporter` projects that record into presence. An OS
  lifecycle transition is corroboration only; `resumed` never overrides a
  deterministic hide, and a target without the manager falls back to the
  lifecycle state. Presence never infers visibility from window state kept
  anywhere else.
- The presented approval actions never exceed what the payload offered. macOS
  fixes button copy and the button set when a category is registered at startup,
  so `DarwinActionCategories` derives one category per offered subset and the
  adapter selects the one that matches the request; an unmatched set is presented
  without buttons. Button copy comes from the localized labels the adapter
  receives with `initialize`; the English fallback applies only to an empty map,
  and a raw intent name is never user-facing copy.
- The one button whose copy follows a language change inside a running session is
  the freedesktop open action. Linux builds its action array per notification, so
  `NotificationPresentationRequest.openActionLabel` carries the label resolved
  for the language in use; an absent label keeps the copy `initialize`
  registered. A Darwin category cannot be corrected after registration and keeps
  the language it was registered in until the next launch.
- A cold-start interaction is not resumed. `NotificationService` reads the
  launch interaction once, records it as `NotificationColdStartOutcome`, and acts
  on nothing: no approval is sent from a payload alone and no destination is
  opened without replayed state. The ask stays answerable in the app after the
  reconnect replay.
- An approval is answered through the existing `tool_permission_response`
  command, with the request the Client already holds. A response mutates no
  Client state; the in-app prompt clears from the Agent's resolved event.

## Per-Device Preferences
- Every notification choice belongs to **this device**, never to the account. The
  platform preferences file is the storage owner
  (`NotificationPreferencesStore`), the choice is never uploaded, and another
  device never writes it.
- Two levels and one ceiling: the global switch, a per-kind off switch, and a
  per-kind urgency ceiling. Normal kinds start enabled at the product default
  (banner and sound), while `background_task_done` is opt-in and starts off; a
  stored value only records a deliberate change (explicit opt-in uses the
  `notifications_kinds_enabled` store key), and `withKindUrgency` never stores a
  value that would raise a kind, so a corrupt file or a future build cannot make
  one louder. Legacy stored `blocked` and `provider_quota` off choices migrate
  to `failed`; retired `connection_lost` and `auth_required` entries are ignored.
- The ceiling has one name everywhere it is shown. The Settings control states
  the value it will apply (`Alert` / `Banner only`), the menu states the delivery
  that value means (`Banner and sound` / `Banner without sound`) beside it, and
  the row subtitle reports an off kind, a missing service, or a revoked OS
  permission instead of an alert style the pipeline would refuse.
- A kind is off **or** quietened, never both on the wire. The two choices are
  stored separately so unmuting restores the ceiling, but
  `toAgentDeclaration` emits exactly one token per kind and `off` wins in either
  order; `ceilingFor` answers the product default for a muted kind, so neither
  the page nor the declaration can describe a style for a kind that delivers
  nothing. The Agent reads the same rule
  ([communication_protocols.md](../../../../docs/technical/communication_protocols.md)
  §7.10).
- The ceiling is applied at presentation — `NotificationService` asks the
  preferences for `urgencyFor(kind, agentUrgency)` — because every route, local
  socket, cloud socket, and future push, converges on that one call.
- A change is announced to the Agent through the Client's authenticated
  registration envelope (`client.hello` locally, the client identity the hosted
  service relays for a cloud connection). The declaration names this device's
  choice only; the relay forwards it and reads nothing. The Agent-side registry
  and its dispatch application are owned by
  [communication_protocols.md](../../../../docs/technical/communication_protocols.md)
  §7.10.
- Settings never derives a preference from conversation content, presence, or an
  OS permission read, and it never presents an account-wide switch.

## Test Notification
- `NotificationService.raiseTestNotification` is the only event this feature
  fabricates, and it exists only because a user cannot otherwise tell a working
  setup from a silent one. It is a user action, never a producer decision.
- It runs the real pipeline: the same envelope parser, the same collapse
  identity, the same display policy, and the same adapter. It therefore honours
  the global switch, the kind, the ceiling, and the OS permission.
- It is not an arrival, so it ignores the transport-owned suppressions: no
  deduplication, no post-connect quiet window, and no presence suppression.
- Its copy is supplied by `NotificationCopySource.testNotificationCopy` and names
  it as a test, so a probe can never be read as an Agent decision. It is never
  published to the relay.
- It borrows `NotificationService.testNotificationKind` and therefore inherits
  that kind's alert style, so Settings names the borrowed kind beside the action.
  A quietened kind must never read as a test that forgot the setting.
- A suppressed result is reported as a localized explanation, never as success.
  A presentation the platform refused is its own outcome
  (`NotificationDisplayOutcome.presentationFailed`): the probe reports a
  localized failure instead of claiming it was shown, and the same outcome is
  returned for an arrival whose platform call failed.
- The action is unavailable until the running pipeline attaches its sender
  (`NotificationSettingsState.canSendTest`), because Settings cannot raise a
  notification itself and a probe without the pipeline could only report a
  failure it did not cause.

## Verification
- Unit tests own the display matrix, collapse keys, dedupe identity, the quiet
  window, payload parsing and the payload-only mobile rebuild, the ask registry,
  `NotificationSeenOwner`'s continuous seen policy (including the policy section 6
  table and restore-without-action), capability-gated policy reports and
  last-used-device tracking, and the Agent side's matching policy table,
  the action fail-closed rules, the macOS action-set derivation and registration,
  the action-label fallback, the cold-start outcome, the preference ceiling and
  its stored form, the per-device declaration (including the off-wins precedence
  in either order) and its registration envelope, the test-action outcome mapping
  including a refused platform call, the mobile foreground matrix, the token
  lifecycle, the channel and category inventory, and the web subscription
  lifecycle.
- Widget tests own the end-to-end pipeline through a fake platform adapter, the
  Settings surface (permission states, per-kind urgency and the value its control
  states, the menu vocabulary and its alignment, the row copy that states an OS
  block instead of a delivery style, the test action, the kind it follows, and its
  failure, the stated limits), the window-presence projection driven by a
  `DesktopLifecycleManager`, the browser install/configuration states, and Arabic
  right-to-left rendering.
- Unit tests own the cold-start ordering itself: a platform whose permission read
  depends on `initialize` still delivers an Agent-raised notification, and a
  language change reaches the open action label without a restart.
- `client/test/guards/notifications_localization_guard_test.dart` owns the
  localization invariant: no hard-coded widget string, no Arabic literal in Dart,
  and every referenced key authored in both locales.
- Real macOS, Windows, Linux, Android, and iOS behavior is verified by a live pass
  on that platform, not by mocks. A platform that has not been exercised is
  recorded as a limitation in its task file: desktop cases in
  `docs/plans/tasks/174b-desktop-os-notifications.md`, mobile device cases in
  `docs/plans/tasks/174c-mobile-push-delivery.md`, and the `174f` preference and
  localization surface records its own per-platform evidence in
  `docs/plans/tasks/174f-notification-preferences-and-verification.md`.
- The web worker, live browser delivery, and the installed iOS path are recorded
  as unexecuted in `docs/plans/tasks/174d-web-push-and-pwa.md`; `fvm flutter build
  web` and the source contract in `client/test/tool/web_push_pwa_contract_test.dart`
  are the executable evidence on a host without a browser. The worker itself is
  executed there too, through `client/test/web/sw_closed_tab_notification_test.mjs`
  and `client/test/tool/web_push_worker_execution_test.dart`, which run every
  payload shape with no visible client and assert one notification plus the exact
  click-through URL.
