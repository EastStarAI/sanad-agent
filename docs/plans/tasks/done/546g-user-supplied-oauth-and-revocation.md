---
title: "Task 546g — User-Supplied OAuth Client and Authorization Revocation"
issue: "https://github.com/EastStarAI/sanad-agent/issues/546"
status: completed
reference_grounding: "required"
evidence_id: "E546"
delivery: "[PR 552](https://github.com/EastStarAI/sanad-agent/pull/552)"
---

## Completion — 2026-12-14

Delivered on `plan/546-capabilities-connectors` in
[PR 552](https://github.com/EastStarAI/sanad-agent/pull/552), together with the rest of Plan 546,
after independent review of this package. Analyzer and test evidence for the package is recorded
in that review and in the pull-request checks on the branch; no number is restated here. The gate
and acceptance checklists below are the authored scope record rather than a remaining-work list.

Open exception: `graphify update .` was not run — the `graphify` CLI is not installed in this
environment and no `graphify-out/` graph exists in this worktree.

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

- [x] Confirm the existing discovery, PKCE, registration, and refresh paths and where a supplied
      client slots in. The decision lives in `McpOAuthClientResolution.resolvePath` and is applied by
      `McpOAuthService.start` after discovery, so the registration advertisement is known first.
- [x] Enumerate the vault namespaces and the exact reference format used for secrets: `McpSecretStore`
      writes into the Agent vault `mcp:` namespace with opaque `mcp-secret://<uuid>` references, and
      the previous owner-only `mcp_secrets.json` file is only read when the process did not open the
      vault for that Home.
- [x] Define the scope display source and its fallback when the provider reports none: the token
      response `scope`, stored as `oauth.grantedScopes` and projected as `granted_scopes`; when it is
      absent the declared `scopes` are shown and labelled as requested, and with neither no block is
      rendered.

### G1 — Supplied client

- [x] Accept a client id and optional secret for one connector, with validation before any network
      call (`McpOAuthClientResolution.validateClientId` / `validateClientSecret`; the rejected value is
      never repeated).
- [x] Store the secret in the vault and the remaining values in configuration: `complete_mcp_oauth`
      writes the client secret through the vault mutation and the client id, endpoints, expiry, and
      granted scopes into the configuration.
- [x] Drive the flow with the pinned redirect when the provider requires an exact match: the entry
      declares `authorization.redirect`, the daemon binds that port, and an unavailable port is
      reported as `connector_redirect_mismatch` naming the exact expected address.

### G2 — Transparency

- [x] Show granted scopes and connection state for each connector (card state chip plus the scope
      block, with the requested-scope fallback).
- [x] Provide reauthorization without recreating the configuration (`connect_connector` for the same
      entry id; a stored client is reused, so the dialog does not return).
- [x] Provide revocation with a confirmation that states what is removed
      (`revoke_connector_authorization` behind a dialog that names the sign-in and its tools as removed
      and settings, tool choices, and configuration as kept).

### G3 — Verification

- [x] Prove no secret reaches a snapshot, log line, export, or advanced editor:
      `agent/test/capabilities/mcp_oauth_client_paths_test.dart` projects the flow snapshot, status,
      configuration snapshot, export document, Advanced JSON, and captured log records through the
      forbidden-value list.
- [x] Prove revocation clears credentials, drops tools, and keeps configuration:
      `agent/test/interfaces/connector_authorization_revocation_test.dart` checks the vault, the
      configuration document, the catalog state, and the model-facing tool catalog.
- [x] Cover each failure state with a focused test: registration unavailable, invalid client, redirect
      mismatch (service and connect levels), scope denied, expired flow, revoked grant, and a connector
      with nothing to revoke.
- [x] Prove the priority at the connector boundary, not only in the resolver: a stored client on a
      provider that also advertises dynamic registration resolves as `configured` and reaches no
      registration endpoint (`connector_catalog_commands_test.dart`).

## Acceptance Criteria

- [x] Given a provider without dynamic registration, when the user supplies a client, then
      authorization completes and the connector becomes usable.
- [x] Given a wrong redirect port, when authorization is attempted, then the failure is reported in
      plain language with the exact expected value.
- [x] Given a connected connector, when the user revokes it, then its tools are gone from the
      catalog and the entry reads disconnected.
- [x] Given any state, when the client requests a snapshot, then it contains no token or client
      secret.
- [x] Automated coverage proves the three-path priority, secret projection, and revocation.

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/`; `fvm flutter analyze` clean in `client/`.
- [x] Focused OAuth and settings suites pass.
- [x] Authorization documentation updated, including the provider setup steps a user must follow
      (`docs/technical/mcp_server_configuration.md`).
- [x] Localization for `en` and `ar` complete (`untranslated.txt` is empty).
- [ ] `graphify update .` — the `graphify` CLI is not installed in this environment and this
      worktree has no `graphify-out/`, so the graph refresh is an open item.
- [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552).
