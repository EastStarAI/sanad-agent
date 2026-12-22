# Devices Feature Contract

## Scope
This contract applies to `client/lib/features/devices/`.

## Inventory Ownership
- Merge platform-specific inventory sources in the data layer before presentation observes devices.
- Keep local inventory desktop-only and cloud inventory auth-owned.
- Cloud logout, cloud refresh failure, or cloud socket failure must not remove the desktop local inventory source.
- Device inventory initialization must reconcile immediately when the Cloud Socket is already ready; it must not depend solely on observing a future authentication event that may have occurred before the inventory manager subscribed.
- An online/offline event for a cloud device absent from current inventory triggers one authoritative inventory reconciliation; this lets newly paired devices enter capability fetching without requiring an Agent restart.
- A correlated capability response with a null or malformed payload is not a fresh cache entry. A later Online inventory update must retry capability fetching so model and thinking controls recover without a Client or Agent restart.
- Web and mobile paths remain cloud-only and must not create local placeholders.
- On desktop, key the local inventory row by the Agent `hardware_id` and pin that local/merged row first. Preserve any matching Backend `device_id` separately as `cloudDeviceId`. Order every remaining visible inventory oldest-first by `createdAt`, with stable device-id ties and missing timestamps after timestamped records. Web/mobile have no local row and are fully chronological. Reapply this invariant after authoritative fetches, live mutations/status events, and local/cloud merging rather than trusting source order.
- The row the Client synthesizes for its own machine carries
  `DeviceConfig.localPlaceholderName`, a locale-independent placeholder rather
  than English copy; presentation resolves it through the localization system
  (`DeviceConfigUI.displayName`). A name the Agent or the user wrote is never
  translated, and a widget key never derives from either.
- `DeviceCubit` is the sole presentation authority for the active conversation device; settings inspection state must not replace it implicitly.

## Selection and Restore
- Persist active device identity independently from the currently loaded device configuration.
- Persist provider, model, and thinking route preferences under the same device identity; do not hydrate one field from an unrelated preference namespace.
- After hardware identity initialization, normalize the former synthetic local key into `hardware_id` exactly once/idempotently across active selection, route preferences, conversation contexts, drafts, and viewport anchors. Prefer existing hardware-keyed destination state on collision; never migrate Agent/Backend databases, credentials, or history.
- During cold start, preserve a persisted cloud identity while cloud inventory is pending; never temporarily fall back to the local device.
- Cloud inventory is pending only while it can still arrive: cloud gateway enabled, an access token present, and the cloud socket connecting, authenticating, reconnecting, or ready before its first authoritative response (`IDeviceRepository.isCloudInventoryPending`). When it is not pending, a persisted device absent from inventory falls back to the default device without clearing the persisted id; the remembered device is restored when it reappears unless an explicit selection (`switchAgent`/`setActiveAgent`) happened first. Home's own automatic route restores are not explicit selections. Fallback entry, restore, and explicit end are logged once each at info level with short id prefixes only. The fallback marker is in memory: `restored` fires only when the remembered device reappears within the same running process, while a new process simply resolves the persisted device directly and logs no fallback line. With no available device, the state stays `DeviceNoActive`; never invent a selection.
- Treat a successful cloud inventory response as authoritative for cloud-device membership. Clear a missing persisted cloud id before publishing the merged inventory so presentation can choose a valid fallback.
- Do not clear the local-device identity merely because the local daemon is temporarily unreachable; cloud inventory does not own local membership.
- Clear user-scoped cloud inventory and active cloud selection on logout while preserving any valid local source.

## Account-Owned Mutations

- Onboarding is not a navigation authority over a pushed route. `OnboardingSetupScreen` may route to Home only while it is the live top route; a screen underneath `/devices/add` must never move navigation, or the post-create install page is destroyed the moment the created device enters the inventory. `push` does not change the router's reported location, so the hosting route's own currency decides.
- The post-create install page is the surface a created device lands on, and it owns that screen until the user leaves it. `AddDeviceScreen` keeps showing the install commands and the creation-only pairing token while the device is offline, and it continues to Home only when the authoritative inventory reports that same device online.
- Device renames must pass through `DeviceCubit` and `IDeviceRepository`, wait for the correlated authoritative gateway response, and update presentation through the inventory stream.
- A merged local/cloud device must target its `cloudDeviceId` for account mutations; never send its local `hardware_id` to the Backend as account authority.
- Do not expose account-owned rename controls for a local-only device without a cloud identity.
- The Add Device flow may hold the creation-only pairing token transiently only
  to build one installer command. It must never receive, display, copy, or
  persist the durable device token, and it must continue automatically when
  the authoritative inventory reports the created device online. Its commands come only from `OfficialAgentInstaller.pairingCommand` in the shared release contract, never from local URL literals. Its POSIX command follows the conventional `curl -fsSL ... | bash` bootstrap, shell-quotes the creation token, and passes it only to the installer; the installer must feed it to the Agent through stdin rather than an Agent process argument or log it.

## Client and Transport Ownership
- Use `IDeviceClientRegistry` and `ManagedConversationClientRegistry` to preserve one managed client per device.
- Retain clients only for devices still present in merged inventory and dispose registries with their owning cubit/service.
- Device-targeted operations must resolve local versus cloud transport through `DeviceConnectionCoordinator`.
- When Cloud becomes ready after device discovery, `DeviceConnectionCoordinator` republishes the complete account-device interest set. Local membership remains Agent-owned and is never asserted or renewed through the Cloud Gateway.
- The desktop local row identity is the Agent `hardware_id`. Transport resolution must use same-hardware evidence and live socket state, not a synthetic id or device-type discriminator.
- A same-device Agent and Client are always connected locally. The supported configurations are local only, and local + cloud where the cloud route is additionally available. A same-device pair that talks only through the cloud relay, with the Agent's local gateway off, is not a supported configuration and never a user option: behavior observed in that shape (for example Settings dropping the same-hardware device row, or a turn that does not dispatch) is a consequence of the configuration, not a defect, and must not be "fixed" because a change there risks the two supported cases.
- Remote update, restart, workspace, and MCP management are available for every Online device. Do not add or read `supports_remote_*` capability flags.
- `ResolvedAgentEndpoint.protocolDeviceId` owns protocol target identity: use hardware identity on the local transport and account device identity on the cloud transport. The merged local row retains both namespaces and must select the identity owned by its resolved transport.
- Device Overview Check/Update/Restart actions use `DeviceCommandClient`; they do not call `LocalDaemonController`.
- Desktop daemon health, lifecycle, update, socket, and voice endpoints must derive from `AppConfig.localGatewayUrl`.
- Every desktop daemon HTTP/WebSocket request must use the credential belonging to the same active Sanad Home; non-desktop runtimes are remote-only.
- `ENABLE_CLOUD_GATEWAY=false` is development isolation: make local transport primary without changing production defaults.

## Local Daemon Control
- All daemon lifecycle operations must pass through `LocalDaemonController`; presentation must not branch on source-versus-standalone runtime details.
- Development source runtimes must not be force-terminated or auto-started by normal UI lifecycle actions.
- A failed or timed-out safe restart must not fall back to process termination or stop/start; force restart requires an explicit daemon request flag.
- Production service management remains encapsulated by the standalone controller implementation.
- A running daemon owns its own updates through the local update endpoint. The standalone controller may use the verified bootstrap installer only while the agent is stopped and its executable is absent, older than the client, unparseable, or missing a required service option; it must never replace a newer executable or run a competing updater against a running daemon.
- Probes of an installed agent executable must be read-only (`--version`, `help <command>`), bounded by a timeout, and pinned to the managed Sanad Home. Never run a mutating subcommand, including `service install --help`, to discover capabilities.

## Cross-Feature Boundary
- Device selection comes from `DeviceCubit`; conversation cache/session selection belongs to the conversations feature.
- Provider snapshot publication and route-thinking selector adoption use the canonical logical identity (`DeviceConfig.canonicalDeviceKey`: the non-empty inventory-owned `cloudDeviceId` when known, otherwise the row's own `id`), and model cache updates are admitted only when the row owns the event's device id through `DeviceConfig.ownsProviderDeviceId` (its own id, and its cloud alias or hardware id only when the alias relationship is proven). Distinct account devices with coincident hardware ids therefore stay isolated. Provider display-name catalogs and composer usage lookups remain keyed by the row's own `id` (or the local device id without an agent).
- A device switch must publish the device identity before device-scoped conversation data is refreshed.
- Device models may expose routing context, but conversation sessions must not depend on device runtime-type discriminators.
