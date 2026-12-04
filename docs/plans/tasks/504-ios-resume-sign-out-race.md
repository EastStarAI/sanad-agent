---
title: "iOS Resume Sign-Out Race"
status: in-progress
issue: "https://github.com/EastStarAI/sanad-agent/issues/504"
---

## Goal

Stop the Client from signing itself out after a foreground resume whose access
token expired, and keep exactly one socket connection attempt owned at a time.
Addresses Issue #504.

## Locked decisions and scope

- A rejected socket handshake is never terminal on its own. The Gateway reports
  an expired access token and a revoked family as the same `auth_error`, so the
  typed `/auth/refresh` outcome (trusted `401`) and the Gateway's explicit
  `auth_revoked` are the only session-ending evidence.
- The connection controller stamps every attempt with the access-credential
  revision it was built from. An attempt whose credential was replaced while it
  authenticated is reported as `stale`, is never published as `ready`, and is
  replaced by the caller that changed the credential.
- A foreground resume renews an access credential that is within its renewal
  lead of expiry before opening the socket, so the first handshake is not
  guaranteed to fail. A still-fresh credential is not rotated.
- Server-side rotation and replay detection stay strict; this task does not add
  a grace window or relax family revocation.
- Out of scope: server changes, UI copy, connection backoff policy, and eager
  token rotation on every resume.

## Gates

### G0 — Investigation and contract

- [x] Trace the hosted evidence (`auth_error` after a successful refresh, then a
      client-initiated `tokens/revoke`) to the Client recovery path.
- [x] Read the owning contracts (`client/AGENTS.md`,
      `docs/technical/client_authentication.md`,
      `docs/qa_maintenance/mobile_session_resume_recovery_qa.md`).

### G1 — Credential-revision connection ownership

- [x] Add an access-credential revision to `SocketConnectionController`.
- [x] Reuse a live or in-flight attempt only while it carries the current
      credential.
- [x] Report a superseded handshake's rejection as `stale` and never publish its
      `auth_success`.

### G2 — Recovery classification

- [x] Remove the "fresh token rejected ⇒ terminal" heuristic from
      `SocketAuthRecoveryCoordinator`.
- [x] Ignore `stale` rejections; bound recoverable retries without ending the
      session.
- [x] Renew an expiring credential before the resume handshake through
      `AuthService.ensureFreshAccessToken`.

### G3 — Verification and documentation

- [x] Focused controller tests cover supersession, in-flight reuse, live reuse,
      and a real rejection of the current credential.
- [x] Focused coordinator tests cover the incident scenario, stale rejections,
      the retry bound, and the existing terminal and transient contracts.
- [x] `fvm flutter analyze` passes for the Client.
- [x] Technical and QA documentation record the new contract and scenarios.

### G4 — Live verification

- [x] Android emulator (`Sanad_Review_API35`, 1.0.27 debug build from this
      branch, production endpoints) signed in, backgrounded with the screen off
      for 63 minutes past the access-token expiry, then resumed.
- [ ] iOS device resume across the access-token lifetime.

## Acceptance Criteria

- [x] Given a handshake in flight when the access token rotates, when that
      handshake is rejected, then the rejection carries `stale: true`, the
      session is not ended, and the replacement attempt authenticates.
- [x] Given a rejected handshake from the current credential, when recovery
      runs, then exactly one refresh and one reconnect execute.
- [x] Given a rejected freshly refreshed token, when recovery is exhausted, then
      credentials and cached state remain and no logout is sent.
- [x] Given `auth_revoked` or a trusted refresh `401`, when it arrives, then the
      Client clears credentials once and shows login.
- [x] Given a resume with an access token inside the renewal lead, when the app
      becomes active, then the credential is renewed before the handshake opens.
- [x] Live Android resume: one refresh, one reconnect, no logout, family intact.
- [ ] Live iOS resume across the access-token lifetime, observed through the
      hosted logs (no `tokens/revoke` without a user action).

## Evidence

Android live run (production, family `a2c9627f66`, access credential minted
2026-12-03T23:31:44Z):

```
02:35:00.733 [AuthService] Refreshing access token via portal...
02:35:01.194 [AuthService] Token refreshed successfully
02:35:01.209 [SanadSocket] Connecting to cloud gateway
02:35:01.756 [SanadSocket] auth_success id=<redacted>
```

Server side for the same window: exactly one
`POST /api/internal/auth/refresh 200` (00:35:03Z), zero
`POST /api/internal/auth/tokens/revoke`, `client_sessions.last_active_at`
advanced to 00:35:03.984Z, and the refresh family stayed unrevoked with a
rotated token (`1561` -> `1562`). No `auth_error` and no `stale` rejection was
logged: the resume renewed the credential before the handshake opened.

## Definition of Done

- [x] Client analyzer and focused suites pass.
- [x] Owning technical, QA, and Client contract documents are updated in the
      same change.
- [x] Live device verification on an Android emulator.
- [ ] Live device verification on an iOS device.
- [x] Review-ready pull request opened against public `main` (#505).

## Current status

G0-G4 are complete: analyzer, focused suites, CI, and the live Android resume
are green. The pull request is open as #505; the iOS live run and the merge
remain.
