# Agent Capabilities Contract

## Scope
This contract applies to `agent/lib/capabilities/`.

## Capability Ownership
- Own model-visible tool contracts, rich local specifications, registry/search, runtime catalog assembly, workspace/web execution, MCP, skills, and approval enforcement.
- `ToolSchema` remains LLM-facing only; runtime source, target, availability, workspace, approval, and replay metadata belong to `LocalToolSpec`.
- Tools needing rich metadata implement `ToolSpecProvider` rather than overloading schema fields.
- `ToolsRegistry` is both execution lookup and searchable catalog; do not maintain duplicate tool lists.
- `AgentRunner` executes an assembled catalog but must not construct workspace, MCP, skill, web, or platform catalogs.

## User Secrets Boundary

- `UserSecretVault` is the only owner of the Agent vault's `custom:` namespace: `store` (read-back verified), `names`, `remove`, `available`, and `resolve`. `resolve` exists only for the shell backend that injects explicitly requested names into one child process; nothing model-visible returns a value.
- `UserSecretCatalog` (`capabilities/secrets/user_secret_catalog.dart`) is the single read model behind the Settings → Privacy & Security page. It joins vault names with `user_secret_metadata`, and it **never calls `resolve`**: the page is write-only, so no reader of it can return a stored value. `agent/test/guards/secrets_value_read_guard_test.dart` fails if a value-reading call appears on that path.
- The catalog validates the name (`UserSecretVault.nameRejection`), the value (non-empty, at most `maxValueLength`, not a `[REDACTED:…]` sentinel), and the description (at most 256 characters) before the first mutation. Vault unavailability is a typed failure, never a silent success.
- Write ordering is vault first, metadata second: a verified vault write is never reported as a failure because metadata could not be written, and a refused vault write never gets a metadata row.
- `SecretAcquisition` records `source = agent_request` for every name a Task 84 card stored, because that path is what arrived. It records a name and an outcome only, never a value.

## Catalog Boundary
- `LocalRuntimeCatalog` owns per-turn assembly and rebuilds mutable workspace/MCP context each turn.
- The catalog delegates tool families to focused builders under `capabilities/runtime/tool_builders/`; a builder returns tools to the catalog and never registers itself or becomes a second registry.
- The catalog appends the three deferred-tool discovery bridges last, after the connector specs it defers, so the search description names exactly what that turn withheld.
- Platform tools enter only as explicit turn-scoped specifications and retain platform source/target metadata.
- Skill discovery/load and daemon-owned catalogs never move back into the client.
- Product-managed skills share `.agents/skills/` with developer skills, enter the executable only through the selective bundled-skills manifest, and reconcile into the active `SANAD_HOME/skills` through one daemon-owned lifecycle manager. Matching bundle revisions take a no-enumeration fast path; updates/removals never overwrite user-modified or user-deleted skills.
- Runtime prompts omit tool inventory prose and receive workspace context through the runtime context owner.

## Deferred Tool Discovery
- The model-facing tool payload is `ToolsRegistry.payloadTools` / `payloadSpecs`; every provider request, compaction measurement included, transmits that projection, and no path transmits `allTools` to a model.
- Payload order is a contract of that projection, not of registration order: both getters return name ascending with the discovery bridges last, computed inside `ToolsRegistry._comparePayloadOrder`. A provider caches the request prefix, so the array must be a function of the tool set alone; a restart, a shuffled registration order, or a connector added after the session began may not move it, and no call site sorts or depends on catalog registration timing. The deferred listing in `tool_search` is projected from the registry's current deferred set — never frozen at bridge registration — so a bridges-first assembly still names the same withheld tools.
- Deferral is decided by tool source, never by name or caller: `mcp_server` (connector) and `plugin` tools are deferrable, and every other tool is core and always present. `ToolsRegistry.isDeferrableSpec` is the only owner of that rule.
- Deferral and group policy compose in one direction only: a tool whose group is off is withheld from the payload and absent from `ToolsRegistry.deferredSpecs`, so `tool_search` never offers it, `tool_describe` and `tool_call` refuse it with the same named `permission_denied` reason the executor reports, and `resolveExecution` never wraps it for the call bridge. The deferred path may therefore narrow the payload, never resurrect a tool the workspace disabled.
- Connector liveness is the runtime manager's answer, not a second registry: `LocalRuntimeCatalog.buildTools` records `McpRuntimeManager.listToolSpecs`'s per-turn tool set through `ToolsRegistry.applyConnectorOffering`, and `deferredSpecs`, `getSpec`, `getTool`, and `resolveExecution` stop serving a `mcp_server` tool outside it. A connector that was removed, disabled, or deselected therefore leaves the listing on the next turn with an ordinary `not_found`, while its registration — and every other registered tool — stays, because the registry has no removal path for a live tool. A `plugin` tool has no runtime manager behind it and is never withdrawn by an offering.
- `capabilities/discovery/` owns the bridges and the deferred catalog. `tool_search`, `tool_describe`, and `tool_call` are the three model surfaces; `ReservedToolNames` owns the names, `ToolsRegistry.registerTool` refuses any other tool that claims one, and it refuses a bridge that declares a different name than it registers.
- `DeferredToolCatalog` is a projection over registered specs: it never registers, caches a turn, or becomes a second registry. Ranking is tokenized with a selectivity gate (a result must match the query's rarest token), a default and maximum result cap, and a name-sorted order, so identical input produces byte-identical output.
- The listing the model receives is bounded by entry and character budgets with one truncation marker; the search description carries it, so a deferred tool is never undiscoverable while the payload stays bounded.
- `ToolsRegistry.resolveCall` is the only resolution entry point the executor uses. A deferrable name is routed through `tool_call` with the target rewritten into its arguments, so a model that emits the deferred name executes instead of failing lookup.
- A bridge call runs the target's own `executeResult` with the caller's `ToolContext` unchanged and catches nothing, so schema checks, `PermissionManager` approval, suspension, cancellation, and result typing are the direct-call path rather than a copy of it.
- A bridge fails closed with a typed error for an unknown, unavailable, non-deferrable, or reserved target and refuses non-object arguments; it never retries, guesses, falls back to another tool, or reports success it did not observe.

## Tool Group Boundary
- `capabilities/registry/tool_groups.dart` is the sole owner of the group taxonomy and of the workspace policy value: core membership is derived from the category a tool declares on its `LocalToolSpec`, connector membership from the server namespace, and a category outside both lists is unproven and does not run while any group is off.
- `capabilities/registry/tool_group_store.dart` is the sole reader and writer of the disabled set. It lives in the workspace settings document the Agent Home already owns (`<SANAD_HOME>/workspaces/<workspace-id>/settings.json`, block `tool_groups`); there is no second document, nothing is written into the user's project folder, and mutations are serialized because each one is a read-modify-write.
- The block is versioned so a downgrade never widens access: an unversioned, newer, or unparseable block is treated as every core group switched off and is never overwritten, and a group id this build cannot name is kept verbatim as unresolved.
- Enforcement has two owners and both are required: `LocalRuntimeCatalog.buildTools` applies the policy to the registry and returns only allowed tools (host discovery decides from the filtered set), and `ToolsRegistry` filters its lookup, spec list, payload, and searchable catalog while `ToolExecutionCoordinator` rejects a blocked name through `engine/runtime/tool_rejection.dart` as `permission_denied`.
- Connector groups are never stored in this document. Their state stays with the connector's own `enabled` flag and `disabledTools` list, which `McpRuntimeManager` already enforces on reconnect and on execution.
- A group id a build does not classify is refused by the write path (`unsupported_group`) instead of being stored as a switch that names no members.

## Replay and Identity
- Tool restart replay defaults to unsafe and requires explicit opt-in by the tool contract.
- Carry tool-call identity through execution context, permission checkpoints, resumed results, persistence, and canonical history.
- Never infer replay safety from tool name or successful partial output.
- `ToolContext` may carry `runId`, `generation`, and `RunCancellationScope`; cooperative cancellation is opt-in via `isCooperativelyCancellable`.
- `shell_execute` owns its process tree through `ProcessTreeController` and must distinguish user cancellation from timeout in terminal output. On Windows, execution uses an ASCII start-gate wrapper with UTF-8 command payload to preserve non-ASCII arguments, and reports `exit_code` on natural completion. The wrapper invokes its helpers (`chcp.com`, `ping.exe`) by absolute path from `%SystemRoot%\System32\` so it does not depend on the child `PATH`, and resets `%errorlevel%` to 0 via `(call )` immediately before delegating to the payload so wrapper mechanics never leak into command exit status.

## Schedule Tool Boundary

- `schedule_task` is the only model surface over schedules. Its actions are `create`, `list`, `cancel`, `update`, `pause`, `resume`, and `run_now`; `create` and `update` accept an optional `name`, where a blank value means "absent".
- The tool never writes a schedule row itself: pause, resume, and run-now delegate to `CronScheduler`'s control methods, and a settings edit reaches the repository only through `updateScheduleSettings`. An absent `name` forwards that method's omission sentinel, never `null`.
- Control is always called with `ScheduleAuthority.model`, so a model turn may mutate only a `model`-owned row of its own conversation. A `user`-owned row, a foreign conversation's row, or an unknown id is rejected before anything mutates.
- The owner kind belongs to the tool family, not the payload: a `user` value in the arguments has no reader, and only a device-owner command family produces `owner_kind='user'`.
- `run_now` records `trigger='manual'` and leaves `next_run_at`, `last_run_at`, `last_status`, and `enabled` untouched. It never resumes a paused schedule.
- `resume` of an expired `once`, and `resume` or `run_now` of a model-owned schedule whose owning conversation is gone, surface as the stable message prefixes `schedule_expired` and `schedule_orphaned`. `ToolResultErrorCode` is transport-wide and never gains schedule-specific members.
- `list` is device-wide and shows each row's owner kind with its owning conversation or `device`, its `enabled` state, and its consecutive-failure count, bounded at `defaultListCap` with an explicit truncation note.

## Image Processing Boundary
- `capabilities/image/image_policy.dart` is the sole owner of image byte, pixel, edge, base64, detail, timeout, concurrency, and encoder limits; `capabilities/image/image_media_accounting.dart` owns the shared image pricing constants/formula and bounded encoded-media classification delegated to by token estimators.
- Accept image types from verified PNG/JPEG/WebP magic bytes and decoder metadata, never filenames or caller MIME claims; animated, multi-frame, corrupt, deceptive, and over-limit input fails closed.
- `capabilities/image/image_preparation.dart` is the sole preparation owner shared by verified user attachments and `view_image`/`system_screenshot`: verified bytes → immutable `PreparedImage` (bytes, normalized MIME, dimensions, base64, data URI) at `auto` detail, delegating conditional normalization to `ImageWorker`. Prepared `ToolImageBlock` replay uses `PreparedImage.fromCanonicalBlock` with the same cap and canonical-base64 check and never re-normalizes.
- GIF is wire-compatibility passthrough only for verified user GIF attachments with a valid signature within the 4 MiB base64-character cap; it never fabricates dimensions or a tool `ToolImageBlock` GIF MIME, and oversized GIF fails closed. Tool image input remains PNG/JPEG/WebP.
- Decode, resize, and encode only in killable isolates behind the shared FIFO concurrency bound. The image worker accepts and returns bytes in memory and must never create temporary files. Cancellation tokens reject queued work before permit acquisition and kill active isolates during spawn or processing, closing ports/timers and releasing the permit exactly once; cancellation propagates as `ImageProcessingCancelled`, never a policy failure or late result.
- `original` preserves verified source bytes. Other detail modes never enlarge and may pass compliant bytes unchanged; required normalization uses PNG for actual transparency and JPEG for opaque pixels.
- `view_image` is registered independently of provider capability only when a workspace or daemon-owned admitted-attachment scope exists. It accepts one local path, is explicitly restart-replay-safe, and returns safe text before an image block.
- When `ToolContext.imageSupport` is `RouteImageSupport.unsupported` or `RouteImageSupport.unknown` (including omitted context), every image-producing tool fails closed before attaching a pixel block: `ViewImageHandler` returns `executionFailed` before isolate decoding, and `ScreenshotTool` keeps its capture summary text-only, so non-image or unverified routes never accept a pixel-bearing history entry that would fail downstream; test fixtures validating path, permission, or scope boundaries pass an explicit `ToolContext` with `RouteImageSupport.supported`.
- `ScreenshotTool` always saves the raw capture to `Downloads/AgentScreenshots` and reports that path in its summary, independent of model attachment. Its image block comes only from the shared image preparation owner under the same policy limits, and a rejected, oversized, or undecodable capture degrades to a text-only success result instead of throwing.
- Workspace targets use `WorkspacePathResolver`; canonical external targets use the existing `PermissionManager` approval owner before stat or byte read. Attachment authority is exact-file and session-scoped, never workspace/full-access authority, and private attachment paths must not enter generic turn metadata.
