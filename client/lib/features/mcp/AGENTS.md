# MCP Feature Contract

## Scope
This contract applies to `client/lib/features/mcp/`.

## Runtime Ownership
- The daemon owns MCP catalogs, effective configuration, mutations, and scope precedence.
- Query and mutate MCP state through `DeviceCommandClient` with an explicit target `DeviceConfig`.
- Let `DeviceConnectionCoordinator` choose local or cloud transport; MCP must not force a socket or send an empty device id.
- Presentation must not call `SanadSocketService`, inspect agent-owned files, or synthesize MCP entries from local client state.

## Scope Presentation
- Device MCP views show device scope only.
- Workspace detail views may show effective device and workspace entries but must label origins and communicate same-name workspace precedence.
- Pending suspension and recovery state must come from daemon-owned conversation/history metadata, not MCP-local dialogs or caches.
- A connector's own `enabled` flag and `disabledTools` list are the connector group state the Tools tab mirrors. That tab never writes them; its only action is the handoff to this tab, so a connector group has one writable control.

## Presentation Layout
- `AddMcpServerScreen` and `McpServerManagementScreen` remain the screen hosts: they own draft, connection, expansion, and mutation state, and they are the only owners that call `McpRuntimeClient` for those flows.
- The Connectors tab of the device capabilities page is the only connector destination. Its directory and connect/tool surfaces live in `connectors_tab_screen.dart`; the legacy `/settings/mcp/stdio` and `/settings/mcp/servers` routes redirect there and are not a second entry.
- `McpServerManagementScreen` is the custom-server section of that tab: add, edit, import with preview, and one-server Advanced JSON keep their existing behavior there. The tab passes `hiddenServerNames` with the catalog entry ids so a catalog connector has exactly one writable card — in the directory — and no setting has two controls. Any other host leaves that set empty and renders the unchanged list.
- The typed form fields, the inspection review, the server card, and the one-server Advanced JSON dialog are one library each under `client/lib/features/mcp/presentation/widgets/`. The hosts compose them and pass typed callbacks; the extracted widgets own no draft or connection state. The connector directory, its entry card, its tool panel, and its brand icon follow the same rule: one library each, no connector state.
- The Advanced JSON dialog keeps the daemon preview mandatory: Save stays disabled until the same document previews, and the host reloads the snapshot only after the dialog reports a save.
- Keys and semantics are protocol. The `mcp_form_*` keys, `mcp_scope_segment_btn`, `add-mcp-server`, `mcp_server_toggle_<name>`, and `mcp_server_remove_<name>` stay byte-identical across any further decomposition. The directory's own `connectors_*` keys are equally stable for driver automation.
- A form cubit that owns the draft and the OAuth poll interval is a separate behavior change; until it lands, the draft and the poll loop stay in `AddMcpServerScreen`.

## Connector Directory
- The directory is a projection of `list_connector_catalog` plus `list_mcp_servers`: connection state, configuration, and enablement come from the daemon and are never inferred or cached locally. Rows are grouped by user outcome, in the fixed order mail and calendar, files and docs, chat, work tracking, code, and data, with a category the Client does not recognize folded into data so it stays reachable.
- Connect sends `connect_connector` with the entry id and, only for a user-supplied client, the public application ID. OAuth entries open the daemon-provided authorization URL and poll the opaque flow with a fixed attempt budget before completing through `complete_mcp_oauth`; an approval lands back in the running Client without a manual reload, and a retry reuses the same entry so it updates one configuration instead of creating a second one. The completion returns the tool selection the daemon resolved beside the configuration, because the ordinary configuration model carries none: a completed entry keeps the tools it was allowed before consent instead of widening to every tool the server offers.
- No secret is requested, rendered, or retained on this surface. The user-supplied client dialog collects a public application ID only; a provider secret stays a daemon mutation argument in the flows that own it.
- The application ID is asked for once per connector: an entry whose daemon state is installed keeps the client the daemon stored, so reauthorization and retry never repeat the dialog.
- A provider that matches its redirect exactly declares host and port in the catalog, and the card shows the daemon-reported exact address plus the statement that the browser must run on the same machine as the agent. The Client never composes or guesses that address.
- The scope block's display source is the daemon's `granted_scopes`; when it is empty the declared `scopes` are shown and labelled as requested, and when both are empty no block renders.
- Reauthorization is the existing `connect_connector` command for the same entry id. Revocation is `revoke_connector_authorization` behind one confirmation dialog that names what is removed and what stays; on success the card collapses and reloads daemon truth, and on failure one bounded localized message is shown and the snapshot is reloaded, never retried automatically.
- A tool switch is a daemon write: disabling adds the exact tool name to `disabledTools`, and enabling a tool the stored selection excludes pins an explicit include list of exactly the tools the user then sees enabled. A write failure shows one bounded localized message and reloads daemon truth; it is never retried automatically.
- An unreachable server shows one bounded localized error, keeps the previously listed tools and their enable state, and disables the switches until a read succeeds. Daemon error text is mapped to localized copy and never rendered verbatim.
- A connector icon resolves locally: a bundled mark keyed by entry id, then a declared allowlist name, then the entry's first letter. No favicon, remote image, or URL-derived asset is ever requested.
- The read/write tool hint is presentation only, derived conservatively from the tool name with an unrecognized verb treated as a write. It never decides execution policy; the daemon owns that.

## Form and Secret Projection
- MCP management is card-first; raw JSON is limited to explicit one-server Advanced actions with daemon preview and stale-edit protection.
- Add and Edit reuse one typed draft flow. Import only seeds that draft after daemon preview.
- Widgets may temporarily hold newly entered credentials only until the daemon request completes; edit state receives configured markers, never stored values.
- OAuth UI may launch a daemon-provided authorization URL and poll an opaque flow ID, but discovery, callbacks, PKCE, registration, token exchange, refresh, and token persistence remain daemon-owned.
- Cloud and local MCP management share `DeviceCommandClient`. Destructive cloud
  mutations auto-consume daemon preview tickets after the user already confirmed
  in the form. Nested `secrets` payloads are redacted from socket diagnostics.
- Offline devices show an in-page reconnect message and disable add, test, edit,
  and remove. Destructive actions are single-flight; a failed mutation reloads
  the daemon snapshot instead of retrying automatically.
