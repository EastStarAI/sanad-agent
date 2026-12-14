# Capability MCP Contract

## Scope
This contract applies to `agent/lib/capabilities/mcp/`.

## Configuration Ownership
- Merge user and workspace MCP configuration in the daemon; workspace scope takes precedence for same-name entries.
- Persist client-requested mutations through the same settings owner used by runtime discovery.
- A workspace-scoped settings document lives under the resolved Agent Home in `<SANAD_HOME>/workspaces/<workspace-id>/` (`settings.json` and the connector document beside it), never inside the user's project folder. `WorkspaceSettingsHome` resolves that directory from the workspace identity, which is the registered workspace UUID, so the documents follow a relocated workspace; a folder the daemon cannot resolve to a registered workspace is keyed by a digest of its canonical path instead. Every read and write flows through `SanadHomeBootstrap`, which owns containment, atomic replacement, and owner-only permissions; no other writer may target these documents.
- The previous `<workspace>/.sanad/` location is read at most once per workspace, by the one-time migration, and is never written or deleted. The migration is idempotent, writes its marker only after a successful atomic document write, and never overwrites a newer Home copy: a conflicting pair keeps the Home copy and logs one bounded warning that names no path.
- Clients consume refreshed daemon snapshots and never become configuration truth.
- Keep secret values out of snapshots, logs, protocol errors, export, and Advanced JSON.
- Store MCP credentials only through `McpSecretStore`, which uses the Agent vault `mcp:` namespace when the process opened the vault for that Home; configuration files contain opaque references and non-secret metadata, including secret STDIO argument values associated with recognized credential flags.
- Import is preview-first and bounded; Advanced JSON is one-server-only with a reviewed revision before mutation.

## Runtime Manager
- Own discovery and execution for enabled stdio, SSE, and streamable-HTTP servers.
- Start STDIO servers only through `StrictStdioClientTransport` (`includeParentEnvironment: false`) with the allowlisted environment; never use `StdioClientTransport.create`, which merges the daemon environment.
- Every managed connection speaks the `initialize` handshake: clients are built with `mcp_client`'s `ProtocolEra.legacy`, so no `server/discover` probe precedes it and connect latency stays what it was. A transport is created per attempt (`connectWithRetry` takes a factory and closes the transport of a failed attempt); never hand a retry loop one pre-built transport. Tool-output validation stays off (`validateToolOutput`) because a managed call delivers only the text `content` of a result, and a call it rejected would be retried and re-executed.
- Maintain persistent managed sessions rather than spawning and closing a server for each turn.
- Cache tool specifications by a fast fingerprint of merged effective configuration.
- Invalidate cache and rebuild connections when effective configuration changes.
- Recover dropped connections through managed reconnect and bounded retry without duplicating tool execution.
- `McpRuntimeManager.listToolSpecs` emits one bounded `discovery_mcp` line (closed `hit`/`miss` token, enabled servers, specs, errors, disconnected) and one `mcp_server` line per enabled server up to the trace category cap of 16 (index, closed `ok`/`error`, `reuse`/`connect`, tool count); further servers are represented only by the single omission marker. Server names, commands, arguments, URLs, credentials, and error text never enter markers; cache fingerprints and connection lifecycle stay unchanged, and disabled traces perform no marker formatting.
- Runtime teardown closes every managed MCP connection and every internally owned OAuth callback/client resource.
- Server-initiated MCP `elicitation/create` is form mode only and fail-closed: advertise the client form capability only when a presenter is installed, parse bounded primitive fields, reject non-form/unsupported/oversized requests, bind the request to the active serialized call's session and workspace context, mask secret-looking fields, accept only schema-valid values (a zero-field confirmation accepts empty content; a form with fields is never accepted empty), strip display-spoofing control/bidi/Unicode-tag characters before rendering, and decline malformed, unrenderable, unroutable (no active serialized call context or no presenter), or validation-failing requests. Timeout is optional and caller-configured; there is no default elicitation timeout. The sole daemon-side automatic acceptance exception is a zero-field confirmation when the active call's effective root policy from `WorkspacePolicyStore.resolveForRoot(WorkspacePolicyScope.toolRoot(metadata))` is `WorkspacePermissionMode.fullAccess`: `McpRuntimeManager` auto-accepts it with empty content without calling the presenter, logs only `MCP elicitation accepted: reason=auto_accepted_full_access`, and never derives this from turn-level metadata or bypass flags; a full-access form with fields still reaches the presenter. Log only bounded reason/error codes, never request or answer values, and never automatically retry a tool call that exchanged an elicitation.

## Tool Catalog
- Namespace MCP tools to avoid collision with built-ins and other servers.
- Preserve MCP source/owner metadata in `LocalToolSpec`. A tool a server leaves undescribed reaches the catalog and inspection payloads with an empty description, never a missing one.
- Rebuild workspace-sensitive MCP tools per turn through `LocalRuntimeCatalog`.
- Inspection/testing queries must not mutate saved configuration unless an explicit mutation succeeds.
- OAuth discovery, PKCE, registration, callback listeners, token exchange, cancellation, expiry, and refresh credentials are daemon-owned; client-visible flow snapshots contain no token material.
- Discovery order is fixed and provider-neutral: the RFC 9728 path-suffixed protected-resource document of the exact MCP endpoint, then the root document of the same host, then the `resource_metadata` URL the endpoint advertises in a 401 `WWW-Authenticate` challenge, then the RFC 8414 authorization-server document named by `authorization_servers` (or the resource host root when none is named). A protected-resource document whose `resource` names another identifier is refused, never trusted. No step may special-case a hostname.

## Connector Catalog
- `agent/connector_catalog/*.json` is the only source of catalog entries; presence there is the approval signal, and `tool/generate_connector_catalog.dart` embeds the documents so a compiled daemon carries them. The generator runs the load parser, and `--check` keeps the embedded copy in step.
- `capabilities/mcp/catalog/` revalidates every entry at load time. An entry declares identity, description, category, transport, authorization kind, non-secret scopes, an optional default tool selection, advisory text, and the `https` documentation URL its claim came from.
- An entry may never declare install/setup/bootstrap steps, a repository clone, an executable, `command`, `args`, `env`, or `headers`, secret material, an unknown key or enum value, or a non-`https` endpoint. A local transport names a `command_id` the daemon pre-declares; no local command is pre-declared today, so adding one is a reviewed code change, never a catalog edit.
- One invalid entry is skipped with one bounded diagnostic that names the rule and no content; an entry whose `schema_version` is newer than the build is skipped the same way, and a duplicate `id` is skipped. No single entry may fail the catalog.
- An entry whose provider matches its redirect exactly declares `authorization.redirect: {host, port}`. Only the loopback literal of the daemon's machine is valid there, and the declared port is the one the daemon binds, so a catalog entry can never point a sign-in at another host.
- An entry whose provider issues a refresh token only for an offline grant declares `authorization.offline_access: true`; the daemon then adds `access_type=offline` to that entry's authorization request and to nothing else. The capability is an entry declaration, never a provider list checked in code, and an entry that omits it sends exactly the request it sent before.
- Connecting an entry produces one ordinary `McpServerConfig` named by the entry id, saved through `SanadSettingsStore` in the requested scope, and authorized through the existing OAuth flow. There is no second configuration model, and no catalog code path writes inside a workspace folder.

## Authorization identity and revocation
- The authorization identity order is fixed and never reordered: a client already stored on the configuration, then dynamic registration when the provider advertises `registration_endpoint`, then a user-supplied client. `McpOAuthClientResolution` is the one owner of that decision; a caller may not bypass it. A stored client reaches it through the configuration (`oauthClientId`); passing one through the supplied-client argument would let dynamic registration outrank the user's own choice.
- A supplied client ID and secret are validated before any network call, and a rejected value is never repeated in a failure, a log, or a protocol error. The secret goes to `McpSecretStore` (`mcp:` namespace, `mcp-secret://` reference) and only non-secret values reach configuration.
- A stored client is reused for reauthorization: the same `connect_connector` and `start_mcp_oauth` paths must never require a user to re-enter an identity that configuration already holds.
- A flow ends in a code from `McpOAuthFailureCode`, surfaced as `error_code`; unbounded provider text and token material never enter a snapshot, a log line, an export, or Advanced JSON.
- Revocation is a mutation, not a deletion: it removes the connector's vault credentials, detaches their references, clears the recorded scopes and expiry, and drops the live session and cached tools, while the configuration, its client identity, and its tool selection stay. There is no second revocation path and no configuration rewrite.
- A save that does not mention daemon-owned OAuth metadata keeps the stored `grantedScopes` and `tokenExpiry`; only an explicit reset clears them.

## Tool Selection
- `capabilities/mcp/tool_selection.dart` owns glob-aware include/exclude matching and the precedence: user selection, then catalog default, then every tool. An exclude pattern always beats an include pattern, and patterns are globs with `*`/`?`, never regular expressions.
- A connector exposes a tool only when the exact-name `disabledTools` list and the selection both allow it, in the model-facing catalog and in the executor alike.
- An absent selection means every tool; an explicit empty selection is stored as `exclude: ['*']` so it can never widen later; a stored selection this build cannot read fails closed to "no tool".
- A failed probe writes nothing, so an unreachable server or a refused authorization start preserves the previous selection, and an existing configuration's selection is never replaced by a catalog default.
