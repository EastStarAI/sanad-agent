---
title: "MCP Server Configuration, Secrets, and Inspection"
description: "Daemon-owned MCP configuration, secret handling, inspection, OAuth, import/export, runtime isolation, and the reviewed connector catalog with its tool-selection precedence."
---

# MCP Server Configuration, Secrets, and Inspection

## Scope and authority

The local daemon is the only authority for MCP configuration persistence, secret storage, connection inspection, transport detection, OAuth state, and tool discovery. The client sends typed user intent and renders redacted daemon results. Cloud and local MCP management share the daemon protocol relay under [Remote Device Control Threat Model](remote_device_control_threat_model.md). Hosted REST `/api/mcp` is forbidden. Root-document `replace_mcp_config` stays rejected on cloud.

`sanad mcp list` is the second and only other surface that reports MCP configuration, and it is read-only: it prints the selected Home's `mcp_config.json` path with each configured server's name, transport, and target, as specified in [Sanad CLI Architecture](sanad_cli_architecture.md). It merges no Workspace definition, opens no Agent vault, resolves no secret, detects no transport, probes no connection, discovers no tool, and writes no MCP configuration or secret. Every mutation and every live answer described below remains daemon-owned.

Device and Workspace definitions remain independent. A Workspace definition with the same normalized name overrides the Device definition in the effective catalog.

Discovered MCP tools join the per-turn catalog with sensitive approval metadata. `LocalRuntimeCatalog` must call `PermissionManager` before `McpRuntimeManager.executeTool`; rejection never reaches the MCP server, while once, session, workspace, and full-access behavior remain owned by the canonical permission policy.

## Server-initiated elicitation

A managed MCP connection advertises the client `elicitation` form capability only when a presenter is installed. The daemon installs its bridge-backed presenter for managed tool connections and routes `elicitation/create` (form mode only) to the session that owns the active, serialized tool call for that server. Interactive terminals render the same validated form. Daemon-backed headless and non-interactive REPL surfaces leave valid requests pending for explicit intervention rather than guessing an answer; the legacy in-process `CliPlatform` (`agent/bin/cli.dart`) has no daemon/gateway intervention channel to leave an unanswerable request pending, so it prompts when stdin is interactive and otherwise declines valid forms fail-closed as the one explicit non-interactive boundary.

The sole daemon-side automatic acceptance exception is a zero-field confirmation when the active call's effective root policy is `fullAccess`: `McpRuntimeManager` resolves the same `WorkspacePolicyStore.resolveForRoot(WorkspacePolicyScope.toolRoot(...))` policy that `PermissionManager` uses for workspace approvals, auto-accepts with empty content without calling the presenter, and logs only `MCP elicitation accepted: reason=auto_accepted_full_access`. Turn-level metadata such as `allow_all_tools` or a claimed permission mode never triggers this. A full-access form with fields still goes to the presenter, and malformed or oversized requests decline fail-closed before any acceptance path. The explicit `sanad run --allow-all-tools` CLI path below is a separate CLI decision, not a daemon policy exception.

`McpElicitation` bounds and validates the request before anything reaches the Client: at most 16 primitive fields (string, number, integer, boolean, with string enum options), message at most 4000 characters, request/response payloads at most 32/64 KiB, and no arrays, nested objects, unknown schema constraints, or unsupported schema dialects. A form may have zero fields — a plain confirmation — and then accepts with empty content; a form with fields accepts only schema-valid submitted values and is never accepted empty. Server-supplied display text (message, field titles/descriptions, and option labels) is stripped of control characters, bidi overrides, and invisible Unicode tag characters before rendering, and fullwidth ASCII (`U+FF01`–`U+FF5E`) plus ideographic space are folded to ordinary display characters; field names and enum values carrying unsafe characters are rejected, and their exact values are never folded. Fields whose name, title, or format indicates a secret are masked on both Agent and Client. The managed tool call itself runs under a 60 s active work budget (`McpRuntimeManager.managedToolCallTimeout`) that bounds transport and server work only: while the presenter is waiting for a human answer the budget is suspended and it resumes afterward, so a long form or approval wait is never cut short by the tool-call guard. Fail-closed decline is reserved for requests that cannot be safely rendered, validated, or routed to the active call (malformed, over-bound, unsupported/URL mode, invalid schema/values, no active serialized tool/session context, or no presenter), the legacy in-process non-interactive boundary above, or an explicit caller-configured timeout; an explicit timeout still bounds the presenter wait, and there is no default elicitation timeout; the manager adds a short `presenterTimeoutFallbackGrace` (100 ms) only so a presenter honoring its in-band timeout can emit the canonical `timed_out` resolution before the fallback aborts an unresponsive presenter.

The request travels over the existing canonical `tool.permission_request` / `tool.permission_response` family under `tool_name: mcp_elicitation` with a normalized `elicitation` payload. `PlatformRuntimeBridge.requestElicitationPermission` binds it to one session, honors an optional caller-configured timeout (unset by default, matching existing approvals that wait without a timeout; when it elapses the caller declines and a value-free `tool.permission_resolved` with `outcome: timed_out` clears the card), and accepts only a response from that session with a valid `elicitation_action`. Accept requires schema-valid values; a form with fields also requires non-empty `elicitation_content`, while a zero-field confirmation accepts absent or empty content. Malformed, cross-session, wrong-kind, unknown, or invalid values are refused while the request stays pending; an invalid enum value is rejected with a message naming the allowed option values and never echoing the submitted value. Only the action is retained in the in-memory resolution record; submitted values never enter logs, events, resolution records, or cache.

**Cancellation and tail release.** A run cancellation scope (Stop, timeout, or an error path) cancels the active managed MCP call and any pending elicitation wait. The bridge resolves the elicitation waiter as cancelled with a value-free `tool.permission_resolved` outcome `cancelled`, and `McpRuntimeManager` closes the superseded connection, rejects the cancelled call without a server error payload, and releases the per-server serialized execution tail in `finally`. Concurrent cold connection attempts for the same server config coalesce on one stored connection. A connection attempt invalidated by cancellation or a newer generation checks its scope before storing and never overwrites the live connection map, so the next call on the same server starts cleanly instead of hanging behind a released or stale tail.

Terminal surfaces share `CliElicitationPrompt` and `CliElicitationFieldParser` under `agent/lib/interfaces/platforms/`: `sanad chat` REPL and standalone interactive sessions render the bounded connector/message text plus typed fields, prompt for typed, secret, and optional fields (Enter skips an optional field), accept enum index/value/label and y/n or numeric input, re-prompt invalid values without echoing rejected input, map the decline/cancel control words to their actions and EOF to decline, and read secret-marked fields through hidden input that is never echoed, stored in history, or printed. `sanad run` leaves valid elicitation requests pending by default and prints a value-free notice naming the request id, sanitized connector, session id, and the exact `sanad session permission <session> -r <request> --elicitation-action accept|decline|cancel [--elicitation-content '<json>']` answer path; the notice uses stderr, so `--json` keeps stdout as exactly one result envelope; `--allow-all-tools` accepts only a zero-field confirmation with empty content and still leaves field forms and secret requests pending. While the run waits, another terminal can answer the pending request with `sanad session permission`: schema-valid enum/text content resumes the presenter, the daemon validates it against the requested form, reissues the MCP call, and the same `sanad run` follows the completed tool and turn, while an unknown enum value or invalid content is refused and the request stays pending. Non-interactive REPL sessions leave valid requests pending the same way; malformed requests decline fail-closed. The legacy in-process `CliPlatform` uses the same prompt when stdin is interactive and declines malformed or non-interactive input fail-closed because it has no daemon/gateway intervention channel. `sanad session show` displays the same elicitation intervention guidance with sanitized connector/message text, and `sanad session permission` accepts `--elicitation-action`, `--elicitation-content`, or the matching `elicitation_action` / `elicitation_content` keys in `--file`, validates action/content and file/flag conflicts locally, and never echoes submitted values in output, parse errors, or `--json`.

On a 2026-07-28 stateless connection the same presenter receives server-initiated input through multi-round-trip (MRTR): a `tools/call` result with `resultType: input_required` carries `inputRequests` (including an `elicitation/create` form request), the client invokes the registered `onElicitationRequest` handler, and reissues the original call with the matching `inputResponses` plus the server's opaque `requestState` until a terminal result. The response shape is the library's `action` + `content` form, and it passes through the same `McpElicitation` parsing, bounds, secret masking, validation, fail-closed decline/cancel/timeout behavior, and full-access zero-field confirmation rule as the legacy path. Capability advertisement travels in the stateless `_meta['io.modelcontextprotocol/clientCapabilities']` on every request only when a presenter is installed, exactly like the legacy `initialize` capabilities object.

The Sanad Client presents `ElicitationRequestCard` in the composer with localized controls and clears its controllers on Accept, Decline, or Cancel. Enum fields render as a bounded inline single-choice radio list (with per-option controls, mouse selection, and one radio-group tab stop with arrow-key selection) instead of a dropdown overlay, so every option stays directly selectable. Answer values exist only in the response command; a valid zero-field confirmation accepts with empty content, while a malformed payload has no Accept action. A tool call that exchanged an elicitation is never retried automatically: if the server call fails after a confirmation exchange, whether in the first attempt or the reconnect retry, the error is surfaced as not retried with the bounded, credential-sanitized underlying cause and runtime type (so timeout, protocol, transport, and auth failures stay distinguishable) without a server error `data` payload or submitted answer values, and a non-idempotent action such as sending an email is not replayed without a new explicit request. On Streamable HTTP, the managed HTTP client also converts the library's internal post-elicitation retry triggers (`errorNetwork` from a response stream that ends without an answer, and `errorHeaderMismatch`) into a non-retried failure, so a confirmed call is not reissued by the transport either. Ordinary tool calls keep the existing one-time reconnect retry.

## Storage location

The Device (user-scope) connector document is `<SANAD_HOME>/mcp_config.json`.

A Workspace connector document is `<SANAD_HOME>/workspaces/<workspace-id>/mcp_config.json`,
beside the workspace `settings.json`. Both live under the resolved Agent Home with
owner-only permissions and are written only through the Sanad Home boundary, so
no configuration, connector metadata, token, or secret is written inside a user
workspace folder or a repository file.

The workspace id is the registered workspace UUID, so the documents follow a
workspace whose folder moves. Those settings folders share the Home's
`workspaces/` directory with managed remote workspace folders: they are named by
UUID, they are not workspaces, and a managed-remote browse that reaches that
directory must not treat them as one.

An older Agent wrote the same two documents inside the project folder
(`<workspace>/.sanad/`). On upgrade, the daemon imports them once per workspace —
at startup for every registered workspace and again on the first read of a
workspace registered later — followed by a marker inside the Home copy. The
previous folder is never written, moved, or deleted, and the existing Agent
Home copy always wins a conflicting pair. An unreadable or unparseable previous
document is ignored with one bounded log line that names no path and no content.

## Connector catalog

The connector catalog is how a user connects a service without typing a URL. It is reviewed data,
not a service: entries are JSON files under `agent/connector_catalog/`, and **presence in that
directory is the approval signal**. There is no remote registration endpoint, no signed feed, and no
runtime download, so adding a connector is a review of a data file. A compiled daemon has no
repository beside it, so `agent/tool/generate_connector_catalog.dart` embeds the authored documents
into `lib/capabilities/mcp/catalog/generated_connector_catalog.dart`; the generator runs the
daemon's own parser, so an invalid entry fails the build instead of shipping, and `--check` keeps the
generated file in step with the directory.

Every document is validated again when the daemon loads it, because approval is a review, not a
signature. The entry fields are exactly:

- `schema_version` — the entry schema version, currently `1`,
- `id`, `name`, `description`, `category` — identity and the closed category set
  (`mail_calendar`, `documentation`, `chat`, `project_management`, `developer_tools`,
  `observability`, `data`); a category names what a connector contributes, never its transport or
  vendor, and the Client keeps it as entry metadata rather than a UI grouping,
- `rank` — optional reviewed ordering hint: an integer from 1 to 999, lower renders first; an entry
  that omits it renders after ranked entries, and any other value is rejected as `invalid_rank`, so
  the field can never become a second implicit ordering rule,
- `transport` — `{kind: streamable_http|sse, url}` or `{kind: stdio, command_id}`,
- `authorization` — `{kind: none|oauth_dynamic_registration|oauth_user_client, setup_note?,
  redirect?, requires_client_secret?, resource_indicator?, offline_access?, registration?}`,
- `scopes` — required scopes as non-secret metadata,
- `tools` — the optional default tool selection (`include`/`exclude` patterns),
- `post_connect` — advisory text shown after connecting,
- `source` — the `https` documentation URL the endpoint claim came from.

`authorization.requires_client_secret` is a **requirement, never a value**: a boolean that says the
user must also supply the secret the provider issued beside the client ID, because the provider has no
dynamic registration and no public-client mode. Only an `oauth_user_client` entry may declare it, a
non-boolean is rejected as `invalid_authorization`, and the row projects `requires_client_secret: true`
so the surface can ask. The projection also carries `client_secret_configured`: a presence fact, never a
value or a reference, because revoking a connector deletes its client secret while keeping its client
ID, and the surface must know to ask again rather than send a connect the daemon will refuse.
`authorization.resource_indicator` is the matching opt-in for RFC 8707 resource
indicators: a reviewed entry that needs the indicator may declare it when its authorization server
publishes no advertisement of its own. `authorization.offline_access` is the third flag: a reviewed
entry whose provider issues a refresh token only for an offline grant declares it, the daemon adds
`access_type=offline` to that entry's authorization request alone, and a non-boolean is rejected the
same way.

`authorization.registration` is an optional reviewed declaration available only to an
`oauth_dynamic_registration` entry: `{client_name?, token_endpoint_auth_method?}`. It lets the
reviewed data — never a hostname check in code — name the exact client name a provider's
registration allowlist accepts and/or the token endpoint authentication method the provider
demands. `client_name` is bounded text (at most 64 characters, with no control, bidi, tag, or
invisible formatting characters), and `token_endpoint_auth_method` is one of `none`,
`client_secret_post`, or `client_secret_basic`. An
empty block, an unknown key, a value outside that closed set, or a block on a non-dynamic entry is
rejected as `invalid_registration`. The catalog row projects the declaration as
`authorization.registration`, and no secret or credential reference can ride in it.

What a catalog entry may never contain, and what validation rejects:

- install, setup, or bootstrap steps, repository clones, package names, and any executable text;
- a raw `command`, `args`, `env`, or `headers` field — a local transport names a `command_id` that
  the daemon itself pre-declares, so a catalog edit can never introduce executable authority (no
  local command is pre-declared today);
- secret material: secret-named fields, credential-shaped values, credential references, and a
  transport URL carrying user information;
- unknown keys at any level, unknown category/transport/authorization values, non-`https` endpoints,
  malformed ids, and oversized documents.

One invalid document never fails the catalog. It is skipped with one bounded diagnostic line that
names the rejected rule and no content, and the rest of the catalog still loads. A document whose
`schema_version` is newer than the build understands is skipped the same way, so a future catalog
stays forward-compatible with an older daemon; a duplicate `id` is likewise skipped.

Connecting an entry produces **one ordinary connector configuration** named by the entry `id`, in the
scope the client asked for (`global` or `workspace`), written through `SanadSettingsStore` — the same
settings owner runtime discovery reads — under the Agent Home, exactly like a hand-configured server.
There is no second configuration model and no catalog-specific storage. An entry with
`oauth_dynamic_registration` or `oauth_user_client` starts the existing OAuth flow; the client
completes it through the existing `complete_mcp_oauth`, and a `oauth_user_client` entry requires a
client ID the user created (and stores its secret, when the provider issues one, in the Agent vault).

Two protocol commands expose that:

- `list_connector_catalog` answers `connector_catalog_list` with one row per entry and its connection
  state (`not_connected`, `connected`, `disabled`, or `authorization_required`). A row carries catalog
  metadata and the effective tool selection only — never a configuration, a token, or a secret
  reference.
- `connect_connector` answers `connector_connected` with either the saved configuration snapshot (a
  no-auth entry) or the started authorization flow plus the ordinary configuration the client returns
  to `complete_mcp_oauth`.

Both join the managed cloud admission set, so a cloud-origin connect passes the same reviewed save
preview ticket as `save_mcp_server`.

## Authorization identity, scopes, and revocation

Three authorization paths exist, and their order is fixed:

1. **A client already stored on the connector configuration.** A user who entered a client once never
   enters it again: reauthorizing, or reconnecting after a failure or a revocation, reuses the stored
   client ID and reads its secret back from the Agent vault.
2. **Dynamic client registration, when the provider advertises it.** `registration_endpoint` in the
   authorization-server metadata is the advertisement; the daemon registers itself and no user action
   is needed, so it outranks a supplied client even when one was passed.
3. **A client the user supplies.** The daemon accepts a public application ID and an optional secret,
   validates both before any network call, and stores the secret in the Agent vault under the `mcp:`
   namespace behind an opaque `mcp-secret://` reference. The client ID, the endpoints, the token
   expiry, and the granted scopes are non-secret and live in the connector configuration.

If none applies the connect fails with `connector_registration_unavailable`; it never falls back to an
anonymous flow or to a committed shared secret. `connector_client_required` answers a
`oauth_user_client` entry that has neither a stored client nor a supplied one,
`connector_client_secret_required` answers an entry that declares
`requires_client_secret` while neither a supplied nor a stored secret exists, and
`connector_client_invalid` answers a value that cannot be a client identity. Both identity checks run
before any network call, and a rejected value is never repeated in the failure, because a user can
paste a secret into either field.

**Discovery.** The daemon reads OAuth metadata in one fixed, provider-neutral order. It requests
the RFC 9728 protected-resource document at the path-suffixed well-known location of the exact MCP
endpoint first (`https://drivemcp.googleapis.com/.well-known/oauth-protected-resource/mcp/v1` for
Google Drive, whose hosted endpoint publishes nothing at the root), then the root location of the
same host as a fallback for a server that serves one document for every resource, and only when
neither answers does it send one bounded unauthenticated `initialize` to the endpoint and follow the
`resource_metadata` URL a 401 `WWW-Authenticate` challenge advertises. That fallback is the only path a
provider that publishes nothing at either well-known location can use; Linear, the seeded example,
publishes its path-suffixed document and also advertises that same document in its challenge, so both
routes read one document there while the challenge route stays the general case. The authorization-server
document is then requested from the first `authorization_servers` entry with the RFC 8414 well-known
suffix inserted at the host, and from the resource host root when the protected-resource document names
no server. A protected-resource document whose `resource` names another identifier is refused rather than
used, so an impersonating document cannot redirect a sign-in. Nothing in that order is keyed on a
hostname; a provider is reachable when it publishes a document, not because it was named in code.
A discovered address - protected-resource metadata, authorization-server issuer metadata, the authorization endpoint, the
token endpoint, or a registration endpoint - is used only when it is HTTPS, or plaintext HTTP on
the loopback interface (`127.0.0.1` or `localhost`) or on the host of a connector the user typed
as plaintext HTTP; an HTTPS connector never falls back to HTTP, and an untrusted address is
refused in the bounded `metadata_unavailable` state, whose one sentence names only scheme, host,
and port, before a credential is sent. Addresses the user typed as OAuth endpoints keep their own
scheme on any host (decision card 258), and a saved refresh-token URL keeps working. No OAuth
request follows a redirect: a 3xx answer is a failure, so a provider cannot move a credential to
an address this rule never checked.

**Registration method and confidential clients.** An `oauth_dynamic_registration` entry registers
with a token endpoint authentication method taken from the authorization server's
`token_endpoint_auth_methods_supported` metadata. The daemon prefers `none` when the server lists
it, otherwise `client_secret_post`, then `client_secret_basic`; when the metadata omits the field,
RFC 8414's default `client_secret_basic` applies. A reviewed entry declaration
(`authorization.registration`) overrides the method and the registration `client_name` (`Sanad
Agent` by default), so a provider that allowlists an exact client name or requires a confidential
method is handled by catalog data alone. The chosen method travels in the registration request.
When the server advertises no method this daemon can register, discovery fails in the bounded
`metadata_unavailable` state instead of sending an unusable request.

When registration returns a `client_secret`, the daemon keeps it in the Agent vault behind
`oauth.clientSecretRef` and records the non-secret chosen method in
`oauth.tokenEndpointAuthMethod`. The token exchange and every refresh send the secret according
to that method: in the form body as `client_id` and `client_secret` for `client_secret_post`, or in
one HTTP Basic `Authorization` header with RFC 6749 form-encoded client id and secret for
`client_secret_basic` (that request omits both from the body). A `none` client sends only
`client_id` in the body and never a secret. The secret is never logged and never enters a
snapshot, an export, an advanced document, or a failure message. Revocation deletes it with the
other OAuth credentials while keeping the client ID and recorded method.

**Offline access.** A provider that issues a refresh token only for an offline grant declares the
`authorization.offline_access` capability in its catalog entry, and the daemon adds
`access_type=offline` to that entry's authorization request. The capability is an entry declaration,
never a provider list in code: an entry that does not declare it sends exactly the request it sent
before, and RFC 6749 requires an authorization server to ignore a request parameter it does not
recognize. The refresh token that comes back is stored in the Agent vault behind
`oauth.refreshTokenRef`, and the runtime manager renews with it when the recorded expiry has passed,
writing the rotated pair back so the next connection presents the new access token.

A reconnect is a new authorization request, not a refresh, and a provider that already has the app's
consent may answer it without a refresh token. That case keeps the token already stored: the completion
mutation writes only the credentials the provider returned, so an absent `refresh_token` never clears
the reference the connector already had. A reconnect that has no stored refresh token to fall back on
(sign-in after a revocation, or a connector that never received one) ends with an access token and no
renewal, which is exactly the repeated-sign-in case Google documents, and Google's own remedy for it is
`prompt=consent` on that one request; the daemon does not send `prompt=consent` today, so a first
consent that returns no refresh token is reported to the user as a connected connector with no renewal
rather than silently repaired.

**Resource indicators.** The daemon sends the RFC 8707 `resource` parameter only when the authorization
server advertises the resource model — its metadata publishes a `resource` identifier, or it declares
`resource_indicators_supported: true` — or when the entry sets `authorization.resource_indicator: true`.
One decision is made at discovery and reused for the authorization request and the token exchange, and
the result is stored as non-secret `oauth.resourceIndicatorsSupported` so a refresh repeats the same
choice. A provider that advertises nothing is never handed an unknown token parameter; a provider that
advertises the resource model keeps the audience binding.

**Pinned redirects.** A provider that matches its redirect exactly declares the one address it accepts
in its catalog entry, as `authorization.redirect: {host, port}`. Both loopback literals are accepted —
`127.0.0.1` and `localhost` — because some providers treat them as distinct exact strings; the
listener still binds loopback on the declared port instead of an OS-assigned one, and the redirect
URI is composed from the declared host literal verbatim (so Asana's
`http://localhost:27890/callback` stays `localhost` end to end). The catalog row reports
`authorization.redirect.uri` (for example `http://127.0.0.1:27418/callback` or
`http://localhost:27890/callback`), so the surface shows the exact value a user registers with the
provider **before** signing in, and states that the browser must run on the same machine as the
daemon. A port this machine cannot open is reported as `connector_redirect_mismatch`, whose message
names the exact expected address; the flow writes nothing. Only an `http` or `https` authorization
address is handed to the platform browser: any other scheme stays on screen for the user to read and
copy instead of being opened.

**Scopes.** The non-secret `scope` parameter of an authorization request is selected in one fixed
order:

1. A catalog entry that pins `scopes` asks for exactly those values; the declaration always wins.
2. An entry that pins none derives the request from the RFC 9728 protected-resource document's
   `scopes_supported` list, which describes the resource's own permissions. The list is bounded: at
   most 64 tokens, each a safe token of at most 64 characters, and the space-joined request at most
   2048 characters; duplicates are dropped and whitespace is trimmed. A malformed, mixed-type,
   control-character, or oversized list is rejected as a whole and the request behaves as if no
   scopes were advertised, never with a partial or fabricated scope string.
3. When no scopes are advertised, the request sends no `scope` parameter, preserving the previous
   provider-neutral behavior. The RFC 8414 authorization-server `scopes_supported` list is
   server-wide and is not requested as if it were the resource's permission set.

The daemon projects the selected list as `requested_scopes` on the flow snapshot. The display source
is what the provider reports granting (the token response `scope`), stored as `oauth.grantedScopes`
and projected as `granted_scopes` on the catalog row. When a provider reports nothing, the surface
falls back to the declared `scopes` and labels them as requested rather than granted; with neither,
it shows no scope block at all. Atlassian is the motivating example: its protected-resource document
advertises classic resource scopes (`read:jira-work`, `write:jira-work`, `read:me`, and others)
while an omitted `scope` lets the provider grant its `*:agent-interface` default set, which the
hosted Jira MCP tools reject with `401 Unauthorized; scope does not match`.

**Bounded failures.** An authorization ends in one of a closed set of codes, and the Client maps each
to localized copy instead of rendering daemon text: `registration_unavailable`, `redirect_mismatch`,
`scope_denied`, `flow_expired`, `authorization_revoked` (a refresh answered `invalid_grant`),
`invalid_client`, `callback_invalid`, `token_exchange_failed`, and `metadata_unavailable`. The connect
command answers the matching `connector_*` code. A flow snapshot carries `flow_id`, `status`,
`redirect_uri`, `client_path` (`configured`, `dynamic_registration`, or `user_supplied`), the requested
and granted scopes, and the bounded error — never a token, a verifier, or a client secret. The
callback's `state` is checked before its `error` parameter is interpreted: an answer carrying a
foreign state is `callback_invalid`, never this flow's `scope_denied`.

**Revocation.** `revoke_connector_authorization` answers `connector_authorization_revoked`. It deletes
every OAuth credential the connector held from the Agent vault, detaches the references from the
configuration, clears the recorded scopes and token expiry, and drops the connector's live session and
cached tools so they leave the model-facing catalog on the same change. Invalidation is per
connector: the turn catalog and the workspace MCP coordinator share one runtime manager, and
revocation or deletion forgets only the affected connector's cached offering, and its session
under every configuration, so every other
connected connector's tools stay served in new sessions without a daemon restart. A pooled
connection that fails to list its tools is closed and retried once before its connector is omitted,
and a failed connector's omission is cached for that connector alone. The cached offering is keyed
by connector name and effective configuration, never by workspace: every workspace that resolves
the same configuration is served from one answer, a different configuration is a separate entry,
connectors that miss are listed concurrently with their specs assembled in configured order, and
concurrent misses for one configuration share a single request. A listing that is running when its
connector is revoked, deleted, or fenced writes neither tools nor a failure back and is not retried,
so it cannot revive a removed session or its child process. The listing closes no live
connection, because the pool is shared by connector name across workspaces: a connector disabled
in one workspace is refused at execution, and the save that disables or removes it
releases its session only when no scope that can use it still resolves it enabled: not the
device-level document a conversation without a workspace resolves, and no registered
workspace, while a
changed configuration fences the running listing and leaves the session for the next
connect to replace. Once the daemon is ready, the same manager
warms the listing for the default scope and each registered workspace in the background, one
scope at a time; one pass attempts each connector configuration once, failed ones included, it
opens only enabled connectors, starts no sign-in, shows no card, records only
successful answers so a startup failure cannot suppress the first turn's retry, and stays silent
on failure. The connector configuration
stays: its client ID, endpoints, enablement, disabled tools, and tool selection survive, so the entry
reads `authorization_required` and the user signs in again instead of recreating it. The client secret
is deleted with the other credentials while the client ID stays, so an entry that declares
`requires_client_secret` reports `client_secret_configured: false` and its next connect asks for the
secret again; a connect that supplies none is refused as `connector_client_secret_required`. A
disconnected or revoked OAuth connector whose access/refresh references are cleared exposes no
deferred or cached tools to the catalog, and a direct connect refuses before any transport or network
call with `OAuth authorization is required for MCP server '<name>'.`, while the non-secret
configuration (client ID, endpoints, enablement, tool selection, disabled tools) remains intact for a
later sign-in. The command
accepts `global` or `workspace` scope like `connect_connector`, passes the same reviewed cloud
admission, and answers `connector_authorization_missing` when there is nothing stored to clear.

If the custom-server form cannot start OAuth, it shows a localized message in the inspection panel
without the endpoint or provider details. A new authorization attempt clears the previous result.
In the Arabic interface the form's machine-text fields (command, arguments, environment names and
values, remote URL and header names and values) always write left to right, while their labels,
hints, and icons and the name and description fields keep the automatic direction.

A client draft carries no vault reference. Save and Test refuse one - `bearerTokenRef`,
OAuth access/refresh/client-secret references, or a secret argument, environment
value, or header - on an existing name and on a new one, so a raw client cannot
attach or retain a vault entry it does not own; new secrets travel only as
mutation values.

Stored credentials and omitted OAuth fields are inherited from the stored entry
only while the connector identity is unchanged: resource address, stated token
address, transport, kind of sign-in, and the executed program must match. The
program is the command plus the **whole argument list** for known launchers
and interpreters (for example `npx`, `uvx`, `bunx`, `pnpm`, `node`, Python,
`docker`, and shells). Any argument change, including a package version,
requires entering stored argument secrets again; a description-only edit
keeps them. For a direct executable, ordinary argument edits do not change
program identity. An omitted token address is inherited; a stated address is compared
using the parsed value, including legacy aliases. Explicitly clearing a stored
address detaches the credentials. A changed identity keeps the draft's own
settings and completion metadata - a newly discovered token address, scopes,
expiry, and the fresh secret written by the completion - but never the stored
references or grant state the draft omitted; references no other document names
are cleaned after the write. The stored client identity and endpoints therefore
survive an ordinary partial save and do not follow a different connector. A
stored HTTPS connector is refused when the draft says HTTP.

Stored secret arguments keep their reference across an ordinary edit under the
same identity binding. The redacted `<secret>` placeholder follows its flag,
not its position: the n-th occurrence of a flag keeps the n-th stored secret of
that flag when the draft still holds the placeholder there, so ordinary
arguments added, removed, or reordered before it change only the index.
`--flag <secret>` and `--flag=<secret>` are the same flag for this matching
in either direction, duplicates keep their order across mixed forms, and
the inline stored form keeps its reference at the token itself, resolved
back to `--flag=<value>` only when the command runs. Each stored reference
has exactly one owner — its inline flag, the bare flag before it, or its
position — so an inline secret never rebinds to a preceding bare flag or to
a positional argument when the flag name is edited away. A secret argument with
no flag keeps its reference only at an unchanged index. A removed flag, a
newly typed value in either form, or an empty value drops the old reference,
and a save cleans it once no document names it; a newly
typed `--flag=value` under a recognized credential flag is vaulted by the
same owner-respecting function that redacts `--flag value` on read. A
recognized credential flag is not consumed as the previous flag's value, and
that function now runs before the first write of a save, so a recognised
secret value never reaches the file, a temporary file, or a copy of it
(flags the daemon does not recognize stay as typed; marking an arbitrary
argument secret is a separate feature). One redaction hides recognised
values everywhere they could leave: Advanced JSON preview answers carry
only placeholders in `config.args` and `diff` while the commit re-parses
the input itself, export strips the `secretArgs` metadata and redacts
values, launch failures become bounded messages before any retry, log, or
answer, and the error sanitizer hides space-separated and inline flag
values alike. A placeholder with no stored secret is never saved or sent as a
value: Save and Test refuse it asking for the value again, naming the flag
only in its known form without an `=` value and otherwise the argument
index, and never echoing a value. The same refusal covers every stored
secret when the program changes: naming another program (a different
command, or for a launcher or interpreter a different argument list) makes
Save and Test refuse a stored secret environment value or secret argument
for which the draft enters no new value and removes no field, naming the
environment key, flag, or argument index and writing nothing; entering a
new value saves that program with the new secret, removing the field
outright (for an environment row, its explicit removal mutation) lets the
change proceed without it, and an ordinary edit of the same program
(name, description, or an ordinary option) keeps the stored secrets as
before. An empty plain environment value is no replacement, and a flag
token shifted into a cleared argument slot is never taken as its value.
A stored argument secret is matched to the draft by its owning flag's
name and occurrence, never by index: removing or moving another argument
after the program change still refuses while the flag stands without a
value, and removing the flag removes its secret. An explicit inline
`--flag=<value>` is a replacement even when the value begins with `-`
(also when a bare flag is converted in place); a separate dash-leading
token still refuses, under the bounded `secret_flag_value_required` code
whose localized copy asks for the `--flag=<value>` form without echoing
the token. A draft that switches the connector to a remote transport
carries none of the local-only fields, so Test and Save of the remote
form never ask for a hidden local secret and the secret is not carried
over.
The client empties the stored-secret fields when the program changes (the
command, or a launcher's arguments), keeps a cleared argument's slot so
later arguments do not shift into it, restores the marks when the program
is put back, and leaves remote header secrets untouched, so the form
asks for the value instead of still reading as configured. The refusal carries the bounded code
`secret_argument_required`, which the client renders as its own localized
"enter the secret value again" copy on Save and Test instead of the raw
daemon message. Stale `secretArgs` keys outside the argument list are
ignored rather than failing the bind.

A saved sign-in is attached only to the address it was given for. The OAuth
completion records the exact resource URI approved by the flow with the grant
(`oauth.resourceUrl`), and the runtime compares it with the configured server
address before it attaches the access token or renews it: scheme, host, port,
path, and query all count, because MCP Authorization 2025-11-25 and RFC 8707
identify the resource rather than the issuer. A missing, invalid, or different
record is treated as not signed in - for a document edited by hand, the CLI, and
the form alike - and the daemon neither backfills an address from other fields
nor purges the stored grant; the user signs in again. A save inherits the record
and its references only across an unchanged identity, and a draft cannot submit
it: the value is daemon-owned, stripped from every draft, and written by the
completion alone. Completion also uses the flow's token endpoint and grant
metadata, never an overriding alias from the submitted draft.

**Unreferenced secret cleanup.** A save that replaces, removes, or resets a connector credential
deletes only the stored entry's own old references. The entry is the one whose trimmed name
matches the edited connector case-insensitively. Before the mutation the daemon captures the
`mcp-secret://` references of that entry in the edited scope; after a successful write it
subtracts every reference the resulting Home connector documents still name - the user connector
document and each Agent Home workspace connector document
(`<workspaces>/<id>/mcp_config.json`) - and removes only the remainder. It never enumerates the
vault, so a reference no document names but that this mutation did not replace is left alone; a
reference another document still names is never deleted, and a shared old reference is never
overwritten in place (refresh rotation keeps its in-place update). Workspace documents are listed
one level below `workspaces/` and read individually under document-count, per-document, and total
byte bounds; managed workspace trees are never scanned recursively and their files are not
opened or chmodded. Documents are read exactly as stored, without a read-time migration and
without a migration-marker veto: a legacy Home document still names its references, so its
secrets stay. A legacy document inside a project folder is not read; a reference copied by hand
between two such projects is not protected, and that connector then asks to sign in again. Cleanup is best effort and fail-closed: a malformed/oversized/unreadable document, a Home
boundary error, or an unavailable/opening Agent vault deletes nothing, and logs carry only a
count or bounded reason, never a secret value or reference. Mutations serialize with cleanup so
one save cannot prune a reference another concurrent save just wrote.

**Shipped catalog inventory.** The shipped catalog contains 67 reviewed entries: all 64 usable
entries of the curated Hermes connector set (Linear, DeepWiki, and Figma are shared with the earlier
seeded entries) plus the existing Gmail, Google Drive, and Azure DevOps entries. Two Hermes entries
are intentionally excluded: `n8n-official` needs a per-install server URL input the catalog schema
cannot express, and `unreal-engine` uses a local loopback HTTP transport the catalog rejects. Every
entry declares a reviewed `rank` (1–67) that encodes the curated popularity order; ranks 1–5 are
Notion, Linear, Atlassian (Jira), Figma, and Todoist.

| Rank | Entry | Category | Authorization | Endpoint / redirect |
| --- | --- | --- | --- | --- |
| 1 | Notion (`notion`) | documentation | dynamic registration | `https://mcp.notion.com/mcp` |
| 2 | Linear (`linear`) | project_management | dynamic registration | `https://mcp.linear.app/mcp` |
| 3 | Atlassian (`atlassian`) | project_management | dynamic registration | `https://mcp.atlassian.com/v1/mcp/authv2` |
| 4 | Figma (`figma`) | documentation | dynamic registration (reviewed client identity) | `https://mcp.figma.com/mcp` |
| 5 | Todoist (`todoist`) | project_management | dynamic registration | `https://ai.todoist.net/mcp` |
| 6 | Gmail (`gmail`) | mail_calendar | user-supplied client with secret, offline access | `https://gmailmcp.googleapis.com/mcp/v1`, `http://127.0.0.1:27420/callback` |
| 7 | Google Drive (`googledrive`) | documentation | user-supplied client with secret, offline access | `https://drivemcp.googleapis.com/mcp/v1`, `http://127.0.0.1:27419/callback` |
| 8 | Dropbox (`dropbox`) | documentation | dynamic registration | `https://mcp.dropbox.com/mcp` |
| 9 | Miro (`miro`) | documentation | dynamic registration | `https://mcp.miro.com/` |
| 10 | Canva (`canva`) | documentation | dynamic registration | `https://mcp.canva.com/mcp` |
| 11 | Airtable (`airtable`) | data | dynamic registration | `https://mcp.airtable.com/mcp` |
| 12 | ClickUp (`clickup`) | project_management | dynamic registration | `https://mcp.clickup.com/mcp` |
| 13 | monday.com (`monday`) | project_management | dynamic registration | `https://mcp.monday.com/mcp` |
| 14 | Craft (`craft`) | documentation | dynamic registration | `https://mcp.craft.do/my/mcp` |
| 15 | Intercom (`intercom`) | chat | dynamic registration | `https://mcp.intercom.com/mcp` |
| 16 | Calendly (`calendly`) | mail_calendar | dynamic registration | `https://mcp.calendly.com` |
| 17 | Fireflies (`fireflies`) | mail_calendar | dynamic registration | `https://api.fireflies.ai/mcp` |
| 18 | Stripe (`stripe`) | data | dynamic registration | `https://mcp.stripe.com` |
| 19 | Supabase (`supabase`) | data | dynamic registration | `https://mcp.supabase.com/mcp` |
| 20 | Vercel (`vercel`) | developer_tools | dynamic registration | `https://mcp.vercel.com` |
| 21 | Netlify (`netlify`) | developer_tools | dynamic registration | `https://netlify-mcp.netlify.app/mcp` |
| 22 | Cloudflare (`cloudflare`) | developer_tools | dynamic registration | `https://mcp.cloudflare.com/mcp?codemode=false` |
| 23 | Sentry (`sentry`) | observability | dynamic registration | `https://mcp.sentry.dev/mcp` |
| 24 | Datadog (`datadog`) | observability | dynamic registration | `https://mcp.datadoghq.com/api/unstable/mcp-server/mcp` |
| 25 | Grafana Cloud (`grafana`) | observability | dynamic registration | `https://mcp.grafana.com/mcp` |
| 26 | Better Stack (`betterstack`) | observability | dynamic registration | `https://mcp.betterstack.com` |
| 27 | Globalping (`globalping`) | observability | dynamic registration | `https://mcp.globalping.dev/mcp` |
| 28 | GitLab (`gitlab`) | developer_tools | dynamic registration | `https://gitlab.com/api/v4/mcp` |
| 29 | Postman (`postman`) | developer_tools | dynamic registration | `https://mcp.postman.com/minimal` |
| 30 | Buildkite (`buildkite`) | developer_tools | dynamic registration | `https://mcp.buildkite.com/mcp` |
| 31 | CircleCI (`circleci`) | developer_tools | dynamic registration | `https://mcp.circleci.com/v1/mcp` |
| 32 | Semgrep (`semgrep`) | developer_tools | dynamic registration | `https://mcp.semgrep.ai/mcp` |
| 33 | Railway (`railway`) | developer_tools | dynamic registration | `https://mcp.railway.com` |
| 34 | Neon (`neon`) | data | dynamic registration | `https://mcp.neon.tech/mcp` |
| 35 | Prisma Postgres (`prisma-postgres`) | data | dynamic registration | `https://mcp.prisma.io/mcp` |
| 36 | MotherDuck (`motherduck`) | data | dynamic registration | `https://api.motherduck.com/mcp` |
| 37 | Cloudinary (`cloudinary`) | data | dynamic registration | `https://asset-management.mcp.cloudinary.com/mcp` |
| 38 | Algolia (`algolia`) | data | dynamic registration | `https://mcp.algolia.com/mcp` |
| 39 | Amplitude (`amplitude`) | data | dynamic registration | `https://mcp.amplitude.com/mcp` |
| 40 | Mixpanel (`mixpanel`) | data | dynamic registration | `https://mcp.mixpanel.com/mcp` |
| 41 | Klaviyo (`klaviyo`) | data | dynamic registration | `https://mcp.klaviyo.com/mcp?core-tools-only=true&disable-tools-with-user-generated-content=true` |
| 42 | Close (`close`) | data | dynamic registration | `https://mcp.close.com/mcp` |
| 43 | Attio (`attio`) | data | dynamic registration | `https://mcp.attio.com/mcp` |
| 44 | Plaid (`plaid`) | data | dynamic registration | `https://api.dashboard.plaid.com/mcp/` |
| 45 | PayPal (`paypal`) | data | dynamic registration | `https://mcp.paypal.com/sse` |
| 46 | Square (`square`) | data | dynamic registration | `https://mcp.squareup.com/sse` |
| 47 | Asana (`asana`) | project_management | user-supplied client with secret | `https://mcp.asana.com/v2/mcp`, `http://localhost:27890/callback` |
| 48 | Twelve Data (`twelve-data`) | data | dynamic registration | `https://mcp.twelvedata.com/mcp` |
| 49 | Hugging Face (`hugging-face`) | data | dynamic registration | `https://huggingface.co/mcp` |
| 50 | Gamma (`gamma`) | documentation | dynamic registration | `https://mcp.gamma.app/mcp` |
| 51 | Webflow (`webflow`) | documentation | dynamic registration | `https://mcp.webflow.com/mcp` |
| 52 | WordPress.com (`wordpress-com`) | documentation | dynamic registration | `https://public-api.wordpress.com/wpcom/v2/mcp/v1` |
| 53 | Azure DevOps (`azure-devops`) | developer_tools | user-supplied client | `https://mcp.dev.azure.com/`, `http://127.0.0.1:27418/callback` |
| 54 | DeepWiki (`deepwiki`) | documentation | none | `https://mcp.deepwiki.com/mcp` |
| 55 | Context7 (`context7`) | documentation | none | `https://mcp.context7.com/mcp` |
| 56 | Microsoft Learn (`microsoft-learn`) | documentation | none | `https://learn.microsoft.com/api/mcp` |
| 57 | AWS Knowledge (`aws-knowledge`) | documentation | none | `https://knowledge-mcp.global.api.aws` |
| 58 | Twilio Docs (`twilio-docs`) | documentation | none | `https://mcp.twilio.com/docs` |
| 59 | Wolfram\|Alpha (`wolfram`) | data | none | `https://agenttools.wolfram.com/mcp` |
| 60 | AllTrails (`alltrails`) | data | none | `https://www.alltrails.com/mcp` |
| 61 | Kiwi.com (`kiwi`) | data | none | `https://mcp.kiwi.com` |
| 62 | trivago (`trivago`) | data | none | `https://mcp.trivago.com/mcp` |
| 63 | Strava (`strava`) | data | dynamic registration | `https://mcp.strava.com/mcp` |
| 64 | Robinhood (`robinhood`) | data | dynamic registration | `https://agent.robinhood.com/mcp/trading` |
| 65 | RentAHuman (`rentahuman`) | data | dynamic registration | `https://rentahuman.ai/api/mcp` |
| 66 | Indeed (`indeed`) | data | dynamic registration | `https://mcp.indeed.com/claude/mcp` |
| 67 | Comfy Cloud (`comfy-cloud`) | data | dynamic registration | `https://cloud.comfy.org/mcp` |

**Porting residuals.** The catalog keeps each Hermes manifest's connection facts but deliberately drops or defers advisory data its schema does not model:

- `suggest` keyword and host hints (62 manifests) are dropped; they only drive Hermes composer pills and have no Sanad catalog field.
- `connector_slug` aliases (11 manifests differ from their `name`, such as `atlassian`/`jira` and `prisma-postgres`/`prisma`) are not modeled; the Sanad id is the kebab-cased manifest name and no alias lookup exists.
- API-key and bearer-header alternatives (for example Cloudflare's headless bearer note) are not catalog shapes: the catalog has no API-key authorization kind and forbids `headers` and secret material, so a user who needs manual bearer or header auth configures a custom server through the MCP management surface.
- Better Stack (`betterstack`) keeps all nine manifest `default_excluded` entries verbatim, pairing snake_case wire names with display-label literals (`search_documentation` / `Search documentation`, `execute_query` / `Execute query`, `create_cloud_connection` / `Create cloud connection`) and `*team_member*` / `*team member*` globs; unmatched patterns no-op harmlessly under Sanad's glob selection.
- PayPal (`paypal`) and Square (`square`) declare `transport.kind: sse` for their `/sse` endpoints: both providers publish `/sse` as SSE and `/http` as Streamable HTTP, so the Hermes manifest `transport.type: http` mapping was corrected to match the endpoint. No other ported entry pairs a `/sse` URL with `transport.kind: streamable_http`.

**Provider setup a user follows.** For an entry that needs a client they create — Azure DevOps through
Microsoft Entra ID, Asana, Google Drive, and Gmail — the steps are: open the provider's app
registration, create a client for an AI agent, register the exact redirect address the card shows
(`http://127.0.0.1:27418/callback` for Azure DevOps,
`http://localhost:27890/callback` for Asana, `http://127.0.0.1:27419/callback` for Google Drive,
`http://127.0.0.1:27420/callback` for Gmail, one fixed port per provider so two sign-ins never
contend for one listener), keep the sign-in browser on the machine that runs the daemon, then paste
the application (client) ID. Asana requires the client secret as well as the ID and matches its
`localhost` redirect literally; Gmail asks for only the `gmail.readonly` and `gmail.send` scopes
those two checks need. A provider that issues a client secret accepts it as a daemon mutation
argument: an entry that declares `requires_client_secret` collects it after the ID, masked, and the
value goes straight to the Agent vault behind an `mcp-secret://` reference. It is never rendered
back, never written to a connector document, a snapshot, an export, an advanced-editor document, a
log line, or a failure message.

## Connector directory (Client)

The Connectors tab of the capabilities page is the product surface over those two commands. It is a
unified directory of reviewed catalog entries and hand-configured custom servers, and it owns no
connector truth of its own:

- **Unified list.** Rows combine `list_connector_catalog` with the installed configurations from
  `list_mcp_servers`: catalog entries and custom servers (installed names that are not catalog ids)
  appear in one flat list with a localized source badge. The list header carries **Add custom
  server** and **Manage custom servers** actions. Search filters by name, id, description, and remote
  URL; the state filters are All, Connected, Needs attention, and Not connected. Rows are ordered
  by the catalog `rank` first (lower rank before higher, ranked entries before unranked), then
  needs attention, connected, and not connected, then the daemon order. A disabled connector is
  installed but not connected, so it folds into Not connected; Needs attention is reserved for a
  local failure, a failed tool read, an authorization in flight, or daemon state
  `authorization_required`. The catalog category remains entry metadata rather than a UI grouping
  heading.
- **Compact rows.** Each row shows the name, source badge, description, daemon state, tools summary
  (tool count and enabled count once tools are read), an inline enable switch for installed entries,
  a primary Connect or Reconnect action when applicable, an overflow menu (Show tools, Sign out,
  Remove where allowed), and the bounded failure line with Retry when one exists.
  Tapping the row opens the detail dialog. The Client never infers a state from a local cache.
- **Detail dialog.** A dedicated scrollable dialog has Overview, Authorization, Settings, and Tools
  sections. The header shows the icon and name; Overview shows source, state, description, and
  primary/sign-in actions. Authorization
  shows the permissions the daemon reported, setup guidance, the exact redirect address, and
  reauthorization; a custom server states that it uses its own configured credentials instead of
  catalog authorization. Settings holds the enable switch, **Sign out** (which keeps the configuration),
  **Edit** for custom servers, and **Remove server** behind confirmation; it stays above Tools so
  those controls are reachable without scrolling past a long tool list. Tools embeds the tool panel
  with a search field, an `N tools · M enabled` summary, and a bounded, separately scrollable rows
  viewport so a large tool list never expands the dialog. Custom servers have no catalog sign-out;
  they keep tools, edit, and remove.
- **Scopes.** The dialog shows the permissions the daemon reported, labelled as granted when the
  provider confirmed them and as requested when it reported none, with no block when the entry
  declares no scopes. A scope name is a permission label, so nothing here is a credential.
- **Sign-in controls.** A connected entry that needs consent offers **Sign in again** (or
  **Reconnect** from a row), which runs the same `connect_connector` command for the same entry id —
  so it updates one configuration instead of creating a second — and asks for nothing, because the
  daemon already stores the client. **Sign out** asks for confirmation first, naming what is removed
  (the saved sign-in and its tools) and what stays (settings, tool choices, configuration), then
  sends `revoke_connector_authorization`. On success the detail dialog closes and the list reloads
  daemon truth, so the row reads `authorization_required` and the connector's tools are gone; on
  failure the user sees one bounded message and the daemon snapshot is reloaded rather than retried.
- **Connect.** Connecting sends `connect_connector` for the entry's id. A no-auth entry is connected
  by that command. An OAuth entry returns the started flow; the Client opens the daemon-provided
  authorization URL in the browser, polls the opaque flow id with a bounded wait, and completes
  through `complete_mcp_oauth` with the daemon-provided configuration, so an approval started in the
  browser lands back in the running Client and the row and detail refresh without a manual reload.
  The completion also carries the tool selection the daemon resolved beside that configuration,
  because the ordinary configuration model holds no selection: a completed entry keeps the tools it
  was allowed before consent instead of widening to every tool the server offers. A failed or
  refused start writes nothing and keeps the previous configuration, and Retry reuses the same entry
  id, so a retry updates one configuration instead of creating a second one. A `oauth_user_client`
  entry asks for the public application ID; an entry that also declares `requires_client_secret`
  asks for the secret after the ID, in a masked field, and cancelling either prompt sends no command,
  so no partial connector state and no half-collected identity exist. The secret prompt is driven by
  the entry requirement and by `client_secret_configured`, never by the connection state: a
  revocation deletes the secret and keeps the client ID, so the next connect asks for the secret
  again and the daemon reuses the stored client ID it retained.
- **No browser handler.** Opening the address can fail: no installed handler answers it, the platform
  launcher returns false, or it throws. The Client never aborts in that case, because a host without
  an `https` handler would otherwise be unable to connect anything. It keeps the pending daemon flow
  for its own timeout and shows the address in one prompt that offers a copy action, **Check again**
  — which re-reads the same flow id instead of sending a second `connect_connector` — and **Cancel
  sign-in**, which sends `cancel_mcp_oauth` so no pending flow outlives the prompt. Returning to the
  app re-reads the flow too, so an approval completed in an external browser resolves back into the
  running Client exactly as the polling path does. The address is shown on that surface only: it is
  never logged, never stored in a snapshot or entry state, and never placed in a failure message. The
  manual add-server flow applies the same rule before it launches: only an `http` or `https`
  authorization address is handed to the platform handler, and an answer with any other scheme is
  reported as unopenable instead of launched. A
  host that does have a handler keeps the unchanged launch-and-poll behaviour and sees no prompt.
- **Tool panel.** The detail dialog's Tools section lists the tools the server actually reports,
  each with a plain-language label beside its real name, its declared description, one switch, and
  an access hint. Its search field filters those tools locally and shows the visible and enabled
  counts. Disabling a tool adds its exact name to the configuration's `disabledTools`, so a connector
  keeps receiving tools it gains later. Enabling a tool the stored selection excludes pins an
  explicit `include` list of exactly the tools the user then sees enabled, because an include
  pattern can never be widened by a narrower exclude.
- **Access hint.** The daemon catalog carries no per-tool classification and the MCP client model
  drops tool annotations, so the panel derives a read/write hint from the tool name's leading verb
  and treats every unrecognized verb as a write. The hint is presentation only: it never decides
  whether a tool may run, and execution policy stays with the daemon.
- **Bounded failure.** An unreachable server shows one localized failure line with Retry and keeps
  the previously listed tools and their enable state; the switches stay disabled until a read
  succeeds again, so an unverifiable server cannot change what the user believes is enabled. Daemon
  error text is mapped to localized copy and never rendered verbatim.
- **Icons resolve locally.** A connector mark is a bundled colored brand asset (SVG or PNG) keyed
  by the real catalog entry id; a declared icon name from a fixed allowlist and the entry's first
  letter stay as fallbacks for an unknown or true custom server. No favicon or remote image is ever
  requested for a connector at runtime, because an endpoint can name a private host. A mark is
  painted on a tile chosen from its own colors: the theme surface when it reads there, otherwise
  the near-white `#F7F7F7` plate for dark or saturated marks, or the neutral `#252525` for light
  ones. `client/test/features/mcp/connector_brand_icon_test.dart` recomputes that table from the
  shipped assets for every bundled id, so a new or recolored mark cannot regress to an unreadable
  tile.
- **Custom servers stay available.** Custom servers appear beside catalog connectors in the unified
  list with their source badge. **Add custom server** opens the typed add form; **Manage custom
  servers** opens the management screen with import with preview, export, and one-server Advanced
  JSON, still hiding catalog entry ids so one connector has exactly one writable row. The management
  screen returns whether it mutated anything, inspects servers only on expand or explicit Test
  instead of probing every enabled server on open or scope change, re-inspects only the cards the
  user has open after a reload, and leaves the directory untouched when it closes without a change;
  after a real change the directory re-reads the server snapshot and re-inspects only the affected
  server. Editing a custom server opens the same typed
  edit form from its detail dialog, and its removal requires confirmation. User-facing
  custom-server surfaces say **custom server**, not MCP.

Cloud and local management keep sharing one command client with an explicit target device: the
directory sends `list_connector_catalog` and `connect_connector` through the same
`DeviceCommandClient` the rest of connector management uses.

## Tool selection

A connector's `toolSelection` is the glob-aware include/exclude pair carried by its configuration;
the catalog may declare the same shape as its default. Precedence is fixed:

1. the **user selection** stored on the connector configuration,
2. the **catalog default** declared by the entry,
3. **every tool** the server offers.

Inside one selection an exclude pattern always wins over an include pattern, and matching is
case-insensitive with `*` and `?` globs (never a regular expression). A tool is exposed only when the
exact-name `disabledTools` list and the selection both allow it, so a disabled tool cannot re-enter
through a broader include pattern; the model-facing catalog drops it and the executor rejects it.

An **absent** selection means every tool. An **explicit empty** selection means no tool and is stored
as `exclude: ["*"]`, because two empty lists are the absent value and a stored empty choice could
otherwise widen into every tool on a later turn. A stored selection this build cannot read fails
closed to "no tool". A failed probe — an unreachable server or a refused authorization start —
writes nothing, so the previous selection survives untouched.

A separate tool-control narrowing sits above this selection without changing it. The
global baseline and each workspace's narrowing can switch a connector, or one of its
tools, off; the effective decision is their AND with the connector's own `enabled`
flag and this selection. Narrowing never writes `enabled`, `disabledTools`,
`toolSelection`, credentials, or OAuth state, so removing the narrowing restores exactly
the connector configuration underneath. [Workspace Tool
Control](tool_groups.md) owns the documents and the protocol.

## Form-first product contract

The primary flow is:

1. Choose **Remote server**, **Local command**, or secondary **Import configuration**.
2. Enter a typed draft. Remote defaults to `auto`; local uses `stdio`.
3. Test through the daemon. A successful STDIO test means launch, MCP handshake, and tool listing succeeded.
4. Review detected transport, authentication state, discovered tools, and selected tools.
5. Save through one daemon mutation authority.

Edit uses the same draft and review flow. Stored secrets are represented as `configured`; their values are never returned. Replacement and removal are explicit secret mutations. Remote confirmation fingerprints are opaque: the whole reviewed intent (configuration including argument values, scope, and secret mutations) is hashed with a process-salted digest kept on the Agent, and only that hash leaves it, so changing anything after preview invalidates the ticket without exposing a value or a reusable unsalted hash.

The management page is card-first. Enabled state, connection health, authentication state, tool count, and scope are separate fields. Raw JSON is not a permanent pane.

## Typed configuration

Transports are `auto`, `stdio`, `streamableHttp`, and `sse`. `auto` is valid only for remote drafts and tries Streamable HTTP before SSE. A successful inspection returns the concrete transport.

Authentication is independent from transport:

- `none`
- `bearer`
- `oauth`
- `customHeaders`

`mixed` is not accepted by the new contract. Legacy entries are normalized conservatively during migration.

Configuration documents contain non-secret values and opaque secret references only. Runtime connection material is resolved inside the daemon immediately before use and is never included in snapshots.

## Secret ownership and migration

`McpSecretStore` is the single MCP secret owner. Values live in the `mcp:` namespace of the Agent vault (`SecretVaults` over `AgentSecretStore`; see [Execution Trust and Permission Authority](execution_trust_and_permission_authority.md#9-agent-secret-vault)); a legacy `mcp_secrets.json` is migrated and deleted at startup. Keys are opaque references scoped by configuration origin and server identity. STDIO servers start with exactly the allowlisted operator environment plus their own configured values; nothing else from the daemon environment reaches them.

Secrets include bearer tokens, secret custom-header values, secret environment values, OAuth access/refresh tokens, OAuth client secrets, and STDIO argument values following recognized credential flags such as `--api-key` or `--token`. Secret argument positions retain a redacted placeholder plus opaque reference in configuration and resolve only when the daemon launches the server. OAuth client IDs, endpoints, ordinary arguments, ordinary headers, and ordinary environment values are non-secret metadata.

Migration is idempotent:

1. Read the legacy configuration without rewriting it.
2. Extract recognized legacy secret values and atomically merge them into the secret owner.
3. Verify the stored references can be resolved.
4. Atomically write a redacted configuration containing references.
5. Keep the original configuration untouched if any secret write or verification fails.

Repeated migration sees references and performs no duplicate mutation. Missing or partial legacy files remain valid. Deleting or replacing a server does not remove a secret unless the mutation explicitly requests secret removal.

## Custom headers

Header names must be valid HTTP token names. Empty names, duplicates (case-insensitive), CR/LF in names or values, pseudo-headers, `Host`, `Content-Length`, `Transfer-Encoding`, `Connection`, `Proxy-Authorization`, and `Proxy-Authenticate` are rejected. `Authorization` is reserved for the typed Bearer/OAuth modes.

Each allowed custom header is explicitly secret or non-secret. Secret values are stored by reference; non-secret values remain in configuration. Errors identify the field but never echo values. Snapshots, export, logs, and errors redact all secret values.

## Import, export, and Advanced JSON

Import accepts bounded UTF-8 JSON in these shapes:

- `{ "mcpServers": { "name": { ... } } }`
- a bare name-to-config map
- one server object with an explicit `name`

`mcp_servers` and transport `type` are recognized aliases. A preview returns typed servers, field warnings, and unsupported fields without persistence. Duplicate normalized names, contradictory command/URL transports, unsupported secret-bearing shapes, invalid headers, malformed input, and oversized input fail before mutation. Saving imports is a separate reviewed mutation and never replaces a whole Device or Workspace document.

Export is server-scoped or explicitly selection-scoped and ecosystem-compatible. It omits secret values and OAuth token material. It may include a non-credential `configured: true` marker only in Sanad preview metadata; exported ecosystem credentials are omitted entirely and cannot be replayed.

Advanced JSON is one-server-only. Its initial canonical JSON is redacted. Preview validates and returns the typed candidate plus a field diff and revision fingerprint. Save requires that preview fingerprint, rejects stale edits, and routes through the same single-server mutation. It cannot read or replace a root document or another scope.

## Inspection and OAuth states

Inspection returns:

- `success`
- concrete `transport` when detected
- `auth_state`
- discovered `tools`
- a redacted actionable error

OAuth states are `pending`, `authorizationRequired`, `approved`, `error`, `cancelled`, and `expired`. A flow ID is opaque and non-secret. The daemon owns discovery, PKCE, registration, callback resources, token exchange, refresh, cancellation, and expiry. The client receives only flow ID, authorization URL, state, tools, and redacted errors. Inspection and OAuth never persist server configuration without a separate explicit mutation.

All connection attempts, child processes, callback listeners, and polling resources use bounded timeouts and cleanup on success, error, timeout, cancellation, or late results.

## Protocol era, probe cost, and connection semantics

Every managed connection negotiates its protocol era per server (`mcp_client` 3.x `ProtocolEra.auto`). Before any handshake the client sends `server/discover` on the new connection:

- A modern answer whose `supportedVersions` contains `2026-07-28` selects the stateless era: there is no `initialize`, every request carries client identity and capabilities in `_meta`, and the Streamable HTTP transport stamps `MCP-Protocol-Version: 2026-07-28`.
- A `-32020` header-mismatch or `-32021` missing-required-client-capability error also selects the stateless era without waiting for discovery. An `unsupported_protocol_version` (`-32022`) error whose `supported` list names a legacy revision falls back to the `initialize` handshake on the same connection; one that names neither 2026-07-28 nor any known legacy revision fails the connection.
- Any other server error, an answer without a usable version, or silence past the bounded timeout is treated as legacy and falls back to `initialize`.

The probe is bounded to **2 seconds** (`McpRuntimeManager.managedEraProbeTimeout`) rather than the library defaults (5 s on HTTP and 30 s on stdio): a responsive modern server answers well inside that (a local HTTP round trip or a cold local process start), while a legacy server that ignores a pre-`initialize` method adds at most 2 s once per new connection instead of 5–30 s. Where a server misbehaves during negotiation, the per-server configuration field `protocolEra` accepts `auto` (the default), `legacy` (force the `initialize` handshake, no probe), or `modern` (force 2026-07-28); import and Advanced JSON accept that field, reject unknown values, export it when non-default, partial saves that omit it preserve the stored value, and changing it closes and rebuilds the managed connection so the next call negotiates with the new era. Legacy connectors keep the exact 2025-11-25 behavior: the same tool listing, call, elicitation card, and revocation paths follow the fallback `initialize` sequence.

A discovery result carries a description for every tool: a server that omits one is reported with an empty string rather than a missing field. Tool-output validation is off, so a server whose `structuredContent` disagrees with the `outputSchema` it declared is not failed; a managed call delivers only the text `content` of the result.
