---
title: "MCP Server Configuration QA"
description: "Security, form, import/export, OAuth, lifecycle, and regression checks for daemon-owned MCP server configuration."
---

# MCP Server Configuration QA

## Authority and security

- Device and Workspace management commands succeed through the authenticated local or cloud gateway using `DeviceCommandClient`. Cloud save/delete/Advanced save/STDIO inspect/OAuth complete require a daemon confirmation ticket. Root-document `replace_mcp_config` remains rejected on cloud. Hosted `/api/mcp` is not used.
- Device and Workspace snapshots preserve same-name Workspace precedence and contain configured markers only, never bearer, header, environment, OAuth access/refresh, or client-secret values.
- Draft inspection uses entered credentials ephemerally and leaves neither configuration nor secret-store files behind.
- Every sensitive discovered MCP tool requests canonical permission before server execution. Denial produces no MCP call and no persisted deny rule, so a later invocation asks again; approval executes once, and repeated exact input honors session/workspace grants and full-access bypass.
- On Windows, a STDIO server receives the cached Machine+User system PATH even when the daemon inherited stale `Path` casing/content. The safe-key allowlist remains intact, only one canonical PATH key is emitted, and an explicit server PATH still overrides the system value. Resolver unit coverage proves success, fallback, TTL, sync injection, and concurrent-read coalescing without requiring the host registry.
- Legacy STDIO credential arguments following recognized flags migrate idempotently to `McpSecretStore`; configuration and snapshots never retain or expose the value, while runtime launch resolves the original argument.
- Export and Advanced initial JSON omit every credential shape. Errors and OAuth status snapshots do not echo response bodies or tokens.

## Form and cards

- The management destination has server cards and no permanent JSON pane. Its embedded Device/Workspace Settings presentation keeps a visible `Add server` action inside the page content rather than relying on a hidden route AppBar. Cards distinguish Enabled, connection health, authentication, transport, tools, and origin.
- Add and Edit share Remote and Local branches. Remote covers Auto/HTTP/SSE plus None/Bearer/OAuth/Custom Headers. Local covers command, structured arguments with paste parsing, and structured environment rows.
- Configured secrets display `Configured` with explicit Replace/Remove; stored values never populate a field.
- Test performs daemon inspection, then review presents detected transport and selectable tools before Save.
- Compact widths keep key/value rows usable, actions wrap, and the fixed footer remains reachable by keyboard.

## Import, export, and Advanced JSON

- Import accepts wrapped, bare-map, and named-single-server shapes; preview reports aliases, warnings, and unsupported fields before seeding the same typed form.
- Duplicate normalized names, command/URL contradictions, inline credential shapes, malformed JSON, and input over 256 KiB fail without mutation.
- Export copies redacted ecosystem JSON and explicitly confirms credentials were excluded.
- Advanced JSON opens for one selected server, requires successful preview, displays changed fields, rejects another server/root document, and rejects stale base or preview revisions.

## OAuth lifecycle

- Discovery accepts explicit metadata or standards-based protected-resource/authorization-server metadata; missing endpoints and registration failures end with redacted actionable errors.
- Discovery reads the path-suffixed protected-resource document of the exact endpoint before the root one, follows a `resource_metadata` URL advertised by a 401 challenge when neither well-known location answers, and refuses a document whose `resource` names another identifier. Requesting a root-only provider and a path-suffixed provider (Google Drive publishes only the path-suffixed document; Linear publishes it and also advertises it in its challenge) both reach an authorization URL.
- Authorization scope selection respects pinned catalog `scopes`, otherwise requests the bounded RFC 9728 protected-resource `scopes_supported` list (at most 64 tokens of at most 64 safe characters, joined at most 2048 characters), rejects a malformed or oversized list as a whole, and sends no `scope` parameter when nothing is advertised; the RFC 8414 authorization-server `scopes_supported` list is not requested.
- An entry that declares `authorization.offline_access` sends `access_type=offline` on its authorization request; an entry that declares nothing gains no new parameter. When the provider returns a refresh token, that stored token is what renews the connection after the recorded expiry; a reconnect that returns none keeps the token already stored, and a connector that holds none ends with an access token and no renewal.
- A pinned catalog redirect accepts both loopback literals (`127.0.0.1` and `localhost`), binds the declared port on loopback, and composes the redirect URI from the declared host verbatim; Asana's entry declares `http://localhost:27890/callback` with `requires_client_secret`, and a non-loopback host is still rejected. Client snapshots expose only status, authorization URL, expiry, and redacted error.
- Authorization uses an opaque flow ID, loopback callback, random state, and S256 PKCE.
- A discovered endpoint is contacted only when trusted: HTTPS anywhere, plaintext HTTP only on loopback or on the host of a connector the user typed as HTTP (an HTTPS connector never falls back), while user-typed endpoints keep their scheme on any host and a saved refresh URL keeps working; an untrusted address fails in the bounded `metadata_unavailable` state before a credential is sent, and a redirect answer is refused instead of followed.
- Approval validates state and exchanges the code; access/refresh/client-secret values move directly into daemon secret storage before normal runtime inspection.
- Cancellation and expiry close callback resources. Wrong state, denied authorization, failed exchange, and late callbacks are terminal and cannot persist partial configuration.
- Retrying starts a fresh flow. Closing the browser leaves the bounded flow pending until cancellation or expiry; it never creates an unbounded poll or listener.

## Connector directory

- The shipped catalog carries 67 reviewed entries (64 from the curated Hermes port deduplicated
  with Linear/DeepWiki/Figma, plus Gmail/Google Drive/Azure DevOps); `n8n-official` and
  `unreal-engine` are intentionally absent. Every entry loads with zero skips, declares a unique
  `rank` 1–67 (top five: Notion, Linear, Atlassian, Figma, Todoist), stays within description and
  advisory limits, and contains no Hermes or `config.yaml` instructions. The generator `--check`
  reports 67 entries and every document round-trips through the load parser.
- The `paypal` and `square` entries declare `transport.kind: sse` for their `/sse` endpoints,
  matching provider documentation that describes `/sse` as SSE and `/http` as Streamable HTTP;
  no other ported entry declares a `/sse` URL as `streamable_http`. Porting residuals (`suggest` dropped,
  `connector_slug` aliases not modeled, header/API-key alternatives left to custom servers, and
  Better Stack's paired snake_case/display-label excludes) are recorded in the configuration guide.
- The Connectors tab opens on one unified list of catalog connectors and custom servers with source
  badges, search, and state filters (All, Connected, Needs attention, Not connected). Rows sort by
  catalog `rank` first (lower rank before higher, ranked before unranked), then needs-attention rows,
  then connected, then not connected; disabled connectors fold into Not connected. Search filters
  by name, id, and description; an empty result names the query or active filter instead of showing
  a blank list.
- Each compact row shows description, daemon state, tools summary, inline enable switch, primary
  Connect/Reconnect action, and overflow menu, with a bundled icon resolved from the real catalog id
  (the first-letter fallback is for an unknown custom server only). Tapping a row opens the dedicated
  scrollable detail dialog with Overview, Authorization, Settings, and Tools sections; Settings is
  reachable above a bounded, separately scrollable tool list, and the list stays visible behind the
  dialog and updates from daemon truth. The header provides Add custom server and Manage custom
  servers.
- Connect with no authorization completes in one step. An OAuth entry opens the provider page in the
  browser, the row says sign-in is in progress, and approval returns to the running Client with the
  row connected and its tools visible — with no manual reload and no second configuration when Retry
  is used after a failure.
- A user-supplied client asks only for the public application ID. No field, line, or log on this
  surface displays a secret, and an edit view still receives configured markers only. An entry that
  declares `requires_client_secret` asks for the secret after the ID in a masked field, never asks
  again while the Agent holds one, and asks again after a revocation, which deletes the secret and
  keeps the client ID.
- On a host with no browser handler, Connect still starts the flow instead of failing: the Client
  shows the authorization address with a copy action, a Check again action, and Cancel sign-in.
  Copying, checking, and cancelling never start a second authorization; cancelling ends the daemon
  flow, checking re-reads the same one, and the address appears in no log, snapshot, or failure
  message.
- The dialog states bounded, localized failures for an unreachable authorization server, an unknown
  entry, and an unreachable tool read; daemon error text never appears verbatim. Authorization shows
  granted or requested scopes, setup guidance, the exact redirect, and reauthorization.
- An unreachable tool read keeps the previously listed tools and their enable state on screen and
  disables every switch until a read succeeds, so a failure cannot imply a changed selection. The
  Tools section search filters the list locally and shows the visible and enabled count.
- Tool switches write through the daemon: disabling sends the exact name, and enabling a tool the
  selection excluded sends an explicit include list. A failed write shows the bounded message and
  reloads daemon truth instead of retrying automatically.
- An OAuth completion returns the tool selection the daemon resolved with the configuration, so
  approving an entry never widens it to every tool the server offers. Verify the completion payload,
  not only the resulting row.
- Icons never come from the network: a bundled mark, a declared allowlist name, then the first
  letter. Verify no connector triggers an icon or favicon request.
- Custom servers stay available in the unified list with source badges. Add custom server and edit
  open the typed form; Manage custom servers still provides import with preview, export, and
  one-server Advanced JSON while hiding catalog entries so each connector has one writable row.
  Removing a custom server asks for confirmation. The Advanced JSON dialog still requires a preview
  before Save. Custom-server surfaces use the term custom server rather than MCP.

## Atlassian/Jira OAuth scope round

The 546 live round connected Atlassian through DCR and received 41 granted `*:agent-interface`
scopes while every Jira read/search tool failed with `401 Unauthorized; scope does not match`.
The catalog entry pins no scopes, and the daemon previously sent no `scope` parameter, so Atlassian
granted its agent-interface default set instead of the classic resource scopes advertised by its
RFC 9728 protected-resource document (`read:jira-work`, `write:jira-work`, `read:me`, and others).

A re-live of the Jira round must verify:

- The authorization URL carries a `scope` parameter with the 22 scopes advertised by
  `https://mcp.atlassian.com/.well-known/oauth-protected-resource/v1/mcp/authv2` (from `read:me`
  through `write:all:twg`, including `read:jira-work` and `write:jira-work`), not `*:agent-interface`.
- Consent completes through DCR as `Sanad Agent` with the classic Jira/Confluence/Compass
  permissions, and the token exchange succeeds.
- The flow snapshot reports the derived list as `requested_scopes`, and the persisted connector
  record (`oauth.grantedScopes`) plus the Client "Permissions granted" chips carry the classic
  resource scopes the token response returns in `scope`; when a provider reports no `scope`, the
  existing display fallback is the catalog-declared `scopes` (Atlassian pins none), which stays
  labelled as requested. The Client chips still render from daemon data with no client change.
- `mcp__atlassian__search`, `mcp__atlassian__searchJiraIssuesUsingJql`, and
  `mcp__atlassian__getVisibleJiraProjects` return real Jira data (the existing `KAN-1` issue) instead
  of the 401 scope mismatch.
- `mcp__atlassian__getAccessibleAtlassianResources` still returns the real site, and the
  disconnect/removal and log/dump hygiene checks still pass.

## Automated verification

- Agent: connector catalog validation/loading tests (67 shipped entries, unique ids and ranks, ported-entry round-trip, localhost redirect, rank parsing/rejection), MCP configuration/secret/import/Advanced tests, runtime inspection tests, OAuth lifecycle tests, local protocol tests, and remote-management rejection tests. `mcp_oauth_scope_selection_test.dart` covers pinned entry scopes winning, advertised protected-resource scopes (including the Atlassian list), the no-advertised-scope fallback, ignoring authorization-server-level scopes, deduplication/trimming, and whole-list rejection of malformed or oversized metadata. `connector_removal_deferred_test.dart` covers removing one of several connected connectors leaving the surviving connectors' tools in a new session's deferred catalog and `tool_search` without a daemon restart, a stale pooled connection being reconnected instead of withdrawn, and forgetting one connector without re-listing the others; `di_mcp_runtime_sharing_test.dart` pins the shared runtime manager between the turn catalog and the workspace MCP coordinator.
- Protocol era and stateless elicitation: `mcp_stateless_protocol_test.dart` covers the `server/discover` probe selecting 2026-07-28, falling back on a legacy-version error or bounded silence (HTTP and STDIO), the per-server `protocolEra` override and config validation, rebuilding the managed connection when `protocolEra` changes, capability advertisement in stateless `_meta` only with a presenter, a modern MRTR `tools/call` `input_required` reaching the presenter with masked secret fields and completing, decline/cancel/timeout fail-closed, a human wait longer than the managed active tool-call budget still completing, an explicit `elicitationTimeout` still timing out, an ordinary call without elicitation still hitting the active budget, full-access zero-field auto-accept, no automatic replay after an exchange (including a lost response stream and a header mismatch, which the Streamable HTTP client converts into a non-retried failure), bounded credential-sanitized cause plus runtime type on post-elicitation failures without server `data` or answer values (first attempt and reconnect retry), the CLI `sanad run` pending notice plus `sanad session permission` enum/text validation end to end (rejecting an unknown enum value with a message naming allowed values and resuming the tool on a valid answer), and the legacy connector fallback path.
- Elicitation residuals: `mcp_elicitation_runtime_test.dart` covers cancelling a pending elicitation/stop/timeout, closing the cancelled connection, releasing the per-server serialized tail, proving a second call on the same server reaches completion instead of hanging, concurrent cold connection attempts sharing one connection, and a cancelled connect attempt not overwriting a newer connection; `elicitation_bridge_test.dart` covers selective elicitation cancellation, the value-free `cancelled` resolution, and leaving unrelated ordinary permission waits intact; `runtime_catalog_test.dart` covers passing the run cancellation scope into the MCP tool context and cancelling live pending waits; `session_observability_gateway_e2e_test.dart` covers live in-memory pending elicitation projection in `sessions_list` and `get_session_history` (JSON and text) clearing after cancel; `run_command_test.dart` covers the `--json` pending notice on `stderr` with exactly one JSON envelope on `stdout`; `mcp_stateless_protocol_test.dart` covers an OAuth connector whose references were cleared exposing no deferred tools while configuration stays and connect refuses before transport; `mcp_elicitation_test.dart` and the CLI enum test cover the allowed-values error without echoing the rejected value; `cli_tool_formatter_test.dart` covers bounded safe identifier summaries, unsafe/arbitrary-text and credential-shaped-value omission, error skip, and truncation; `secrets_redactor_test.dart` covers GitHub token prefixes; `secret_vault_test.dart`, `mcp_elicitation_runtime_test.dart`, and `connector_authorization_revocation_test.dart` cover replaced-entry-only MCP secret cleanup that deletes only references no resulting Home connector document names (a legacy document's references stay without a migration-marker veto), never enumerates the vault, never scans or chmods nested managed workspace files, skips malformed/oversized documents, and deletes nothing when the vault is opening.
- Client: typed runtime-client tests; form branch/configured-secret/import widget tests; elicitation request card tests covering inline enum choice rows selectable by mouse and keyboard and fullwidth display-text folding; and management-card Export, Advanced preview/save, tool-selection, origin/precedence, compact-width, and semantics tests.
- Client connector directory: catalog projection and state buckets/filters/ordering (rank first, then attention first, disabled folded into not connected), compact row contents and overflow/primary actions, tool access/label hints, unified catalog+custom list with header management actions hiding catalog entries, detail dialog sections and tool search, offline/retry, both connect paths (no-auth and OAuth with poll and completion), the refused-start retry, the user-supplied client and masked secret dialogs, remove confirmation, per-tool writes in both directions, and the unreachable-server failure that keeps the previous list.
- Management accessibility assertions cover a named expandable card, an independently named/toggled server control, and named/toggled tool controls; compact verification uses a 320 px logical width and fails on any layout exception.
- Advanced JSON tests must close through the real dialog animation so controller ownership and post-close reload cannot regress into use-after-dispose failures.
- Run both analyzers. Run the daemon-backed local MCP protocol E2E with isolated temporary state and `--concurrency=1`. Migration and OAuth loopback use bounded real filesystem/HTTP fixtures in agent tests; do not add or run external STDIO/OAuth fixtures unless they are deterministic, secret-free, and prove a boundary not already covered.
