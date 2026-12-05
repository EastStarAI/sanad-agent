# 524 — Durable mobile credential rotation

## Goal

A Client refresh can no longer present a refresh token older than the one the server already issued: the rotated pair is persisted durably before it is used, a `401` re-reads the store once, and only a `401` that matches the newest persisted credential ends the session.

## Locked decisions and scope

- Client-only change. No server change and **no grace window** for a rotated token; replay protection stays strict (owner decision).
- The durable store owns the credential pair on mobile; SharedPreferences stays as a legacy mirror and as the store on desktop and web.
- `auth_revoked` stays terminal, ordinary disconnects stay recoverable, and only a `401` from `/auth/refresh` (or `auth_revoked`) ends a session — the #504 contract is unchanged.
- No change to how attachments, conversations, or the Gateway handshake work.

## Gates

### G0 — Discovery
- [x] Confirm the server-side fact: `client_sessions.revoked_reason = replay_detected` at 2026-12-04 17:46:02.569 for family `5e977444…`, with the token issued at 17:29:29 never used.
- [x] Reproduce the failure path on an Android emulator: stale token → portal `401` → client logout, family revoked with `replay_detected` at 22:15:20.592.
- [x] Confirm the rotated pair survives a process kill on Android (durability holds there), narrowing the lost-write hypothesis to iOS.
- [x] Read the current persistence path: `_persistAuthPair` writes one session blob plus two legacy mirrors in three sequential awaits; nothing compares the token in hand with the token in the store.

### G1 — Durable session store
- [x] Add `AuthSessionStore` with a generation-carrying `AuthCredentialPair`.
- [x] Implement an atomic file store (temp file + flush + rename) for mobile.
- [x] Keep a SharedPreferences-backed store as the desktop/web fallback and legacy mirror.
- [x] Unit-test atomicity, generation monotonicity, corrupt-file recovery, and clear.

### G2 — AuthService integration
- [x] Read the durable store before the legacy blob and mirror keys, and migrate a legacy pair into it once.
- [x] Persist every rotated pair through the store before returning success to any caller.
- [x] Send only the newest persisted generation; on `401`, re-read the store once, adopt a newer pair, and retry exactly once.
- [x] Clear the store on logout.
- [x] Cover the retry-once and terminal paths with tests.

### G3 — Verification
- [x] `fvm flutter analyze` clean.
- [x] Targeted unit/widget tests pass (57 in the auth, socket-recovery, and guard suites).
- [x] Guards pass.
- [x] Documentation updated (`client/AGENTS.md`, `docs/technical/client_authentication.md`).
- [ ] Live iOS confirmation on a device after the next build (the losing-write window cannot be forced on a simulator).

## Acceptance criteria

- [ ] A successful refresh persists the rotated pair durably before its result is observed by a caller.
- [ ] A `401` whose stored credential is newer than the one sent adopts the stored pair and retries once, and the session survives.
- [ ] A `401` that matches the newest persisted credential still ends the session and clears local credentials.
- [ ] Killing the app immediately after a successful refresh never leaves the store holding the previous refresh token (covered by a store-level test that fails a partial write).
- [ ] No server change and no replay grace window.

## Definition of Done

- [ ] Analyzer and targeted tests pass.
- [ ] Owning docs updated in the same change.
- [ ] Delivery follows the PR lifecycle skill: labels, verification evidence, squash merge after review.

## Status

Current gate: **G3**. Remaining: live iOS confirmation after the next build, then delivery.
