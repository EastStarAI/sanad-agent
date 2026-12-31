# Settings Feature Contract

## Scope
This contract applies to `client/lib/features/settings/`.

## Destination Ownership
- `/settings` is the only user-facing settings destination.
- Workspace deep links carry explicit `device_id` and stable `workspace_id`; Settings selects that inspection scope without changing the active conversation device.
- Workspace Settings owns display-name rename and Change Path; sidebar workspace
  rows only navigate to this destination. Change Path is offered for every
  online device through the shared picker boundary: a confirmed same-desktop
  local device opens the native host picker, and a device reached over the cloud
  opens the confined in-app folder browser bound to the inspected device. That
  browser states the in-root target scope before the pick, one confirmation line
  names the resolved target before `workspace.relocate` is sent, and a target
  outside the device's workspaces root renders its own localized message
  instead of the daemon reason. The daemon's preview ticket stays invisible.
  Remote devices add workspaces through that same browser and never open a
  native host-directory picker.
- Change Path never waits for work in flight: the protocol exposes no
  per-workspace busy signal, so Settings sends the relocate and a running turn
  keeps the old folder until its next turn.
- Remove Workspace deletes only the daemon-owned workspace record after an
  explicit confirmation. It must not delete the host folder, its files, or
  conversation rows.
- Settings mutation failures use the project `ToastUtils` surface with the actionable daemon-provided reason; do not use `SnackBar` or replace known reasons with generic copy.
- Keep `/agents` as a redirect to the selected device Overview; do not recreate a separate Manage Devices surface.
- One capabilities page owns Skills, Connectors, and Tools, and it opens from the conversation sidebar in the main pane (`/conversations/:deviceId/capabilities`, hosted by `CapabilitiesRouteSurface`). Settings no longer lists a Capabilities entry in device navigation; `SettingsDestination.capabilities` stays only as the legacy deep-link target, and the Skills and connector-management destinations no longer exist as entries of their own. Their old `?section=mcp`, `?section=skills`, and `?section=tools` tokens stay supported as aliases resolved by `resolveCapabilityTab`, so a removed destination still opens the capabilities page on the tab that owns its content instead of a second entry or a dead link. `/settings/mcp/stdio` and `/settings/mcp/servers` redirect to the Connectors tab.
- Keep workspace destinations in primary Settings navigation. Show a bounded initial set with Show all / Show less rather than another navigation hierarchy.
- The selected device's settings group in the sidebar is headed **Device settings** through the `deviceSettings` ARB key; the heading names the group and never interpolates the device name into `{device} Settings`.

## Workspace Security
- Workspace execution mode and host discovery are Agent-owned. `WorkspaceSecurityCard` reads and changes them only through `WorkspaceSecurityClient` (`DeviceCommandClient`, explicit device), sends only the changed axis with the revision on screen, and reloads Agent truth after any rejection.
- Follow `workspace.policy_changed` (`WorkspaceSecurityClient.watch`) so a change made by another client or the CLI shows without a restart; keep the last read `canWiden`, which the broadcast does not carry.
- Security card segments keep the driver keys `workspace_security_mode_<direct|protected>` and `workspace_security_discovery_<owner_only|disabled>` on their labels, with `Semantics(selected:)` so driver snapshots report the selected value.
- A `stale_revision` rejection reloads Agent truth and shows the localized refresh message; the composer toggle retries once on the fresh revision before showing it. Never fail a policy change silently.
- Disable choices the Agent reports it would reject (`canWiden: false`); never cache policy as authority or retry a rejected mutation automatically.

## Privacy and Security Secrets
- `SecretsClient` (`data/secrets_client.dart`) is the only Client transport for the user-secret protocol (`secrets.list`, `secret.set`, `secret.delete`, `secrets.changed`) and it uses `DeviceCommandClient`, so local and cloud routes are identical and no page selects a transport. List rows and dialogs never receive a stored value: the protocol has no reveal and no `secret.get`.
- A submitted value is a method argument on `SecretsCubit.set`, handed to `SecretsClient.set`, and dropped. It must never become a cubit or state field, a cache entry, a `SharedPreferences` value, a dialog-retained value after submit/cancel, a log line, or exception text; `SecretsState` deliberately has no field that could hold one.
- Failures are typed once, in `SecretsErrorCode.fromWireCode`, and reach the UI only as `SecretsFailure`. Agent error `message` text is operator copy and never becomes UI copy, so an unmapped protocol code degrades to `unknown` with its wire token kept for diagnosis.
- `SecretsCubit` states are `loading`, `empty`, `loaded`, `error`, and `deviceUnavailable`. `SecretsState.secrets` is non-empty only for `loaded`, so an offline or failed state cannot present a stale row as current; `DeviceConfig.isOnline == false` short-circuits before any request. The page drops a loaded list with `markDeviceUnavailable()` when its inspected device goes offline.
- Nothing loads on construction or from `build`: the page calls `load()` from its own lifecycle and from Retry.
- A `set`/`delete` while another mutation is in flight returns `SecretsActionOutcome.busy` and sends nothing; a `load` during a read joins it and queues at most one follow-up read, so a burst of broadcasts cannot stack requests.
- `secrets.changed` announces that the authoritative list moved. The cubit re-reads the list and never projects the event payload.
- A successful mutation re-reads the list instead of patching rows locally. `delete` always sends `confirm: true`; the user confirmation is the page's responsibility and the protocol flag is the client's.
- The Client mirrors the name grammar only (`SecretsClient.isValidNameFormat`). The reserved-name list stays Agent-owned, so a reserved name is surfaced from the Agent as `reserved_secret_name`.
- The destination is Settings → Privacy & Security → Secrets (`SettingsDestination.privacySecurity`, route `/settings?section=privacySecurity`) in the selected-device section. `settings_pages/secrets_page.dart` owns one `SecretsCubit` per page, created from DI in `initState`; `load()` runs there and from Retry only, never from `build`.
- The page renders metadata only and shows exactly one of loading, empty, error with Retry, device unavailable, or loaded. When the inspected device is offline the list is dropped rather than presented as current, the actions are disabled, and the unavailable banner replaces the rows.
- A dialog owns the only value in the feature: a `TextEditingController` cleared on submit and on cancel and disposed with the dialog, handed straight to `SecretsCubit.set`. Replace opens with an empty value field, the name read-only, and no reveal; no surface pre-fills, previews, or reads a stored value.
- The page states only what is stored and that values are write-only. It does not restate the Full Access prompt rule.
- Every interactive element carries a stable `ValueKey` so driver-driven UI tests can act on it, and every user-facing string is authored in both ARB files. Agent error `message` text is never rendered: a `SecretsFailure` becomes localized copy through `settings_pages/secrets_failure_text.dart`.

## Device Scope
- Selecting a device inside Settings changes inspection context only.- Update the active conversation device only through an explicit Set as active action delegated to `DeviceCubit`.
- Show Cloud Connection mutation only when the inspected target resolves to the local route.
- Device Overview rename UI must wait for the authoritative inventory mutation result and remain open with an actionable error when the mutation fails.
- Device Overview's Agent version row resolves Agent-reported values only, in precedence order: non-empty device `metadata.version`, an explicit Check for updates `current_version`, the cached device capability `agent_version`, then the localized unknown state. It never displays the Client version or a default `1.0.0`, and page load never triggers an update check.
- Device Overview update apply waits for reconnect by Agent-reported version in the same update-check precedence without `current_version`: non-empty inventory `metadata.version`, then the cached capability `agent_version` that the online transition refreshes through `DeviceCapabilitiesStore`. A reported mismatch keeps waiting and times out. An older Agent that reports no version completes only after the online-triggered capability refresh window (`DeviceCapabilitiesStore.requestTimeout`) settles, leaving an explicit post-apply Check for updates as the running-version confirmation. The wait sends no new command or request, and restart (`expectedVersion: null`) still completes on offline then online.

## Runtime Queries
- Providers, MCP, Skills, Workspace, and device settings queries must use `DeviceCommandClient` with explicit device identity.
- Device Overview update/restart actions are shown for every Online device and
  use `DeviceCommandClient` through `DeviceControlClient`. They must not call
  `LocalDaemonController` for those actions, including a same-desktop local
  device. Restart confirmation orders Cancel, destructive red Force restart,
  then the primary safe Restart action; only the destructive action sends the
  explicit protocol force flag.
- Presentation must not call `SanadSocketService` or read agent-owned configuration files.
- Device MCP and Skills pages show device scope; workspace detail pages must label effective origins and precedence. MCP pages disable mutations and show an English reconnect message when the inspected device is offline.
- Provider setup embedded in Settings must reuse `ProviderSetupFlow` and its controller rather than implementing a second setup workflow.

## Account Sessions and Devices
- Sessions & Devices is account-scoped and consumes the authenticated Cloud Socket's authoritative account lifecycle projection through one repository/cubit owner; Portal HTTP owns authentication, not lifecycle routes.
- Profile account deletion requires explicit confirmation and one single-flight repository request. Confirmed database deletion delegates to normal logout; pending cleanup must not be presented as completed. Unknown outcomes must not report success or automatically retry. Agent-owned local data remains untouched.
- Client-session current status comes from the verified credential family, never instance metadata. Presence renders `Online`, `Offline`, or `Status unavailable`; registry failure must not become false Offline. Each Client row shows the canonical privacy-safe short reference derived instance-first, with account-session fallback, so users can correlate it with Agent lifecycle logs without exposing raw ids.
- Connected Agents reuse the existing `DeviceCubit` inventory and navigate to device Overview. Do not create another device store or `/agents` management surface.
- Revoke is confirmed and per-row single-flight. Unknown outcomes retain the last snapshot and refetch; a confirmed current-session revoke delegates to the normal logout flow.

## Presentation Layout
- Settings pages are one library each under `client/lib/features/settings/presentation/widgets/settings_pages/`; `settings_screen.dart` composes them and owns destination selection.
- Models and Providers reads through `ProviderPageClient`, which always opts into the Agent page projection (`include_page: true`) and never derives page visibility or task order on its own; the Agent's `tasks` order and state are the only owner of visible task rows. Compact task and provider rows wrap by their own available width. Place badges appear only for local and inside-Sanad evidence; cloud providers and tasks show no place label. Chat, transcription, and search Change each open their own Change sheet (phone bottom sheet, desktop centered window) owned by `models_change_shell.dart`, `models_chat_change_sheet.dart`, `models_transcription_change_sheet.dart`, and `models_search_change_sheet.dart`; search Change chooses DuckDuckGo or Serper and edits the Serper key inline instead of leaving the page, and the Device Overview Web Search card stays an independent surface. The Sanad row's Models action opens the Sanad models page (`sanad_models_page.dart`) for the Sanad dictation catalog, where the used model is marked and other hosted installed models can be deleted after confirmation.
- `capabilities_page.dart` owns the capabilities shell (page title, the `CapabilityTab` vocabulary, the tab strip, and the tab children) and is the only place that decides whether the layout is compact. Tabs are ordered Connectors, Skills, Tools and the page opens on Connectors. Its children are `ConnectorsTabScreen`, `SkillsPage`, and `CapabilityToolsTab`; each keeps its own reads, drafts, and polling, and the page passes each one the device plus, for a workspace-scoped surface, the inspected workspace and its scope. `capabilities_route_surface.dart` hosts the page on the conversation route, aligns the active device, reconciles history, and renders a compact back control through `CapabilitiesPage.headerLeading`. The Connectors tab owns the unified connector directory (catalog connectors plus custom servers); its header actions open `AddMcpServerScreen` and, through **Manage custom servers**, `McpServerManagementScreen` rather than embedding that management screen. The three tab states use `AutomaticKeepAliveClientMixin`, so switching tabs keeps visited state and does not re-run its initial reads; `SkillsPage` caches its skills future and reloads only when `(device.id, workspaceId)` changes, never from `build`. A settled tab change updates host state without `setState`, and `CapabilitiesPage.didUpdateWidget` selects an externally changed `initialTab` unless the controller is mid-animation. `CapabilitiesTabMemory` (injected above the destination switch) remembers the selected tab for the launch so recreating the page restores it, while a route that explicitly names a tab wins; the selection is not persisted across launches, so a new launch opens on Connectors unless a route names another tab. `SettingsScreen` reads route intent through `GoRouter.maybeOf(context)` instead of `GoRouterState.of(context)` so pushed routes do not rebuild the whole Settings tree.
- `capabilities_tools_tab.dart` owns the Tools tab projection. A connector group mirrors the enable state its connector owns and never offers a second writable control for it; agent groups are the Agent's ten-group projection, classified from the live tool specification, with the Agent's member lists, group kinds, and both stored scopes. A connector group's detail lists each connector tool with its own switch, honoring the member's `locked`/`editable` state; when the Agent reports the tool list as not fully known (`tools_known` false), opening the detail triggers the existing lazy `inspect_mcp_server` path once and re-reads the projection, and a failure shows a bounded localized note instead of a spinner. The writable switch for a group lives in that group's detail, never in the list row, so a wide layout that mounts both still renders one control per setting. Toggles are optimistic with revert on rejection, writes are serialized, and the bulk enable/disable actions reuse the single-toggle path one group at a time. The tab reads the connector snapshot, the group projection, and the device settings once per mounted device from its own lifecycle, and re-reads the workspace-scoped connector snapshot and group projection when the inspected workspace changes.
- The workspace surface is the only source of workspace scope: `workspace_page.dart` hosts the scoped capabilities page for the inspected workspace, and the device capabilities destination in `settings_screen.dart` passes no workspace and stays device-scoped (`selectedWorkspace` serves the Workspace destination, not that page). A tab with no workspace says that there is nothing to switch instead of inventing a scope or falling back to another workspace.
- Computer use has exactly one writable control in the Client: the switch inside its group detail, beside the OS permission state and the single grant action. Device overview keeps a status line with a link to the Tools tab and must not offer a switch or write `computer_use_enabled`. `client/test/guards/computer_use_single_control_guard_test.dart` enforces both halves.
- `SettingsLayout.isCompact` in `settings_widgets.dart` is the one compact breakpoint owner. On compact widths the capabilities tab strip scrolls horizontally and a tool-group detail is pushed as its own page; a wide layout renders that detail in a side pane beside the group list.
- Shared page chrome (`PageFrame`, `SettingsCard`) stays in `client/lib/features/settings/presentation/widgets/settings_widgets.dart`; a page keeps its own private helpers in its own file.
- Cross-page embedding that already existed stays explicit: `workspace_page.dart` hosts the workspace-scoped capabilities page (Overview plus Capabilities) instead of duplicating its tabs, while `capabilities_page.dart` hosts the Connectors tab, the Skills page, and the Tools tab; the Connectors tab opens the shared management screen from its header instead of embedding it in the page.
- The desktop update-check copy pinned by `client/test/tool/tool_contract_pack_test.dart` lives in `settings_pages/general_page.dart`.

## Client-Owned Preferences
- General application preferences such as theme remain client-owned and must not emit agent commands.
- Notification choices are client-owned **per device** and never become an agent command: the page edits `NotificationSettingsCubit`, the store is the platform preferences file, and a change is re-declared through the Client's own socket registration (see
  [communication_protocols.md](../../../../docs/technical/communication_protocols.md) §7.10). Another device's choices are never read, written, or presented here.
- Settings → Notifications owns the OS permission state, the global switch, one row per kind with its current urgency, one explicit test action, and the stated platform limits. A revoked OS permission is reported next to the in-app switch with the system-pane fix path; the switch is never forced off, and a kind row states the OS block (or a missing notification service) instead of a delivery style while nothing would be shown.
- The font family choice (`AppearanceCubit.updateFontFamily`) is client-owned and device-scoped like the rest of the appearance state. A profile with no saved preference resolves to Cairo (`AppFontFamily.defaultFamily`), and an explicitly saved `system` choice is preserved instead of being migrated. The General page renders the `AppFontFamily` list as-is and never hardcodes a family for preview or sample text.
- Settings-local UI state must not become a source of truth for runtime readiness, device connection, or conversation recovery.
