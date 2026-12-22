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
- Maintain persistent managed sessions rather than spawning and closing a server for each turn.
- Cache tool specifications by a fast fingerprint of merged effective configuration.
- Invalidate cache and rebuild connections when effective configuration changes.
- Recover dropped connections through managed reconnect and bounded retry without duplicating tool execution.
- `McpRuntimeManager.listToolSpecs` emits one bounded `discovery_mcp` line (closed `hit`/`miss` token, enabled servers, specs, errors, disconnected) and one `mcp_server` line per enabled server up to the trace category cap of 16 (index, closed `ok`/`error`, `reuse`/`connect`, tool count); further servers are represented only by the single omission marker. Server names, commands, arguments, URLs, credentials, and error text never enter markers; cache fingerprints and connection lifecycle stay unchanged, and disabled traces perform no marker formatting.
- Runtime teardown closes every managed MCP connection and every internally owned OAuth callback/client resource.

## Tool Catalog
- Namespace MCP tools to avoid collision with built-ins and other servers.
- Preserve MCP source/owner metadata in `LocalToolSpec`.
- Rebuild workspace-sensitive MCP tools per turn through `LocalRuntimeCatalog`.
- Inspection/testing queries must not mutate saved configuration unless an explicit mutation succeeds.
- OAuth discovery, PKCE, registration, callback listeners, token exchange, cancellation, expiry, and refresh credentials are daemon-owned; client-visible flow snapshots contain no token material.
