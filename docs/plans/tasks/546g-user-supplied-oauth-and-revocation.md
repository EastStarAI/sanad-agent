---
title: "Task 546g — User-Supplied OAuth Client and Authorization Revocation"
issue: "https://github.com/EastStarAI/sanad-agent/issues/546"
status: planned
reference_grounding: "required"
evidence_id: "E546"
---

## Goal

Make providers usable when they do not support dynamic client registration, without committing any
shared secret, and give the user a real off switch: revoke the authorization.

## Locked decisions

- Three authorization paths, in this priority order: an existing user configuration, dynamic client
  registration when advertised, then a user-supplied client.
- A user-supplied client is entered once per connector, stored in the Agent vault, and referenced by
  name in configuration. Non-secret values may be stored plainly; the secret never is.
- The redirect host and port for a provider that requires an exact match are declared by the
  catalog entry, and the UI states that the browser must run on the same machine as the daemon.
- Failure states are explicit and bounded: registration unavailable, redirect mismatch, scope
  denied, expired flow, and revoked authorization.
- Revocation removes stored credentials for the connector, marks the entry disconnected, and drops
  its tools from the catalog; it never deletes the connector configuration.
- Tokens and client secrets never appear in snapshots, logs, exports, or advanced JSON.

## Gates

### G0 — Discovery

- [ ] Confirm the existing discovery, PKCE, registration, and refresh paths and where a supplied
      client slots in.
- [ ] Enumerate the vault namespaces and the exact reference format used for secrets.
- [ ] Define the scope display source and its fallback when the provider reports none.

### G1 — Supplied client

- [ ] Accept a client id and optional secret for one connector, with validation before any network
      call.
- [ ] Store the secret in the vault and the remaining values in configuration.
- [ ] Drive the flow with the pinned redirect when the provider requires an exact match.

### G2 — Transparency

- [ ] Show granted scopes and connection state for each connector.
- [ ] Provide reauthorization without recreating the configuration.
- [ ] Provide revocation with a confirmation that states what is removed.

### G3 — Verification

- [ ] Prove no secret reaches a snapshot, log line, export, or advanced editor.
- [ ] Prove revocation clears credentials, drops tools, and keeps configuration.
- [ ] Cover each failure state with a focused test.

## Acceptance Criteria

- [ ] Given a provider without dynamic registration, when the user supplies a client, then
      authorization completes and the connector becomes usable.
- [ ] Given a wrong redirect port, when authorization is attempted, then the failure is reported in
      plain language with the exact expected value.
- [ ] Given a connected connector, when the user revokes it, then its tools are gone from the
      catalog and the entry reads disconnected.
- [ ] Given any state, when the client requests a snapshot, then it contains no token or client
      secret.
- [ ] Automated coverage proves the three-path priority, secret projection, and revocation.

## Definition of Done

- [ ] `fvm dart analyze` clean in `agent/`; `fvm flutter analyze` clean in `client/`.
- [ ] Focused OAuth and settings suites pass.
- [ ] Authorization documentation updated, including the provider setup steps a user must follow.
- [ ] Localization for `en` and `ar` complete.
- [ ] `graphify update .` run after the change.
- [ ] Delivered in the shared feature pull request.
