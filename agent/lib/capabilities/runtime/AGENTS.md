# Capability Runtime Contract

## Scope
This contract applies to `agent/lib/capabilities/runtime/`.

## Per-Turn Assembly
- Build workspace-bound, MCP-bound, skill, web, and explicit platform tool context for every turn.
- `ExecutionTargetResolver` is the single resolution of a turn's execution target (`execution_root`, `exec_root:` identity, registered workspace path, then the session's persisted `execution_root`/`workspace_path` fallback). `LocalRuntimeCatalog` tools and `LocalRuntimeOrchestrator.buildRuntimeContext` both call it, so tools and the prompt, project instructions, and root skills always name the same root; readers must not resolve a second target of their own.
- `LocalRuntimeCatalog` remains the single per-turn assembler and the only place a turn's tool list is composed; it delegates each tool family to exactly one builder in `capabilities/runtime/tool_builders/` (`workspace_file_tools`, `web_tools`, `ask_user_tool`, `view_image_tool`, `generate_image_tool`, `secret_tools`, `platform_tool_specs`). `generate_image_tool` is gated by `Config.imageGenerationTrial` and a non-null `ImageGenerationBindingResolver` result; when either is absent the catalog adds no spec, so the default payload stays byte-identical. Builders return tool instances to the catalog and never register themselves, cache a turn, or become a second registry.
- The catalog appends the deferred-tool discovery bridges after the connector specs it defers, because the search description is read when the bridge registers.
- Tool names and JSON schemas are model-visible: a change to either is a contract change, and `test/capabilities/tool_schema_snapshot_test.dart` must move with it.
- The workspace- and attachment-scoped external-path approval gate has exactly one owner, `authorizeExternalWorkspacePath` in `workspace_file_tools.dart`; every tool that can reach a canonical path outside the selected workspace must pass through it, so approval key, permission class, and display arguments cannot diverge per tool.
- Do not cache mutable workspace/MCP catalogs across turns without an identity/fingerprint invalidation boundary.
- Preserve local tool source, execution target, approval, workspace, availability, and replay metadata.
- Every sensitive MCP tool executes through `PermissionManager` before `McpRuntimeManager`; denial prevents the server call, and once/session/workspace grants use the canonical approval owner.
- `LocalRuntimeCatalog` installs the bridge-backed elicitation presenter on its `McpRuntimeManager` and passes each MCP tool's `ToolContext` into `executeTool`, so a server-initiated elicitation is routed to the session that owns the active call. It shares the same `WorkspacePolicyStore` with `PermissionManager`, so the stored full-access zero-field exception resolves the same effective root policy.
- Return the assembled catalog to the engine; do not execute the model loop here.
- Catalog and runtime-context discovery emit bounded stage markers only through the active `TurnStageTrace`: `discovery_workspace`, `discovery_attachments`, `discovery_host`, `discovery_mcp`, `build_tools`, `context_instructions`, `context_skills`, and `build_runtime_context`. Fields are counts, characters, booleans, cache/result tokens, and durations only; workspace or attachment paths, instruction or skill text, and tool descriptions never enter markers, and discovery behavior is unchanged. `build_tools` also notes its duration as the `tools_mcp` preparation part through `notePreparationPart`, and the context builders note theirs as `instructions` and `skills`, so each part lands in `root_commit` while that phase is open and otherwise in `first_model_send`.

## Runtime Context
- `RuntimeContextBuilder` owns the engine context tier, not stable identity or volatile turn/date/provider metadata.
- Load closest workspace contracts first.
- Sanitize instruction content before prompt injection.
- Apply head-plus-tail truncation when instruction content exceeds budget.
- Omit tool inventories and per-turn timestamps from workspace context.
- Skill summaries and workspace instructions come from daemon-owned registries/files, never client discovery.
- Instruction file text is cached only when path, size, mode, microsecond modification time, and changed time are unchanged, in a bounded entry/character cache. Instruction candidates are checked directly side by side; `TurnDirectorySnapshot` lists each confirmed skill root at most once per turn and never lists ancestor directories, `HOME`, or `SANAD_HOME`. Discovery keeps the existing prompt bytes and order and sees changes, mode changes, replacements, additions, and removals on the next message.
- When no valid workspace is attached, emit one concise context sentence: the sentence referring only to project files, terminal commands, and file tools that are not offered, or—only when the turn's catalog really registered attachment tools (`RuntimeContextBuilder.hasAttachmentTools` over the built registry)—the attachment-limited sentence directing project-file and terminal requests to the upper-left workspace control.

## Workspace Services
- Use focused handlers for read, write, edit, glob, grep, and tree operations; do not recreate a monolithic workspace service. Migrated handlers own typed `executeResult` output and retain `execute` only as an exact text projection while the runtime catalog callback boundary remains textual.
- Resolve and canonicalize every workspace-tool path before host access. Internal paths execute directly; external paths require an explicit `PermissionManager` decision unless workspace policy is `full_access`, and authorization remains bound to the canonical target.
- `SanadOwnedPaths` is the single refusal owner for the workspace `.sanad` folder and the Sanad state home; the workspace file reader and a secret `save` value file both use it, and the secret file check also covers external paths and runs with no workspace.
- Recursive workspace search skips common generated/dependency trees and unreadable non-UTF-8 candidates rather than failing the entire query.
- Project environment files are redacted by `ProjectEnvRedactor` in every model-visible read and search projection; search matches the redacted text so it cannot confirm a value.
- The catalog adds `system_secrets` only for a turn with stamped `owner` authority. `system_ask_user` and the `request` action of `system_secrets` suspend through the shared `InteractiveUserInput` checkpoint owner (the secret form keeps the Plan 84 `system_request_secret` tool name in its checkpoint and request payload for existing Clients), which leaves an answered checkpoint for the tool result transaction to delete; only a cancelled unanswered wait uses its status-checked unresolved cleanup, while a wait ended by its task deadline settles through the same status-checked claim (`awaiting_permission` and no stored decision becomes `decision_ready` with the timed-out decision from `InteractiveRequestAnswer.timedOutDecision`) so a stop before delivery still resumes the timeout exactly once and a late answer cannot claim the row. The one secret tool may move to the background only for `request` and is restart-replay safe only for `list`.
- The catalog adds `host_capability_discovery` only for a workspace turn with stamped `owner` authority, an `owner_only` policy, and no tool that already reaches the host `PATH`; otherwise the schema is omitted entirely.
- Return host-root and parent navigation metadata for remote browsing rather than requiring client path inference.
- Missing execution-root and workspace-folder refusals share one typed `FolderMissingReason` thrown by `WorkspacePathResolver` and `LocalRuntimeOrchestrator.buildSessionMetadata`; resume checks classify that type instead of copying its message text.
- Workspace creation accepts explicit path and derives display name from basename when name is absent.

## Web Services
- Resolve provider choice and credentials from current `Config` for every execution so live settings mutations take effect.
- Do not capture mutable web-search configuration at service construction.
- Keep fetch/search result normalization and safety inside daemon runtime services.
