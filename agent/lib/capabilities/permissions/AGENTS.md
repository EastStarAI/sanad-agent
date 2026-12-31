# Capability Permissions Contract

## Scope
This contract applies to `agent/lib/capabilities/permissions/`.

## Policy Ownership
- `PermissionManager` is the sole authority for sensitive runtime and platform-tool approval enforcement.
- UI and transports may present and return decisions but cannot bypass policy or own grant caches.
- Persist workspace policy through the dedicated store and keep permission origin/scope explicit.
- Apply approval grants at once, session, and workspace scope. A `shell_execute` approval key includes the sorted requested secret names, so a grant never extends to secrets it was not given for. A denial rejects only the current invocation and never creates a durable or session-wide deny rule; explicit workspace policy deny entries remain authoritative configuration.
- External workspace-file grants are keyed by tool plus canonical target path. Keep original arguments in the durable checkpoint for resume, but expose only sanitized action/path details in the permission payload.
- A session has at most one unresolved interactive permission request. Concurrent authorization checks queue FIFO per session and re-evaluate current policy when they reach the front; different sessions remain independent.

## Durable Suspension
- Write a durable suspended checkpoint before a sensitive tool call waits for user approval.
- Persist enough session, request, run, generation, tool-call, tool, argument, origin, and policy context to redisplay and resume safely.
- The live or restored response claims the checkpoint from `awaiting_permission` to `decision_ready` and stores its sanitized resolved decision in the same conditional write, so exactly one responder wins. A secret request's claim stores `not_saved` and is updated to `stored` only after the vault commit succeeds; the claim never says `stored` before the write. An allowed call marks `executing_tool` before its side effect; a denial leaves the stored refusal in `decision_ready`. No current writer produces `approved` or `denied`; startup retires those legacy rows.
- In-memory waiters are projections; restart recovery falls back to durable checkpoint ownership.

## Resume
- Reapply the persisted decision before invoking the gated tool during resume.
- One identity rule governs the answer to a waiting ask, in one place: the waiting call's identity is its session, call, tool, hash of all arguments, canonical execution root (a known no-root state for a conversation without a project folder, never equal to a real root), and for a tool with a working directory its resolved directory found the way that tool resolves it; it is captured at the ask and computed again when the answer is used. A given root that cannot be resolved stays unknown; shell_execute without a root stays unknown.
- A different, unknown or older-request identity asks again, authorizes nothing and stores no scope; never fall back to a parent or display path. An answer without a root is used once after a restart and a workspace choice falls back to the session as in the ordinary path.
- Only an equal identity resolves everything that needs await first (a policy resolution awaits every binding before reading any row), then without any await in between reads the applicable session and workspace denials, stops on a denial, otherwise spends the answer once and stores any broader workspace or session choice through the same decision owner as the live path.
- Resume through the normal runtime and canonical platform path; do not create an ad-hoc execution or delivery side channel.
- Denial and late/already-resolved responses remain authoritative and must not execute the tool.

## Policy Authority
- Workspace permission mode, execution mode, host discovery policy, and durable grants live only in the Agent state database (`WorkspaceSecurityPolicyRepository` behind `WorkspacePolicyStore`), keyed by registered workspace UUID or a validated `exec_root:` key. Policy stays with the workspace id across relocation.
- Derive the governing policy only from the validated tool root (`WorkspacePolicyStore.resolveForRoot`), never from workspace display metadata: the innermost containing registered workspace owns writes, else the root's `exec_root:` key, and every containing scope combines most restrictively.
- Never read, seed from, or write policy in a workspace settings document — the Home-owned `<SANAD_HOME>/workspaces/<workspace-id>/settings.json` or the previous `<workspace>/.sanad/settings.json` — or in any other model-writable file. The settings owner reads the previous location once for its own settings migration, and that migration never yields policy.
- Tool-group availability is not approval policy and has its own owner (`capabilities/registry/tool_group_store.dart`, block `tool_groups` of that same settings document). It may only narrow which tools a turn assembles and may never widen approval: a group that is switched on grants no permission, and no other reader of that block may treat it as a grant.
- Authority is `CommandAuthority`, derived by transport ingress and stamped into payloads and turn metadata; payload content can never raise it. Every authenticated client transport (loopback Local Gateway, Cloud Gateway relay, in-process CLI) is `owner`; any other transport is `unverified` and fails closed. Widening any policy axis requires `owner`; narrowing does not. A non-owner turn loses approval keys, a client-supplied `workspace` map, and cannot supply a raw filesystem root (`execution_root`, `workspace_path`, or a path-shaped `workspace_id`); it may name only a registered workspace.
- Turn-level `allow_all_tools` bypasses approval only on an `owner` turn. Session metadata `permission_mode` grants nothing. Explicit workspace deny entries win over every bypass.
- Policy writes are compare-and-swap on `revision`; unknown stored values resolve to the restrictive posture. Schema changes to the policy table are additive only.
- `ProcessEnvironmentPolicy` is the single owner of model-requested child environments. It removes Sanad credentials derived from the provider registry and `Config`, never strips developer variables by suffix, and rejects protected overrides by key without logging values. User secrets enter a child environment only as the explicit per-call `secretEnvironment`, rejected only for protected operator keys, so a stored provider- or config-named secret (for example `GROQ_API_KEY`, whose value comes only from the vault after the inherited copy was removed) is injected while a model override of that name stays rejected; there is no default or wildcard injection.

- A refusal (user denial, session or workspace deny) raises `ToolPermissionDeniedException`; the tool result records the typed `permission_denied` code so clients render it as not run.

## Safety
- Never log raw sensitive arguments, decisions containing secrets, or recovered payload text.
- Platform-provided tools retain platform execution target and cannot be converted into local execution by approval.
