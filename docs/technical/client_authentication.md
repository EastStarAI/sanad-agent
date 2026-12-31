---
title: "Bound Client and Agent Authentication"
description: "PKCE-bound Flutter login and P-256-bound Headless Agent authorization through Sanad Portal."
---

# Bound Client and Agent Authentication

## Ownership

`sanad-portal` is the only public Sanad authentication surface. The Flutter
Client and Headless Agent use separate grants and credentials:

- Flutter receives `sanad_client` User access/refresh credentials only after an
  S256 PKCE authorization-code exchange.
- Agent receives a key-bound `sanad_agent` Device Credential only after
  user-code approval plus P-256 proof-of-possession.

The authenticated profile keeps the unique technical `username` separate from
the optional human-facing `display_name`. Flutter presents `display_name` when
it is non-empty and falls back to `username` so older accounts and older hosted
profiles remain compatible.

## Public Lifecycle

The public code remains provider-neutral. Provider choice and callback exchange
are Portal/Backend details. Legacy `/auth/start`, `/auth/status`, `/auth/cancel`,
and `/handoff` are not supported; no transferable polling secret can retrieve a
User credential.

## Flutter Client flow

1. The Client creates a random PKCE verifier in memory and its S256 challenge.
2. A platform callback binding is created before the transaction:
   - Web: exact app origin and popup message receiver.
   - Desktop: literal `127.0.0.1`, ephemeral port, fixed `/oauth/callback` path.
   - iOS/Android: environment-configured claimed HTTPS app/universal link.
3. The Client calls `POST /auth/client/transactions` with registered client ID,
   exact redirect URI, and challenge.
4. The system browser/Portal completes provider login. On iOS and Android the
   authorization page is opened in the external system browser through
   `LaunchMode.externalApplication`, never in an in-app browser view or custom
   tab, so the user's existing provider sessions and saved passwords are reused
   instead of a fresh Google/Apple sign-in inside empty per-app website data.
5. The registered callback receives only a short code and transaction state.
6. The Client validates state and calls `POST /auth/client/token` with the code,
   exact client/redirect, and locally held verifier.
7. Only then is the User access/refresh pair persisted atomically.

Where that pair survives differs per platform, and the difference decides whether a
restart keeps the session. Desktop persists it in `<SANAD_HOME>/auth.json` and keeps the
key material in the OS vault, so the Home is the source of truth. Web has no filesystem
and no vault: the pair lives only in `localStorage` under the Client's shared-preferences
prefix, which browsers scope to the profile directory plus the origin. A Web session
therefore survives a page reload and a Flutter hot restart, and survives a full Client
restart only when both the origin (stable Web port) and the Chrome profile are unchanged
— which is why `sanad-dev` serves every Web Client from a stable origin per Home and
Client slot, records the port it served last, and supplies a Home-scoped
`--user-data-dir` for Chrome Clients.

A loopback Web origin can only authenticate against a Portal that registers it: the
Portal accepts exactly one `SANAD_PORTAL_WEB_CLIENT_ORIGIN` and mirrors it in
`SANAD_PORTAL_CORS_ORIGINS`, so a local deployment registers its own
`http://localhost:<port>`, and the Backend mirrors it in `BACKEND_CORS_ORIGINS`.
Every portal deployment also registers an exact Web `redirect_uri` for the
`sanad_flutter_web` client.

A hosted deployment satisfies neither half for a page served from this machine: its
credentialed CORS allowlist contains only its own hosted origins, and its Web
`redirect_uri` is the deployed app. A local Web Client therefore cannot sign in to,
or even call, a hosted Portal. The decision is explicit: hosted Web sign-in belongs
to the deployed Web app, local Web work with sign-in runs against the local Docker
stack and its registered origin, and Production keeps an exact `redirect_uri`
allowlist. A config-level redirect override is deliberately not offered: it would
let any local page start a real hosted login.

Web `postMessage` validates the exact Portal origin, popup source, message type,
and payload. The Portal success page targets only the registered app origin;
neither side uses `*`. Desktop binds only IPv4 loopback and rejects any other
path. A valid desktop callback returns a no-store page matching the Portal
Success design, with the same completion card, animated status, return action,
and close fallback. Its favicon is embedded as a base64 data URI using the
canonical `sanad-portal/static/favicon.svg` artwork, so the loopback callback
has no external icon request. External font loading is protected by `no-referrer` so the
authorization-code callback URL cannot leave loopback. Mobile keeps `sanad://` as a general application deep-link namespace, but
authentication rejects it and every unrelated claimed link; OAuth completion
accepts only the exact registered HTTPS callback.

### Mobile claimed-link ownership

Android declares three verified HTTPS App Links, one for each Portal environment,
all restricted to `/oauth/android`; `assetlinks.json` binds them to
`com.eaststarai.sanad` and the environment-injected public SHA-256 signing
certificate fingerprints. iOS instead claims the matching Client hosts
(`dev.app`, `staging.app`, and `app`) for `/oauth/ios`. Provider callbacks remain
on Portal, so the final redirect crosses domains and is eligible to open the app;
Apple intentionally retains a Universal Link in Safari when the current page and
target share a domain. Each Client host serves the AASA document binding
`UC2824B99G.com.eaststarai.sanad` only to `/oauth/ios`. If association fails and
HTTP reaches that callback, the edge disables access logging and immediately
redirects to a query-free, no-store failure page instead of forwarding callback
parameters to Flutter Web or Portal. On iOS, `app_links` is the sole callback
owner and `FlutterDeepLinkingEnabled` remains false so GoRouter cannot consume
the OAuth URI as ordinary navigation before PKCE reconciliation. AppDelegate
keeps Flutter's superclass lifecycle delegation, through which `app_links`
receives both application and scene continuation callbacks. Navigation
diagnostics retain only paths and never query, fragment, code, state, or a
redirect carrying them. Missing Android fingerprints return `503` instead of
publishing an unverified association.

Production mobile builds receive the exact callback URIs through
`client/config/prod.json`. Development and Staging builds inject their matching
URIs explicitly and must never reuse another environment's config. Any Debug iOS
build, on Simulator or a physical development device, may use the dedicated
`sanad_flutter_ios_development` registration and exact
`sanad://oauth/ios-development` callback only when the
Client is compiled with `ENVIRONMENT=dev` plus the explicit Development redirect.
This is callback transport for the normal PKCE flow, not an authentication
bypass: the Portal provider, one-time code, token issuance, and authenticated
Backend/Socket session remain real. Profile, Release, Staging, TestFlight, and
App Store builds cannot select this registration and continue to require their
claimed HTTPS callback. Development and Staging Home-screen/device-tool
acceptance uses a signed Profile or reviewed release-candidate; Production
acceptance uses the signed Release/archive artifact.
A Debug iOS build is launched only through Flutter tooling or Xcode and is not a
release gate. Before hosted promotion, inspect the built artifact for team
`UC2824B99G`, bundle `com.eaststarai.sanad`, effective target Client-host
Associated Domain, and embedded exact callback. The hosted private source must
pin a public commit reachable from public `main`, not a content-equivalent PR
head after squash merge. `app_links` subscribes before the system browser opens,
accepts cold-start and warm-link events, and filters exact scheme, host, port,
and path before code/state validation. Flutter's competing built-in Android
deep-link handler is disabled to prevent duplicate callback delivery. After
successful redemption, authenticated navigation enters the bootstrap route
without preserving `/login` as a return destination. Bootstrap rejects stale
auth-only, malformed, or external destinations and falls back to `/home`,
preventing `/login` ↔ `/` redirect loops and a post-login 404. The redeemed
session reaches the app before the cloud gateway is ready, and the gateway can
connect and drop once before the inventory fetch lands; that window is published
as a pending device inventory, so the surface shows a loading state instead of an
empty account and the gateway status stays `connecting` rather than routing to
onboarding. The post-sign-in connect retries once, and a resume-driven reconnect
covers a gateway that stays down.

## Headless Agent Device Authorization

1. `sanad login --portal` creates or loads an Agent-owned P-256 identity from
   the platform credential store: macOS Keychain, Windows DPAPI-protected
   ciphertext, or the capability-selected Linux backend described below.
2. The Agent calls `POST /auth/device/transactions` with the public JWK,
   normalized device display name, and platform.
3. CLI prints only the fixed verification URI, short user code, and shortened
   RFC 7638 JWK thumbprint. Device code and private key remain local and never
   enter CLI arguments, URLs, or output.
4. The user enters the code from another browser, checks device identity and
   fingerprint, authenticates, then explicitly approves or denies.
5. Agent polls `POST /auth/device/token` with a fresh ES256 DPoP-style proof
   containing exact method/URI, time, JTI, and device-code hash. Dart CLI signs
   P-256 through Pointy Castle and serializes the JOSE signature as fixed-width
   raw `r || s`; DER signatures are not sent.
6. Success returns only a key-bound `sanad_agent` Device Credential. No User
   access/refresh token is stored by Headless login.
7. Gateway reconnect first requests a one-use nonce without sending the Device
   Credential, then signs a `SOCKET`/`sanad-gateway:register_device` proof with
   the same P-256 key and sends credential plus proof in registration.

The private key, Device Credential, pending Device Credential, and pairing
authority are separate logical entries scoped by the canonical Sanad Home; none
is persisted in `auth.json`. macOS uses Keychain directly and Windows stores only
DPAPI ciphertext under the protected Home boundary.

Linux first performs a real non-interactive Secret Service capability probe with
a random synthetic write/read/delete. A successful probe selects the direct
freedesktop.org D-Bus backend; otherwise Linux automatically selects an
owner-protected file under `SANAD_HOME`. The fallback file is not described as
encrypted: its protection is the operating-system account boundary, `0700`
directories, `0600` data and lock files, cross-process locking, and atomic
flushed replacement with symlink rejection. The selected backend identity is
non-secret durable metadata. Temporary failure of a selected Secret Service
backend fails closed and cannot read an older owner-file record. A later process
may migrate an owner-file selection to Secret Service only after probing it and
verifying every write; owner-file bytes are deleted only after the backend
identity commits to Secret Service. Failed verification keeps the owner-file
selection and bytes intact. The direct D-Bus path has no `secret-tool` runtime
dependency and rejects locked collections or operations requiring a prompt.

DPoP and Gateway proofs require a fresh `iat`; when the local clock differs
materially, the Agent calibrates against the HTTPS Portal response `Date`,
verifies and persists only the non-secret offset through the same credential
boundary. Each Gateway registration refreshes that calibration so later
operating-system clock corrections replace a stale offset before signing.
Non-HTTPS or malformed time responses are never trusted.

Linux backend failures and Windows DPAPI/library/filesystem failures are
normalized as credential-store-unavailable outcomes. During startup, an
unavailable selected backend disables Agent cloud authority while the local
daemon remains available; pending logout and legacy migration bytes stay intact
for a later verified retry. Startup migrates legacy `device_identity.json` and
secret fields from `auth.json` by writing and reading back the selected entry
before deleting plaintext. An unavailable or unverifiable selected backend fails
closed and preserves legacy bytes only for recovery; it never loads another
backend as active fallback. Explicit mutations still fail rather than claiming
an unverified write or deletion.

## Pairing boundary

One-command pairing remains separate. It begins from an already authenticated
Client and consumes a short-lived pairing credential. Before claim, Agent loads
its vault-backed P-256 key, obtains a one-use Gateway nonce, then sends pairing
authority, public JWK, and proof. Backend consumes the pairing token only after
proof verification and atomically binds the final credential to the JWK
thumbprint, `sanad_agent` audience, hardware, and auth epoch. A lost success
response is retried with the same key/credential but a fresh nonce proof.
This does not turn pairing into user-code login, and Headless Device
Authorization never accepts a pairing token.

## Refresh and logout

Only Flutter User sessions refresh through `/auth/refresh`. Refresh outcomes
remain typed: a trusted `401` is terminal, while network and `5xx/503` failures
retain credentials and cached state.

Socket authentication follows the refresh family, never a heuristic. The Gateway
reports an expired access token and a revoked family as the same `auth_error`, so
a rejected handshake is recoverable: the Client renews once through the typed
refresh (a single in-flight refresh is shared by every caller) and reconnects.
Only a trusted `401` from the refresh, or the Gateway's explicit `auth_revoked`,
ends the session. A foreground resume renews an access credential that is within
`AuthService.accessTokenRefreshLead` of expiry before opening the socket, so a
resume does not start with a handshake that is already guaranteed to fail; a
still-fresh credential is not rotated.

Lifecycle returns are observed once by the auth recovery coordinator. Desktop
hidden returns report no background interval. On mobile and web, a real
background absence of at least 30 seconds reconnects through the socket
controller; when that reuses the live connection, only the shown device's
session-list and open-conversation tail refresh run (two requests, no sidebar or
tasks-tab fan-out). An unanswered list never disconnects or replaces the live
connection; the socket ping timeout owns a dead transport.

The connection controller owns exactly one attempt at a time and stamps each
attempt with the access-credential revision it was built from. An attempt whose
credential was replaced while it was authenticating can never become the live
connection: its rejection is reported as `stale` and ignored by recovery, its
`auth_success` is not published, and the caller that changed the credential owns
the replacement. This keeps a rotated handshake from being mistaken for a
revocation and keeps the Client from holding two authenticated sockets.

The rotated pair is owned by `AuthSessionStore`. On iOS and Android that store is
an atomic file (`<app-support>/sanad_auth/auth_session.json`) written to a
temporary file with an explicit flush and then renamed, so a process death cannot
leave the previous refresh token behind; SharedPreferences stays the desktop and
web store and a legacy mirror everywhere. Every write advances a monotonic
generation, and the pair is persisted before a refresh result reaches any caller.
If `/auth/refresh` answers `401`, the Client re-reads the store once: a newer
persisted generation is adopted and the refresh is retried exactly once, while a
`401` that matches the newest persisted credential stays terminal. Without that
step a single lost write would present an already-rotated token, and the Portal's
replay protection would revoke the whole family (#524).

Native desktop auth mutations retain the
shared `auth.refresh.lock` and credential-free local exchange notification.
Desktop logout snapshots User credentials for Portal revocation, persists
credential-free pending Agent logout while preserving `hardware_id`, and then
requests strict authenticated Local Gateway Agent logout outside the lock. Agent
absence never prevents Client logout; startup deletes the prior Agent credential
before cloud authorization. Deferred Agent enrollment after a Client login that
completed while Agent was absent is intentionally a later account-bound flow.
Device Credentials do not enter this User refresh family. A User login or token
rotation does not make the local Agent eligible for cloud registration. On
Desktop, the Client first asks the authenticated Local Gateway for a non-secret,
key-bound enrollment request identity and includes only that identity in its
normal PKCE transaction. The Agent separately sends its non-secret persistent
hardware identity to Portal so Backend reuses the canonical device record and
preserves its display name; default names are `Sanad Agent (<OS name>)`, never a
hostname or IP address. Portal binds both issuance grants to the authenticated
principal; the Client receives only Client credentials, while the Agent redeems
its Device Credential with its private device code and P-256 proof. The UI stays
`Completing sign-in` until the local status reports completion. No local Agent
preserves Client-only login, and Web/Mobile never probe the Local Gateway.
Likewise, Gateway rejection of an Agent credential never refreshes the User
family.

## Secret boundaries

- PKCE verifier, provider code, device code, proof JWTs, private keys, and raw
  credentials never enter logs.
- Authorization and Device Credentials never enter URLs.
- Refresh credentials are request-body values only.
- User codes are display identifiers, attempt/rate limited, and are not bearer
  credentials.
- `sanad_client` and `sanad_agent` audiences are never cross-accepted.
