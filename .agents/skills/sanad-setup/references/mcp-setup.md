# MCP setup through the daemon

The daemon is the only authority for MCP configuration, secrets, OAuth, and
tool discovery. Client UI is the preferred user path. When the agent must
configure a server itself — because the user asked, or the Client is not
available — use the daemon's local command protocol described here. Never
hand-edit `mcp_config.json` and never write a secret into any configuration,
workspace, or memory file.

For contracts and field definitions read
`docs/technical/mcp_server_configuration.md` at the installed version.

## Discovery: Client UI first

- **Capabilities → Connectors** directory (grouped by outcome) connects a
  curated catalog entry with one consent. A custom-server section in the
  same tab covers the typed form, import with preview, and one-server
  Advanced JSON.
- **Capabilities → Tools** shows the connector's tools and the workspace core
  tool groups.
- The user can do all of this themselves; offer that path first and act only
  on an explicit request from the user.

## Daemon local command route

Read these files under `$SANAD_HOME` (default `~/.sanad`):

- `.local_gateway_endpoint.json` → `host` and `port` (loopback only).
- `.local_token` → owner-only token; send it as the `x-sanad-local-token`
  header. Do not add an `Origin` header.
- `auth.json` → `hardware_id`.

Connect one WebSocket to `ws://<host>:<port>/ws` and send single-line JSON
commands. Every request uses one unique `request_id` inside `payload`; match
responses by that id on the received `device_event` envelope (`event` is the
response event name, the payload is under `payload`). Suppress all command and
payload logging while a secret is in the request; print only a redacted
summary.

### Save or update a server

Command `save_mcp_server`, response `mcp_server_saved`. Tested shape:

```json
{"type":"execute_command","device_id":"<hardware_id>","hardware_id":"<hardware_id>","command":"save_mcp_server","payload":{"request_id":"req_<unique>","scope":"global","config":{"name":"firecrawl","description":"Firecrawl MCP: web search, scrape, crawl","transport":"stdio","authType":"none","command":"npx","args":["-y","firecrawl-mcp"]},"secrets":{"secret_env":{"FIRECRAWL_API_KEY":"<secret value>"}}}}
```

- `scope` is `global` for a device server, or `workspace` with a
  `workspace_id` for a workspace server. A workspace server overrides a
  same-name device server.
- `config` carries non-secret metadata only: `description`, `transport`
  (`stdio`, `streamableHttp`, `sse`, or `auto` for a remote draft),
  `authType` (`none`, `bearer`, `oauth`, `customHeaders`), `command`/`args`/
  `env`, or `url`/`headers`/`oauth`. Optional `disabled` and `disabledTools`
  control the server and exact tool names.
- Secret mutations go in `secrets`, never in `config`:
  - `secret_env: {NAME: value}` for environment secrets such as API keys.
  - `secret_headers: {Header-Name: value}` for custom header secrets.
  - `bearer_token: value` for bearer auth.
  - `oauth: {client_secret: value}` for a user-supplied OAuth client secret.
  - `remove_secret_env` / `remove_secret_headers` / `remove_bearer` remove
    stored values explicitly.
- The daemon stores each value in the Agent vault and writes an opaque
  `mcp-secret://…` reference into the server document. A stored secret is
  reported as `configured`.
- Read the changed `$SANAD_HOME/mcp_config.json` only as a reference check:
  the `firecrawl` entry must hold `secretEnv.FIRECRAWL_API_KEY` as a
  reference marker, and a scan for the secret value's prefix must find
  nothing. Do not print the value.

### Inspect and list

Command `inspect_mcp_server`, response `mcp_server_inspected`:

```json
{"type":"execute_command","device_id":"<hardware_id>","hardware_id":"<hardware_id>","command":"inspect_mcp_server","payload":{"request_id":"req_<unique>","scope":"global","server_name":"firecrawl"}}
```

A working STDIO server returns `success: true`, its concrete `transport`,
and a non-empty discovered `tools` array. A failed launch returns bounded,
redacted error text.

- `list_mcp_servers` → `mcp_servers_list` lists global/workspace/effective
  snapshots without secrets.
- `delete_mcp_server` removes a server; it does not delete stored secrets
  unless removal is requested explicitly.
- OAuth commands are `start_mcp_oauth`, `get_mcp_oauth_status`,
  `complete_mcp_oauth`, and `cancel_mcp_oauth`. The Client normally drives
  them. When the agent starts an OAuth flow, show the authorization URL to
  the user and let them approve in the browser; never ask for the password.
- Connector catalog commands are `list_connector_catalog`
  (`connector_catalog_list`, read-only suggestions) and `connect_connector`
  (`connector_connected`). Prefer the Client's Connect button for the user;
  the agent reads the catalog mainly to make an accurate suggestion.

## Tool discovery and activation

- A connector's tools are deferred: the model finds them with `tool_search`
  (keyword or full `mcp__<server>__<tool>` name), reads the schema with
  `tool_describe`, and runs it with `tool_call`. Disabled or unselected tools
  are refused by the catalog and the executor.
- Per-turn catalog: a server saved in the current turn is not in the catalog
  that turn already built. Verify end to end in a fresh turn (the next user
  turn, or a one-shot `schedule_task` scheduled a few seconds ahead while
  ending the current turn). A real typed tool result is the only acceptance.
- If a tool is missing, check the connector's enabled/tool switches and the
  workspace core group switches before changing configuration.

## Pitfalls learned from real setups

- **`npx` not found by the daemon.** A STDIO server starts with the daemon's
  allowlisted process environment, which may have a narrower `PATH` than the
  interactive shell. If inspection fails with "npx: No such file or
  directory", make `npx` reachable from the daemon's `PATH` (for example a
  wrapper to a Node >= 20 installation in `/usr/local/bin` on Unix) and
  preflight the package once: `npm exec --yes --package=firecrawl-mcp -- node -e "console.log('ok')"`.
  Do not change any server field unless the provider's documentation requires
  it.
- **`sanad mcp list` on older builds.** Builds before the list fix (#553) can
  print an empty list even when the server exists. `save_mcp_server` and
  `inspect_mcp_server` through the daemon are the truth source for this setup.
- **One-shot jobs can take longer on first launch.** `npx -y` may download
  the server package on first inspection; use a bounded timeout long enough
  for that and print only the summary.
- **Secret hygiene.** Extract a key from a page directly into a private
  temporary file (mode `0600` on Unix or owner-only ACL on Windows) or the
  Agent vault without writing it to stdout, argv, shell history, or logs.
  Save it with `system_secrets` (`action: "save"`, `value_file` only); the tool
  deletes a temporary file inside the system temporary folder after saving, and
  any other temporary file is deleted after the save is confirmed. Delete is
  not cryptographic erasure; if the value ever appeared in output, have the
  user rotate it.
- **Connector suggestions are not installations.** Only recommend connectors
  that match what the user told you; confirm the entry exists in the live
  catalog (or the provider's official MCP documentation) before naming it.
