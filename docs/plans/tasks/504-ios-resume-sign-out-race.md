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
- [ ] Live iOS resume across the access-token lifetime, observed through the
      hosted logs (no `tokens/revoke` without a user action).

## Definition of Done

- [x] Client analyzer and focused suites pass.
- [x] Owning technical, QA, and Client contract documents are updated in the
      same change.
- [ ] Live device verification on an iOS build.
- [ ] Review-ready pull request opened against public `main`.

## Current status

G0-G3 are complete and verified locally. Remaining: live iOS resume evidence
and the pull request review cycle.
