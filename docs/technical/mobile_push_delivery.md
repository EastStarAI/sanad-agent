---
title: "Mobile Push Delivery"
description: "Android and iOS wake-up delivery for Sanad notifications: device token lifecycle, channel and category inventory, the foreground rule, background and terminated rendering, and action handling."
---

# Mobile Push Delivery

## Purpose

A push is a wake-up, never a decision. The Agent decides that a notification
exists, its kind, urgency, copy, redaction, target, and expiry; the hosted relay
resolves a target to device tokens and delivers; the Client decides what the user
sees on the device that received it. This page owns the Client half on Android
and iOS: token registration, the channel and category inventory, the foreground
rule, background and terminated rendering, and how an action resolves an ask.

Desktop delivery is unchanged and stays local; see
[Desktop Background Lifecycle, System Tray, and OS Notifications](desktop_background_and_system_tray.md).
The wire contract is §7 of
[Communication Protocols](communication_protocols.md#7-agent-owned-notification-dispatch-plan-174).

## Boundaries

| Layer | Owns | Never does |
|---|---|---|
| Agent | Kind, urgency, copy, redaction, collapse key, expiry, target, escalation | Reads a device token, calls a provider, or stores provider credentials |
| Hosted relay | Resolves a target to tokens, performs provider delivery, stores the token inventory | Parses, classifies, stores, or rewrites notification content |
| Client | Device token registration, channel and category inventory, foreground decision, payload parsing, action routing | Invents a notification, derives a decision from a payload alone, or holds a provider credential |

The public repository ships no push provider credentials and no
`client/android/app/google-services.json`. Android compiles the official
`firebase-messaging` SDK and applies the `com.google.gms.google-services` plugin
only when `google-services.json` is supplied outside Git; without it, Firebase
stays uninitialized and no device token is registered.

## Device token lifecycle

A device token is a bearer capability for one installation, so its lifecycle is
tied to the account session rather than to the app process:

1. **Register after authentication.** The Client asks the platform for its token
   and announces it on the authenticated Cloud Socket with `push.register_token`
   (`version`, `provider`, `token`). The Gateway derives the account from the
   authenticated socket; no user identity travels in the payload.
2. **Refresh on rotation.** A provider may replace a token at any time. A rotation
   is announced immediately, because the previous token stops delivering.
3. **Re-register on reconnect.** Every return to a ready authenticated socket
   announces the token again; the relay may have dropped the binding while the
   device was away.
4. **Withdraw when the session ends.** Logout, a terminal Gateway `auth_revoked`,
   and account deletion (which performs the same logout) all withdraw the token
   with `push.revoke_token`. A device that signed out stops being a delivery
   target.

### The withdrawal ordering constraint

Ending a session is an ordering race, and the withdrawal must not lose it. The
account lifecycle listener is an **ancestor** of the notification bridge in the
widget tree, so on `AuthUnauthenticated` it dismantles the cloud socket before
the bridge observes the same transition. `disconnect()` marks the socket
`disconnected` synchronously, so the bridge's revocation always meets a socket
that is not ready, and an emit at that moment would be dropped. Broadcast
listener order is not a contract between two widgets, so the fix does not reorder
them; the withdrawal simply does not depend on readiness:

1. The registrar writes the withdrawal — provider, token, device, and request
   time — to the app-private preferences store **before** it attempts to send it.
2. It still sends immediately when the socket is ready, which is the normal case
   for a rotation or a revocation that happens while connected.
3. The record is cleared **only** after the relay accepts the withdrawal on a
   ready authenticated socket. A crash between the emit and the clear repeats an
   idempotent revocation instead of losing it.
4. Every authenticated connection settles the records **before** it announces the
   current token, and the check is made inside the same serialized flight,
   immediately before the announcement, rather than once when the flight starts.
   That placement is what makes the order hold: the socket can become reachable
   while a flight is suspended, so a flush that only ran at the beginning would
   be skipped. A registration is deferred while the token it names is still owed
   a withdrawal, and deferred as well when the owed state cannot be established
   (relay not ready, or the store unreadable).
5. Account deletion drops a record instead of retrying it: the binding dies with
   the account, and a provider token is a per-installation capability rather than
   an account credential, so nothing a later session could do would withdraw it.

The ordering is per token, and a request is never dropped. The readiness stream
is `distinct()`, so a coalesced transition would never repeat, and one lost
transition was enough to announce a token whose own withdrawal was still owed —
which then revoked the live binding on the next reconnect. A readiness or
rotation request that arrives while a flight is running therefore makes that
flight take another pass before it settles. The token that pass announces is the
one it holds **after** the settle, not the one it read before it: the provider can
rotate while the settle is suspended, and promoting the earlier snapshot back over
the rotation would announce an abandoned token and leave the new one unannounced.

`registered` is a claim about the relay, not about intent: the state is set only
for a token the relay accepted and has not been asked to withdraw since. A
withdrawal clears it, a refused registration clears it, and a record that refers
to the token the relay has just accepted is treated as superseded and dropped
instead of being sent, because withdrawing an accepted binding is the one
outcome that kills push silently. If a withdrawal for the live token ever does
reach the relay, the state moves off `registered` instead of staying behind a
dead binding, and the next accepted registration restores it.

A registration the relay accepts after the session ended, or after the provider
rotated away, has to be withdrawn again, and that compensating withdrawal is
durable on the same terms as a logout: its record is written before the attempt,
and the branch that makes the attempt removes it only when the relay acknowledges
the withdrawal. A socket that drops on acceptance therefore leaves a withdrawal
the next authenticated connection retries, rather than a binding the relay holds
with nothing left to retire it.

The single visible consequence is that a revocation of a token the socket could
not reach is delivered one session late. That is the safe direction: the device
is already unreachable locally, and the relay retires the binding as soon as the
record is flushed.

### Token handling and retention

The token is a bearer capability, so it is kept as narrow as the withdrawal rule
allows:

- In memory the token lives for the account session only.
- On disk the **only** form is a pending withdrawal in the app-private
  preferences that already hold the account's refresh token, so the record adds
  no new trust boundary. The store holds one entry per token, is capped at eight
  entries, and is emptied once the relay accepts the last withdrawal it carries.
- The value never appears in a log line, in an Agent payload, in workspace state,
  or in a diagnostic. The only form a log line may carry is the short SHA-256
  fingerprint, which exists for change detection rather than recovery.
- A device that never reconnects keeps its record until it does. The protocol has
  no other way to retire a binding the relay holds, and dropping the record would
  silently leave the token live.

## Permission status and first prompt

The pinned local-notifications plugin flattens undecided authorization to "not
enabled" on both iOS and Android 13+, which previously hid Enable before the
first prompt. The Client therefore reads `checkNotificationAuthorization` on
the shared `com.eaststarai.sanad/permissions` channel (the same method macOS
uses):

- **iOS (`client/ios/Runner/AppDelegate.swift`):** reads
  `UNUserNotificationCenter.current().getNotificationSettings()` so
  `.notDetermined` maps to `unknown`, `.denied` maps to `denied`, and
  `.authorized`, `.provisional`, and `.ephemeral` map to `granted`. A missing
  native answer falls back to the plugin.
- **Android (`client/android/app/src/main/kotlin/com/eaststarai/sanad/MainActivity.kt`):**
  answers `granted` when `areNotificationsEnabled()` is true, `notDetermined`
  when disabled on Android 13+ (API 33+), and `denied` on Android 12 and
  earlier. Because Android exposes no native difference between never asked and
  permanently denied, `NotificationSettingsCubit` maps `unknown` back to
  `denied` once `notifications_permission_requested` is recorded, keeping
  "asked once" durable across restarts.

On both phones, Sanad asks for permission once automatically after sign-in,
while in the foreground and after initial load, only when permission was never
asked; it reuses `NotificationSettingsCubit.requestPermission()`, shows no
pre-prompt screen, and never disturbs startup or sign-in on failure. After a
refusal it never asks automatically again; Settings remains the way to turn it
on. macOS, Windows, Linux, and web stay Settings-only.

## Channels and categories

Android fixes a channel's importance when the channel is created and never raises
it afterwards, so a channel created implicitly by a delivery would adopt that
delivery's importance. The Client therefore creates every channel it owns at
startup, before any delivery can arrive, all at high importance:

| Surface | Identity | Fixed at |
|---|---|---|
| Android channel | `sanad_<kind>_high` | First app start after install |
| iOS category | `SANAD_<KIND>` | Notification plugin initialization |

One channel per kind rather than one app-wide channel is deliberate: a user who
mutes one kind must not mute the rest. A payload `platform_hints` value is
honoured only when it matches the identity the Client owns for that kind, exactly
like a disagreeing collapse key, so a producer change can never create a silent
channel or an unknown category.

The approval actions are registered with the category, not with the individual
notification, because iOS needs the button set before a notification arrives,
including one that arrives while the app is terminated. On iOS each approval
action also requires the phone to be unlocked
(`DarwinNotificationActionOption.authenticationRequired`), so a decision is
never taken from the lock screen; the plain tap carries no such option because
it only opens the app.

Importance is a product default, not a guarantee. The system settings win: a user
who lowers a channel, enables Do Not Disturb, or silences Focus is never
overridden, and the Client does not attempt to detect or bypass those states.

Every Android notification carries the white Sanad mark (`@drawable/ic_stat_sanad`, a 24dp vector built from the paths in `docs/assets/brand/sanad-mark.svg`) as its small icon — the local plugin's initialized icon, the native ask copy's icon, and Firebase's `default_notification_icon` for messages the system shows while the Client is closed — because the coloured launcher icon keeps only its alpha there and renders as an empty disc.

## The foreground rule

While the app is running, the Client decides; the payload never decides for it.

| Situation | Outcome |
|---|---|
| The exact visible session is on screen | In-app only: no banner, no sound; the in-app prompt is the surface |
| Any other session, or no session, is on screen | Heads-up notification with the Agent copy, the Agent actions, and sound |
| The app is backgrounded or terminated | The operating system presents the notification it was handed |

The decision reuses the shared presence rule (`NotificationPresence.showsAsk`)
instead of re-deriving it, so mobile and desktop can never disagree about the
same session. A session on screen with a *different* ask projected still raises a
banner, because the ask in the notification is not the one in front of the user.

iOS asks the question before Dart can be involved, so the
`UNUserNotificationCenterDelegate` installed at launch forwards the arrival to
the same Dart pipeline over the push event channel and returns no presentation
options. The Client then applies the rule above and raises exactly one entry
with the canonical copy, which is also the copy its `event_id` dedupe compares
against the socket. Letting the system present the APNs copy would either stack
a second entry for one ask or show the relay's copy while the socket copy was
suppressed. The delegate preserves the previously installed chain, so local
notifications keep the behavior they had. A globally silent foreground is
rejected: it would hide a notification for a session the user is not looking at.

Android presents through the same local notification adapter the desktop path
uses, with the channel and category identity above. A foreground arrival that the
Client does not present is not shown at all, which is exactly the in-app-only
case.

## Background and terminated delivery

A terminated Client has no socket, no ask registry, and no replay. The
notification is rendered by the operating system from the provider payload alone:

- the provider payload carries the redacted title and body, the Android channel
  and iOS category, the thread identity, and the action set the category fixes;
- it also carries `sanad_envelope`, a compact canonical envelope, so a running
  Client parses the arrival with the same parser the socket path uses and never
  needs a second one;
- nothing in the payload is a transcript, tool output, workspace path, policy
  key, credential, or submitted secret value.

Opening the app from that notification reports one interaction: the session, the
request, the kind, and the action the user pressed. The Client waits briefly for
the replayed authoritative state, then routes the interaction through the
existing action path. If the replay does not arrive, the interaction is dropped
rather than answered from the payload alone.

### Silent withdrawal

An answered ask, or a result that was seen (or explicitly withdrawn), is
withdrawn with a `notification.withdraw` that the relay sends as a silent
provider message: APNs uses `apns-push-type: background`, `apns-priority: 5`,
and an `aps` object with `content-available` only; FCM uses a data-only message.
It carries only matching identity (`sanad_instruction`, `session_id`, `kind`,
`event_id`), never copy.

- iOS handles it in
  `AppDelegate.application(_:didReceiveRemoteNotification:fetchCompletionHandler:)`
  through `SanadPushBridge.handleBackgroundArrival`, which queues the withdrawal
  on `SanadAskCopyLane` so it waits for any in-flight `postAskCopy` and removes
  only the exact matching delivered notification from
  `UNUserNotificationCenter` (matching `kind`, `device_id`, and
  `event_id`/`request_id`). `UIBackgroundModes` declares `remote-notification`,
  and the handler needs no Flutter engine because a background push can start
  the process without one. UIKit calls the handler only when the delegate
  answers `respondsToSelector:`, which the engine refuses unless a plugin
  implements the selector, so `AppDelegate` answers that one selector itself
  and keeps the engine's answer for every other. Every lane wait is bounded and
  answered once: a withdrawal answers `.newData` only after a delivered read
  follows the removal (removal itself has no callback), nothing to remove or a
  timeout answers `.noData`, and a late `add` callback after timeout reconciles
  against exact-event withdrawals that ran meanwhile. Any other silent push
  answers `.noData` at once. The simulator never delivers `content-available`
  pushes ("only supported on-device"), so it cannot prove this path.
- Android handles it in `SanadFirebaseMessagingService.onMessageReceived`,
  cancelling every tray entry whose tag is the ask's identity
  (`session_id:kind@request_id`) and forwarding nothing to the display
  pipeline. The relay uses that tag for a system-posted dispatch and the Client
  uses it for a locally presented ask, so one withdrawal reaches both even when
  the app process is closed: the FCM service runs without a Flutter engine.
  Both copies share the tag whatever id they were posted with, so the same
  withdrawal also retires a leftover copy from an older app version. A
  force-stopped app receives nothing until its next open, when authoritative
  replay removes proven-resolved asks.
- Matching is by item identity: a delivered copy of another item (another
  `event_id`/`request_id`, or another `device_id`) for the same session and kind
  survives, and a withdrawal that arrives first or twice removes nothing. A
  withdrawal or `tool_permission_resolved` that names neither event id nor
  request id cancels nothing; only a terminal session event (`stopped`) without
  kept requests passes `allow_whole_session: true` to remove that
  device/session's delivered ask copies immediately (on iOS through
  `SanadAskCopyLane`, on Android through `removeMatchingDeliveredAsks`). That
  terminal whole-session sweep still removes asks only; an explicit result
  withdrawal removes the matching result copy too. Android tray entries carry
  no event id, so matching falls back to the request id. A `stopped` event
  naming non-empty `kept_request_ids` keeps those asks: it withdraws only a
  non-kept ask by its request id and never marks the session terminal.
- Every step of one ask shares the tag (and on iOS, the relay's `collapse_key`
  identifier via `postAskCopy`), so a replacement step overwrites its previous
  banner. A tagged result shares the same identity on both routes too: the
  Android tag `session:kind@request_id` and the iOS relay `collapse_key`
  identifier, so the local copy replaces the relay copy instead of stacking.
  Two different asks of the same session and kind are separate tray entries on
  Android; each is removed only by its own withdrawal or authoritative
  reconciliation (replay proof or the device's own loaded open-ask snapshot),
  never simply by opening the conversation.
- The FCM withdrawal stays at normal priority. It only retires a notification
  the user already received, so it never takes a high-priority wake-up; Doze may
  delay it, and authoritative reconciliation on open/resume is the fallback.
- Opening or resuming a conversation never removes an unanswered ask. On open
  and resume, `MobilePushService.reconcileDeliveredAsks` waits for
  authenticated bootstrap, reads delivered asks with a bounded timeout, checks
  account generation hasn't changed, and removes an ask only when its own
  authoritative replay (`NotificationAskRegistry.isProvenResolved`) proved
  resolution or terminal session end (a `stopped` event that keeps
  `kept_request_ids` is not terminal for those asks), or when its own connected
  device's loaded
  complete pending snapshot does not hold its request id. The snapshot is the
  `session_history` reply's complete `pending_permission_request_ids`
  (`SessionAttentionState.pendingStateKnown`); a session merely present in the
  session list, or holding only a non-exhaustive legacy singleton, is not
  authoritative. Resume, disconnect, and transport-scope switches invalidate
  loaded pending snapshots, and a reply to a read issued before invalidation is
  not proof, so reconciliation waits for a fresh snapshot rather than trusting
  pre-suspension state. Offline devices, missing or late snapshots, still-open
  asks, newer asks, unreadable tray reads, or post-account-switch states remove
  nothing; a delivered copy without a request id is kept while any pending ask
  exists, and a waiting or blocked execution keeps an ask open before its
  complete pending list arrives. On mobile, the resume reconnect resyncs the
  open conversation, and its fresh snapshot re-runs the pass.
- A finished-work copy painted while the app slept was never a live event,
  so the same pass registers each delivered result with
  `NotificationSeenOwner` (on open, resume, loaded-attention changes, and
  when a conversation surface changes). As soon as its reply end is on
  screen — phone: window visible and timeline at its end — the owner makes
  the normal seen report to the Agent and `MobilePushService` removes the
  local tray copy at once, even when the Agent no longer knows the item
  (restart) or the report cannot be delivered. A result of another
  conversation, or one opened scrolled up, stays registered with no report
  and no removal until its end is reached. A live copy and a tray copy of
  the same item (shared request or event id) are one sighting, completed
  tray keys are remembered for the run, and a tray read failure or timeout,
  a sign-out, or an account switch during the read registers, reports, and
  removes nothing. Both native readers return results as well as asks:
  Android by the `session:kind@request_id` tag (the tagged kinds), iOS by
  envelope or presentation identity of any kind; an untagged Android
  `background_task_done` copy carries no tag to enumerate.
- Local ask presentation never gates on "push is active". Before showing a
  local ask on mobile, `NotificationService` reads delivered asks (bounded to
  ~400 ms); a match via `DeliveredPushAsk.matches` skips the post, while a read
  error or timeout shows anyway. Durable bounded event-id dedupe
  (`notifications_seen_event_ids`, cleared on logout/account switch; the
  legacy ask-only key is read once and migrated) prevents dismissed asks and
  already-shown results from re-notifying after restart, so a result alerts
  once per device and the origin does not alert again at escalation. On iOS, locally
  posted ask copies carry `sanad_local_ask = "1"` so `willPresent` presents
  once across resume without re-emitting a consumed event id, and plugin
  fallback ask taps convert `userInfo["payload"]` into a canonical
  `sanad_envelope` for the single replay FIFO. Desktop delivery is unchanged.

## Actions

Every action resolves the ask through the existing `tool_permission_response`
command; no new authorization path exists for mobile.

- **Allow once**, **Allow for this session**, and **Deny** are decided by the ask
  itself as the Agent returns it: the pending ask from a live event or the
  cold-start `session_history` reply (`pending_permission_requests` or legacy
  `pending_permission_request`) must match the notification's exact session and
  request id, and its own device scope routes the answer to the Agent that raised
  it. While a decision waits, the ask's own session is read once the connection
  is ready through the non-activating `get_session_history` query (smallest
  page), whose reply feeds the ask registry on the socket streams without
  activating or replacing the open conversation. On both iPhone and Android the
  device inventory never decides a decision (open taps still resolve their
  registered origin through the fresh snapshot and cached session index).
- The wait for the Agent's replayed ask is bounded to 15 s (`askWaitTimeout`)
  counted from the moment the app takes the press (draining the native queue at
  start or receiving the live interaction), not from a native press timestamp;
  a proven-resolved or expired ask stays stale and a decision is never applied
  to a newer ask of the same session. A press while offline or before the
  devices are known retries inside that same bound and sends once when it can;
  when the bound ends without a sent answer, the ask's conversation opens
  through `openVerifiedPushSession` (never the active-device fallback), and if
  even that cannot open, the press stays unacknowledged for the next start.
  `answered` is returned only after the command left for the ask's own Agent,
  and `opened` only after a conversation was really opened; otherwise the press
  is neither acknowledged nor marked sent.
- A repeated press for the same ask sends no second decision in the same run.
  Nothing is persisted across a process close: if the app closes between the
  press and the answer, the ask stays pending on the Agent and the user answers
  it in the conversation. A sign-out or account switch during the wait drops
  the press without answering or opening.
- The native queue keeps a press until its decision was answered or its
  conversation was opened, and only then acknowledges its `tap_id`; a dropped,
  stale, expired, signed-out, or account-switched press is not acknowledged.
- On iOS, a pressed action (Allow, Allow for this session, or Deny) holds the
  system completion handler and a `UIApplication` background task through
  `SanadPressHold` beside `SanadPushCore` until Dart acknowledges its `tap_id`
  (answered or opened), the bounded FIFO drops it, a 25 s hold limit passes, or
  the background task's expiration handler runs. Release happens exactly once
  in every path, including when the engine is replaced, because the hold lives
  on the process-wide bridge keyed by `tap_id`. A press Dart drops or finds
  stale is never acknowledged and releases at the limit or expiration. This is
  what keeps a closed or suspended app alive while a cold-started Dart engine
  connects and answers. The limit fits Dart's 15 s ask wait from the press
  start and stays under the iOS background budget; Dart's wait is unchanged. An
  ordinary tap (and a dismissal) still completes the system handler at once.
- Desktop and browser presses keep the zero-wait behaviour: a decision with no
  pending ask is stale and never falls back to opening a conversation.
- **Open** (the ordinary click) navigates to the session and request.
- Nothing is answered optimistically, and no Client state is mutated by the
  response: the in-app prompt clears from the Agent's resolved event.

## Platform prerequisites and ownership

| Item | Owner | State |
|---|---|---|
| iOS Push Notifications capability on the App ID | Release/platform | **Open owner gate:** required before a build with the `aps-environment` entitlement can be signed |
| `aps-environment` entitlement | Client source | Restored in `client/ios/Runner/Runner.entitlements` as `development` (a distribution profile upgrades it to `production`); only a renewed provisioning profile can sign it |
| APNs signing key | Hosted service | Stays hosted; never in the Client |
| Android FCM integration (`firebase-messaging`) | Client source | Compiled in `client/android/app/build.gradle`; `google-services` plugin applies only when `google-services.json` exists |
| `client/android/app/google-services.json` | Platform owner (outside Git) | Ignored throughout `client/android/` and checked for tracked copies by the Client guards; without it Firebase stays uninitialized and no token registers |
| FCM sender credentials | Hosted service | Stays hosted; never in the Client |

- The Android bridge (`SanadPushBridge`) binds and unbinds its channels with
  each Flutter engine (`attach` in `configureFlutterEngine`, `detach` in
  `cleanUpFlutterEngine`), preserving process-level token state and a bounded
  in-process FIFO of unacknowledged taps across activity recreation while
  ignoring stale detach, cancel, drain, and `ackInteraction` calls from
  superseded engines. `MobilePushService.start()` subscribes to the event
  streams before draining `takePendingInteractions()`, and acknowledges a
  `tap_id` while active only after its decision was answered or its
  conversation was opened; a dropped or stale press is not acknowledged.
  `SanadFirebaseMessagingService` forwards `onNewToken` and `onMessageReceived`
  (copying `notification.title` and `notification.body` into `data` for
  foreground parsing). Background and terminated notification taps arrive as
  `MainActivity` intent extras and are forwarded through
  `SanadPushBridge.handleIntent` (`onNewIntent` and `configureFlutterEngine`)
  with `action_id = "open"`. When `client/android/app/google-services.json` is
  absent, `FirebaseApp.getApps` stays empty, `ensureRegistration` does nothing,
  `handleIntent` ignores push intents, and `currentToken` answers empty so the
  Client reports no registered device instead of pretending.
- The iOS bridge (`client/ios/Runner/AppDelegate.swift`, with the pure rules in
  `SanadPushCore.swift`) installs its notification delegate at launch, before
  the engine exists, and keeps the chain it found: the previous delegate is held
  strongly and still receives every callback it owns. One bounded FIFO (16
  entries, oldest first) holds unacknowledged taps; each engine registration
  gets its own binding, and only the active binding may listen, cancel, drain,
  or acknowledge, so a superseded engine's call is ignored and its cancel cannot
  silence the live one. A tap that arrives before the plugin exists or during
  engine replacement is drained by the next engine through
  `takePendingInteractions`; `takeInitialMessage` is a non-destructive peek of
  the first queued tap. A display is delivered only to a listening engine and is
  dropped otherwise, because the delegate runs in the foreground where an engine
  exists, and parking it would be an unbounded second queue. Each system
  completion handler is owned by the first delegate that responds to it, even
  when that delegate answers later: the bridge never answers early with an empty
  result on its behalf, and completes the handler itself only when nobody
  responds. Registration callbacks still reach the plugin chain after the bridge
  records the token, and a reconnect re-announces an unchanged acknowledged token
  because the relay resolves the account from the authenticated socket.
- **Phone push tap path:** On both Android and iOS, `MobilePushService` waits on
  `GatewayConnectionCubit.waitForAuthenticatedBootstrap()` and uses its fresh
  device snapshot, drops taps while signed out or after an account switch,
  matches the payload's explicit `device_id` against exactly one inventory row
  (`DeviceConfig.canonicalDeviceKey`; hardware identifiers are not evidence),
  opens only the app when no row matches, checks session membership strictly
  against that origin device (reusing `ConversationRepository.refreshSessions`
  on a cache miss and never guessing the active device), and rechecks
  account/session generation and expiry before navigation. The pending snapshot
  reserves the serial lane before any live tap enters it, so a tap that arrives
  while the snapshot is being read is handled after the drained taps and
  acknowledgement order equals tap order. Each tap keeps the account generation,
  origin device, and request id captured at arrival; a decision needs all three
  to match the current ask, and a missing request id may only open the
  conversation. Legacy
  local, desktop, and web paths continue using `NotificationSessionOpener`
  unchanged. Moving legacy local notification decisions onto a private
  app-owned `PendingIntent` target is tracked as a security follow-up.
- **Android ask-copy identity:** The relay posts an ask as a system notification
  under `(tag = session:kind@request_id, id = 0)`: it sets
  `android.notification.tag` and FCM posts the message with its default id `0`.
  The Client posts its own copy of the same ask under exactly that identity
  (`SanadAskCopyCore` / `SanadPushBridge.postAskCopy`), so the later copy
  replaces the earlier one instead of stacking, and one withdrawal by tag
  retires both.   The finished-work kinds the relay tags (`completed`,
  `failed`, `scheduled_result`) share the same identity on the Client: a
  tagged result posts through the same native copy path (no action buttons),
  using the Android tag `session:kind@request_id` and the relay `collapse_key`
  identifier on iOS, replacing the relay's entry instead of stacking a second
  copy beside it, and a withdrawal naming that result retires both copies on
  both phones — including a numeric-id copy an older app version left.
  `background_task_done` is never tagged by the relay and keeps the
  plugin identity. The copy is `onlyAlertOnce`, so the Client copy never raises a
  second alert when it updates an existing entry; the relay's copy is
  provider-owned. Tap and Allow/Deny intents are the bridge's own, keyed by a
  stable request code per ask and action, and re-enter the bounded tap FIFO as
  `sanad_local_ask` intents carrying the canonical envelope and action id.
  `flutter_local_notifications` cannot express this identity safely: it keys
  its `PendingIntent`s by numeric tray id, so every ask posted under id `0`
  would retarget the newest payload. It stays the fallback for a copy without a
  tag or a refused native post and keeps its numeric id; a tagged ask is
  withdrawn under both ids, and removal is by tag (plus tray read-back), so an
  app update leaves no old copy that cannot be withdrawn. Reconciling active
  notifications across restart and provider-only tray removal remain tracked
  follow-ups.
- **Forged Android intent limit:** There is no private tap activity for FCM;
  `MainActivity` is exported as the launcher, so another app can send a forged
  intent carrying `sanad_envelope`. Before dispatching to plugins (cold in
  `onCreate`/`configureFlutterEngine` and warm in `onNewIntent`),
  `MainActivity` strips `flutter_local_notifications` action names and extras
  from any intent carrying `sanad_envelope`, leaving local-only intents
  untouched. The bridge ignores FCM intents when Firebase is unconfigured,
  forwards only `sanad_envelope` (dropping `title`, `body`, and other extras),
  and hardcodes `action_id = "open"`. A local ask-copy intent is taken only
  when it carries this install's random secret (generated once with
  `SecureRandom`, kept in app-private preferences, put only into the app's own
  ask-copy `PendingIntent`s, compared in constant time and never logged); a
  missing or wrong secret takes no action and at most reaches the push path's
  plain `open`, while an Allow/Deny press with the right secret cancels its own
  `(tag, 0)` entry at once. Plugin fallback intents without `sanad_envelope`
  still reach the plugin unchanged. The fallback offers no approval buttons.
  In a running Client, Dart ignores the action and can only request navigation;
  a cold fallback tap launches the app but does not open the conversation.
  Legacy foreground-action intents can still dismiss a tray entry in the
  plugin before Dart sees them; they cannot answer an ask.
- **Early token & sign-out status:** An `onNewToken` callback fired before the
  first bridge attach is dropped (`SanadPushBridge.kt`) and recovered by the
  SDK token fetch inside `ensureRegistration` at sign-in. Sign-out and terminal
  `auth_revoked` persist a durable withdrawal record before attempting
  `push.revoke_token` (`MobilePushTokenRegistrar.revoke`); queued FCM messages
  and already-displayed tray alerts are not recalled until acknowledged, though
  tapping them while signed out is ignored.

### Current relay payload mismatch vs §7.11

Neither FCM nor APNs currently carries the required unmodified `sanad_envelope`
JSON string. The relay puts flat routing keys in FCM `data` but nests them under
`sanad` for APNs, so APNs also lacks the required top-level `session_id`. FCM's native `notification.channel_id` is sourced from `android_channel`, not the
canonical instruction's `platform_hints.android_channel_id`. Provider TTL and flat
`action_<name>` labels are not substitutes for preserving the canonical
`expires_at` and `actions` in the envelope. §7.11 does not require a separate `device_id` provider key; preserve
it when the event contains it. If routing cannot resolve a session without it,
require the originating canonical `device_id` in the envelope for
session-targeted pushes. The Client no longer falls back to flat FCM routing
keys when `sanad_envelope` is absent.

## Verification status

Unit and widget coverage proves the foreground matrix, the token lifecycle,
payload-only parsing, channel and category derivation, and the fail-closed action
rules. The withdrawal ordering is covered at the seams the race actually happens
at: a revocation requested against an already-torn-down socket is recorded,
flushed on the next authenticated connection, and delivered before the same
installation announces its token again; a readiness transition that arrives while
the authentication flight is suspended still settles the record before the
announcement; a transition that arrives inside a refused registration is not lost
and is retried by the same flight; a rotation that arrives while the withdrawal
flush is suspended is the token that gets announced, instead of being overwritten
by the token the pass read before the flush; a stale record never withdraws a
token the relay already accepted; and a rotation never announces a token that is
still owed its own withdrawal. A logout observed while a registration is being
accepted withdraws that binding again instead of leaving it live, and a socket
that drops on that acceptance leaves a record the next session settles. The
Swift queue, engine-binding, and completion rules are covered by
`client/ios/RunnerTests/SanadPushCoreTests.swift`, which compiles and runs on the
host; the RunnerTests bundle itself needs a booted simulator. Device behavior
has not been executed on this host:

- `[!]` Android background and terminated display: no Android runtime here; owner
  is the platform/release pipeline, and it also needs the provider module.
- `[!]` Android action and deep link: same owner and blocker.
- `[!]` Android 13 runtime permission prompt: same owner and blocker.
- `[!]` iOS background and terminated display: no iOS runtime here; owner is the
  release pipeline, which must also enable the Push capability on the App ID.
- `[!]` iOS per-event foreground suppression: same owner and blocker.
- `[!]` iOS action and deep link: same owner and blocker.

The record for each case belongs to
[174c](../plans/tasks/174c-mobile-push-delivery.md), which names the case, the
reason it was not executed, and the platform owner.

## Limitations

- Cross-device notification is a hosted capability. A local-only Agent reaches
  only the Clients attached to its machine.
- Every enabled kind defaults to banner and sound. The five normal kinds start
  enabled; `background_task_done` is off by default and must be opted in. A user
  lowers an individual kind in Settings or in the system settings.
- iOS Focus, Notification Summary, and per-app settings can silence a delivery.
  The Client documents what it cannot bypass instead of working around it.
- **Withdraw on iOS:** the Client cancels the entries it presented itself
  (exact identity through `SanadAskCopyLane`), so a foreground arrival or a
  socket delivery disappears when its ask resolves. A remote notification the
  system painted while the app was not running is removed by the silent
  withdrawal push above, and authoritative reconciliation removes resolved asks
  on open/resume (its own replay proof or the device's own loaded open-ask
  snapshot). A result ends when it is seen on any device; the Client reports
  that state through the policy report commands (communication_protocols.md
  §7.14). Opening a conversation never removes an unanswered ask. Compatibility
  remains for known older Agents: explicit navigation marks its history request
  with `conversation_opened` (communication_protocols.md §7.1) only after the
  Client has learned the Agent is older, so that Agent withdraws completed,
  failed, scheduled-result, and background-task-done notifications.
  Apple does not guarantee silent-push delivery (throttling, Low Power Mode, or
  a force-quit app), so authoritative reconciliation on open/resume is the
  fallback, not the push alone.
- The App ID Push capability is an owner gate: until the profile is renewed, a
  device, TestFlight, or App Store build cannot be signed with
  `aps-environment`, and the simulator build never applies app entitlements at
  all.
- Rich media, inline reply, critical alerts, and digest batching are out of
  scope.
