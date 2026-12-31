---
title: "Execution Trust and Permission Authority"
description: "Transport-derived command authority, daemon-private workspace policy, child-process environment policy, Direct/Protected backends, host discovery, project .env redaction, the Agent secret vault, and user secrets."
---

# Execution Trust and Permission Authority

Owner: Plan 83 (§10: Plan 84). This page describes who may decide workspace security policy, where that policy is stored, what a model-requested child process inherits, where commands run, and which values never reach a model-visible result.

## 1. Authority comes from the transport

Every command and turn carries a daemon-derived `CommandAuthority`. User decision (2026-10-21): the authenticated cloud client is as trusted as the local client.

| Transport | Authority |
|---|---|
| Authenticated loopback Local Gateway (owner-only token in Sanad Home) | `owner` |
| Authenticated Cloud Gateway relay (socket registered with the key-bound Device Credential) | `owner` |
| In-process CLI (standalone runtime, terminal `CliPlatform`) | `owner` |
| Remote CLI relay (`device.cli.execute`) | the relay command's own authority |
| Any other or unauthenticated transport (mixin default) | `unverified` |

- Ingress (`SanadGatewayBehavior.handleIncomingCommand` and `handleIncomingProtocolEvent`) overwrites the reserved `command_authority` payload field. An owner transport honours a sender's request for `unverified`; no sender can raise it. Any other spelling reads as `unverified`.
- Turn translation applies the same stamp to turn metadata and removes `allow_all_tools` and `permission_mode` from non-owner turns. The orchestrator records each turn's own authority so a merged session can never carry an older stamp.
- Repository content is never authority, whichever client is connected.

## 2. Policy is daemon-private

`workspace_security_policies` in the Agent state database is the only source of workspace security policy. `WorkspaceSecurityPolicyRepository` owns it; `WorkspacePolicyStore` is the facade.

| Column | Meaning |
|---|---|
| `workspace_id` | Registered workspace UUID, or `exec_root:<validated root>` for an isolated execution root |
| `canonical_path` | Root the row was recorded for |
| `permission_mode` | `default` or `full_access` |
| `execution_mode` | `direct` or `protected` |
| `host_discovery_policy` | `owner_only` or `disabled` |
| `permissions_json` | Durable workspace-scope allow/deny decisions |
| `revision` | Monotonic compare-and-swap revision, `0` means no stored row |

- Removing a workspace deletes its policy row (modes and grants) in the same transaction as the workspace record; re-adding the folder registers a new id and starts from clean defaults. Registration never reuses a removed id. `exec_root:` rows belong to their root and are kept.
- Policy stays with the workspace id across relocation, so restrictions are never silently reset; `canonical_path` is refreshed on the next write. Revisions stay monotonic.
- The governing policy is derived only from the validated tool root (`execution_root` when set, else the registered workspace path), never from workspace display metadata. The innermost registered workspace containing the root owns writes (durable grants), else the root's `exec_root:` key. Every containing registered workspace, plus the root's own `exec_root:` row when one exists, combines most restrictively: Full Access only when all grant it, Protected or disabled discovery when any requires it, denies from all scopes, allows only from the owning scope. Records of the same folder under different stored spellings (the daemon can register a session's raw path again at start-up) count as one scope: they share grants, the owning key is the lowest id, and only records with a stored policy combine, so an automatically created duplicate cannot cancel the owner's choice.
- Clean defaults: `default` permission, `direct` execution, `owner_only` discovery, no grants.
- Unknown stored values resolve to the restrictive posture (`protected`, `disabled`, `default`); a corrupt grant list grants nothing.
- A workspace settings document is never read, seeded from, or written as policy: not the Home-owned `<SANAD_HOME>/workspaces/<workspace-id>/settings.json` and not the previous `<workspace>/.sanad/settings.json`. Legacy permission fields there are ignored and left untouched. There is no permission migration; the settings owner reads the previous folder once for its own settings migration, and that migration never yields policy. SessionStart hooks are user configuration, never security policy: they are read only from the Home-owned general and workspace settings documents, never from the project folder, and the legacy migration drops project hooks.
- The table is additive. An older Agent on the same Sanad Home ignores it; no column is renamed or dropped.

### Mutation rules

- `workspace.set_permission_mode` is the only workspace-policy mutation command. It accepts any of `permission_mode`, `execution_mode`, `host_discovery_policy` and an optional `expected_revision`.
- `set_session_permission_mode` is the only session-authority mutation command. It takes `session_id` and `permission_mode` (`default` or `full_access`), writes the session's own `allow_all_tools` and `permission_mode` metadata, and republishes the complete session payload as `session_updated` (workspace identity plus `permission_mode` and `metadata`). It never rewrites the session's targeting, and `full_access` requires `owner`; a downgrade is always accepted. Owner decision 2026-11-05: a session started with `sanad run --allow-all-tools` therefore loses or regains its authority for real, instead of the Client rendering a display-only downgrade while the Agent keeps auto-approving.
- Widening any axis (`default -> full_access`, `protected -> direct`, `disabled -> owner_only`) requires `owner`, which every authenticated client transport has, local or cloud. Narrowing is always accepted.
- Unknown values, a malformed revision, or an empty mutation fail with `invalid_request` and write nothing.
- Typed error codes: `invalid_request`, `permission_denied`, `stale_revision` (with `current_revision`), `workspace_not_found`, `workspace_unavailable`, `policy_update_failed`. Error messages never echo exception text.
- A successful change broadcasts `workspace.policy_changed` with the policy projection; responses to the caller also include `workspaceId` and `canWiden`. The projection includes the durable command allow and deny lists (for example `shell_execute::<command>`). With every authenticated client trusted as the owner this is accepted: the lists reach only the owner's Sanad clients and never contain secret values.
- `PermissionManager` writes a workspace-scope approval only after the winning decision. When the workspace is not registered, the decision falls back to session scope.
- One identity rule governs an answered ask applied during resume, in one place: the waiting call's identity is its session, call, tool, hash of all arguments, canonical execution root (a known no-root state for a conversation without a project folder, never equal to a real root), and for a tool with a working directory its resolved directory found the way that tool resolves it, captured at the ask and computed again when the answer is used. A different, unknown or older-request identity (including without it), a given root that cannot be resolved, or shell_execute without a root asks again instead of allowing and stores no scope. Only an equal identity resolves everything that needs await first (a policy resolution awaits every binding before reading any row); then without any await in between it reads the applicable session and workspace denials, stops on a denial, otherwise spends the answer once and stores any broader workspace or session choice through the same decision owner as the live path; without a root that choice falls back to the session.

### Approval bypass

- Workspace `full_access` skips prompts; explicit workspace `deny` entries still win.
- Turn-level `allow_all_tools` is honoured only on an `owner` turn. Only the CLI sends it as a turn (`sanad run --allow-all-tools`, locally or through the remote CLI relay); a Sanad Client changes the same durable session authority through `set_session_permission_mode` instead of stamping its own turns. Session metadata `permission_mode` never grants anything on its own.
- `allow_all_tools` is durable session authority, not a per-turn flag. A turn that omits it inherits the value stored on the session, so a Client message into a `sanad run --allow-all-tools` session keeps the session's terminal and workspace permissions at the same execution root and prompts for nothing. A turn that states the key is authoritative, and the stored `permission_mode` always matches it (`full_access` or `default_mode`).
- The approval bypass above covers ordinary tool approvals only. Server-initiated MCP elicitation follows [MCP Server Configuration](mcp_server_configuration.md): only the stored workspace `full_access` policy auto-accepts a zero-field confirmation with empty content; a form with fields always prompts, and session- or turn-level `allow_all_tools` never triggers elicitation auto-accept. The explicit `sanad run --allow-all-tools` CLI path accepts only zero-field confirmations with explicit empty content and leaves field forms pending.

## 3. Child-process environment

`ProcessEnvironmentPolicy` is the single owner of the environment handed to model-requested commands and configured SessionStart hook commands.

- Direct Developer starts from the inherited operator environment so `PATH`, SDK roots, caches, SSH agent, Docker and cloud selectors, proxies and CA roots keep working.
- It removes credentials Sanad reads for itself: every provider registry `envApiKeyName` plus `LLM_API_KEY` and `SERPER_API_KEY`. Matching is case-insensitive.
- Everything else in the operator environment is inherited unchanged, including credentials the operator holds for other tools (for example another agent's token): only names Sanad itself reads are removed. A Direct shell therefore sees the same environment as the operator's terminal minus Sanad's own credentials.
- It keeps `SANAD_HOME` and the `SANAD_DEV_*` runtime markers: they are routing identity, not credentials, and `sanad-dev restart agent` from a shell needs them.
- Request overrides can never set `PATH`, `PATHEXT`, `COMSPEC`, identity and temp variables, interpreter start-up hooks, Git transport hooks, trust roots, proxies, or anything prefixed `LD_`, `DYLD_` or `SANAD_`, and can never reintroduce a Sanad credential. A rejection is logged by key and reason only.
- User secrets (§10) are added only when the call names them in `secrets`; the default is none. They follow the same protected-key rule as request overrides.
- Children are spawned with `includeParentEnvironment: false`; the policy-built map is the whole environment. Without it Dart merges the daemon environment, and every credential, back in.
- Backend-generated values (`GIT_TERMINAL_PROMPT`, `GCM_INTERACTIVE`, `SSH_ASKPASS_REQUIRE`, `SANAD_REQUESTER_SESSION_ID`, `SANAD_REQUESTER_TOOL_CALL_ID`) are added after the policy.
- Configured SessionStart hook commands use `ChildProcessPurpose.hook`: the same inherited operator environment with the same Sanad credential removal, never user secrets or request overrides. They are not model-requested tool calls and carry no tool approval; only the command the user configured in Home-owned settings launches, with its own process tree, timeout, cancellation, and no parent-environment merge. Its stdout is parsed into bounded hook output and never enters logs.
- Other spawns keep their own owners: MCP stdio starts through `StrictStdioClientTransport` with exactly its allowlist (`PATH`, `HOME`, user, locale, `TMPDIR`, proxies, CA roots, and the Windows system variables) plus server-owned values; supervisor restart and update installers relaunch Sanad itself; automation helpers run fixed system binaries without model input.

## 4. Where commands run

`ShellExecuteTool` owns the schema, the workspace boundary and the permission check, then hands a `ShellCommandRequest` to the backend that `ExecutionBackendResolver` selects from the policy at that execution.

- `DirectExecutionBackend` keeps the host-native command semantics, process-group ownership, bounded output, timeout and cancellation behaviour. On Windows, it generates a pure-ASCII start-gate wrapper (`command.cmd`) that switches the console code page to 65001 (`%SystemRoot%\System32\chcp.com 65001>nul 2>&1`) and calls the command from a separate UTF-8 payload file (`payload.cmd`), ensuring non-ASCII (e.g. Arabic) arguments reach child processes without code-page corruption. The wrapper invokes its helpers (`chcp.com`, `ping.exe`) by absolute path from `%SystemRoot%\System32\` so it does not depend on the child `PATH`, and resets `%errorlevel%` to 0 via `(call )` immediately before calling the payload so wrapper operations never leak into the reported command exit status. On natural process exit, the result payload additively exposes the numeric `exit_code` alongside `duration_ms` and `output`.
- The backend is resolved before approval. A backend that will not run the command (`runsCommands: false`) answers without a permission prompt and without recording a durable grant.
- An unreadable policy yields a typed `policy_unavailable` refusal (`executionFailed`); it never falls back to Direct and never echoes the error.
- `ProtectedExecutionBackend` always fails closed in this release (user decision 2026-10-21: accepted until a real isolated backend exists): no isolated backend ships, the command is not run, and the host is never used as a fallback. The result is typed `permissionDenied` with `terminal_reason: protected_backend_unavailable`.
- A policy change applies to the next command of the same session. A command already running keeps its backend. Nothing is replayed.
- The working directory must be the canonical root or inside it; a sibling root that merely shares a name prefix is rejected.

## 5. Host capability discovery

`host_capability_discovery` reports whether named executables exist on the inherited `PATH`. It never runs a binary, never starts a shell, never lists directories, and never returns `PATH` or any other environment value. Names must be bare (`^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$`); Windows lookups follow `PATHEXT`.

The catalog adds it only when all hold:

1. the turn has a workspace policy scope;
2. the turn carries stamped `owner` authority;
3. policy is `owner_only`;
4. no tool in the turn already reaches the host `PATH` (a Direct shell does).

So it normally appears only in a Protected owner session. There is no prompt text or stub about it, and Full Access does not override `disabled`.

## 6. Project `.env` files

`file_read` and `search_grep` redact values of project environment files (`.env`, `.envrc`, `.env.*`, `*.env`) while keeping names, comments and line structure. Only exact template names (`.env.example`, `.env.sample`, `.env.template`, `.env.dist`, `.env.defaults`) stay readable; `.env.example.local` and similar hold real values. A quoted value spanning lines is redacted on every line, including PEM and base64 lines; other shell lines in `.envrc` are redacted whole. `search_grep` matches against the redacted text, so it cannot confirm a secret value exists. Processes started in the workspace still open the file directly.

## 7. Client

- Full Access shows `FullAccessConfirmationDialog` once on `default -> full_access`; turning it off never prompts and no banner persists. All copy is localized (en, ar).
- The permission-mode picker renders the mode the Agent enforces. A session's own `allow_all_tools`/`permission_mode` metadata outranks the workspace policy, and a mode change sends `workspace.set_permission_mode` plus `set_session_permission_mode` for the selected session, so a session started with `sanad run --allow-all-tools` really gains or loses its authority. The picker appears only for a session with a bound workspace (including `exec_root:<root>`); a session whose targeting resolves to no path keeps it hidden rather than borrowing another workspace's mode, and its tooltip names the session's execution path.
- The picker never decides "nothing changed" from its own copy. A Client copy can be stale, so selecting a mode always sends the command; the Agent applies it idempotently (an unchanged mode still rewrites the same pair) and answers with the durable mode, which repairs the chip. Skipping the send on an "already selected" mode is what turns the owner's choice into a silent no-op.
- Every `session_updated` states the permission pair the Agent enforces. The Agent builds each one from the session's durable row and metadata at emit time (`allow_all_tools` as a bool plus `permission_mode`), so a title refresh, a route/preference change, and a permission change all carry the same authority. A payload can therefore never describe an older mode than the stored one, and a Client that applies any session event converges on the durable mode. Client-side metadata overrides can add fields but never replace the stored permission pair.
- The conversation Full Access toggle sends `workspace.set_permission_mode` through `WorkspaceSecurityClient` (`DeviceCommandClient`, explicit device) with the policy revision last read or broadcast; a rejection keeps the Agent's state and shows its reason.
- Every stored policy change, including a recorded workspace grant, is announced once by `WorkspacePolicyStore` through `WorkspacePolicyAnnouncer` (`workspace.policy_changed` with the new revision), so clients never keep a stale revision. If a toggle still hits `stale_revision`, the client re-reads the policy and retries once; a remaining failure shows a localized message. Device command rejections log their typed code, never content.
- Every authenticated client (local or cloud) receives `canWiden: true`, so owner-only widening is available everywhere.
- Workspace Settings > Overview shows `WorkspaceSecurityCard` through `WorkspaceSecurityClient` (`DeviceCommandClient`, explicit device). It sends only the changed axis with the revision on screen, disables choices the Agent reports it would reject (`canWiden: false`), and reloads Agent truth after any rejection.
- A call that never ran shows in the timeline as "Not run" (localized) with the muted block icon, never as "Ran": a user or policy denial of any tool (the Agent raises `ToolPermissionDeniedException`, recorded with the typed `permission_denied` code, which the live `tool_result` and the `get_session_history` `tool_result` row both carry as `errorCode`; the durable resume path records it too), and a shell call refused before running (`protected_backend_unavailable`, `policy_unavailable`).
- The Client never stores policy as authority.

## 8. Known limits

- Direct Developer shares the operating-system account. A shell command can still read files that account can read, including project `.env` files; Full Access copy states this. Shell output is not redacted.
- Protected execution has no backend yet, so selecting it disables shell commands for that workspace.
- `file_edit` on a `.env` file can still act as a value oracle.
- An older Agent on the same Sanad Home ignores the policy table and still honours a repository's `.sanad/settings.json` `full_access`, and after the vault migration it no longer finds provider or MCP secrets.
- A remote-chosen `execution_root` such as `$HOME` or `~/.sanad` is a valid tool root. In Full Access it gives approval-free file access there, which is accepted (user decision 2026-10-21: roots are not restricted in Full Access). Follow-up proposal, no code: outside Full Access, require approval for a root that is not inside a registered workspace.
- The vault cache sees another process's write within the daemon's two-second generation poll. A CLI that switches Home after start-up without reopening the vault uses the legacy file store for that Home.
- Client secure credential storage (Task 83d) is not implemented.

## 9. Agent secret vault

Provider credentials and MCP secrets live in `AgentSecretStore` (macOS Keychain, Windows DPAPI, Linux Secret Service, or the Linux headless owner-only fallback, which is not encryption), owned by `SecretVaults`.

- Namespaces: `providers:<instance id>` (JSON `SecretRecord`), `mcp:<mcp-secret:// reference>` and `custom:<NAME>` (user secrets, Plan 84, see §10), each with a `<prefix>index` list. `AgentSecretNamespaces` also reserves `agent:auth:`. `custom:` has no legacy file and is never migrated from one.
- Reads come from a cache loaded when the vault opens. Writes are verified by read-back, then committed to the index under a cross-process file lock, and a generation marker in Sanad Home tells other processes to reload (the daemon polls it every two seconds).
- The daemon opens the vault at start-up **without waiting for it** (`SecretVaults.beginOpen()`), and the CLI opens it only for a command that can read or write a secret (`SanadCommandRunner.requiresSecretVault`, per subcommand), always for the selected Home: the CLI entry applies `--home` before it opens the vault (Task 126), so a command aimed at another Home never migrates the default Home. A gateway command such as `session list` never opens it, because opening reads the owner indexes and the OS may answer with an interactive authorization dialog instead of data (see [Sanad CLI Architecture](sanad_cli_architecture.md) §3.1). `sanad run` defers the decision instead of inheriting it: a gateway run reads no secret and never opens the vault, while the in-process runtime opens it itself when it needs a provider key, and that open clears the skip flag so the runtime can still write. A process that skips the vault can never write a provider secret: the plaintext `SecureFileSecretStore` refuses mutations with `plaintext_fallback_blocked`. Opening migrates `provider_secrets.json` and `mcp_secrets.json`: entries not yet in the vault are written and verified, the index is committed, and only then is the file deleted. A failed migration keeps the file and its values readable (writes still go to the vault) and retries on the next open. A value already in the vault always wins over a legacy value.
- **No start waits on, or prompts for, the OS credential store.** Two rules, one per side of the boundary:
  - *Nothing on the startup path blocks on it.* `beginOpen()` returns the instance immediately in `opening`, and `ready` completes when the store answers. The daemon therefore prints its banner, binds the local gateway, restores durable state, and answers `/health` while a Keychain query, a locked Secret Service collection, or a competing `secret_vault.lock` holder is still outstanding. A secret read or write in that window fails with `vault_not_ready` instead of reporting a value as absent, `AuthManager.initialize()` gates its Device Credential read on `readyWithin(secretVaultStartupReadyDeadline)` and degrades to "unknown credential" when the deadline passes, and `ProviderCredentialResolver` reports `vault_not_ready` rather than "no key" (a caller that can wait uses `resolveAwaitingVault`).
  - *No daemon ever prompts.* `SecretVaultPolicy.daemonEntryDecision` is `forbidden` with the dedicated evidence code `daemon_background`, applied at `bin/daemon.dart` and at the CLI's daemon-dispatch site, and a daemon dispatch opens no vault at all in the CLI process (`SanadCommandRunner.entryOpensSecretVault`). The one path that may prompt is the explicit grant `sanad vault authorize` (terminal-only, interactive, value-free): it is exempt from the entry open and opens the vault itself, after validating its arguments, so `sanad vault`, `sanad vault --help`, `--json`, and a piped invocation never start a dialog. A Client "Grant access" action that spawns a short-lived prompt-allowed helper is a follow-up, not implemented.
- The vault reports three states, not two: `opening`, `available`, `unavailable` (`SecretVaults.status`/`statusLabel`). `/health` publishes all three in `secret_vault` with `secret_vault_reason`, so "not answered yet" never reads as "closed".
- macOS ACL authorization is a code-identity check on the calling binary, not on the interpreter: items created by one Agent build (or by the FVM `dartvm` a source checkout ran) demand an interactive dialog from a different build. Who may start that dialog is decided once per process by `SecretVaultPolicy` from explicit evidence: an interactive CLI and the explicit grant keep it, while the daemon (`daemon_background`), `--json`/`--quiet`, `--child-process`, a non-terminal stdin or stdout, or a spawner declaration forbid it. Only a process that forbids interaction attaches an `LAContext` with `interactionNotAllowed` (through `kSecUseAuthenticationContext`, the supported replacement for the deprecated `kSecUseAuthenticationUI`) and switches the legacy file keychain off; `errSecInteractionNotAllowed`, `errSecInteractionRequired`, `errSecAuthFailed`, and `errSecUserCanceled` then close the vault with distinct reason codes (`interaction_forbidden`/`interaction_required`, `authorization_denied`, `authorization_canceled`) instead of blocking the process.
- The `Waiting for macOS Keychain approval for …` notice belongs to the interactive path only. `SecretVaultNotice` owns it: it is written once per process, only when the process may show the dialog, through an injectable sink. A process that forbids interaction prints nothing, because its read returns immediately with a reason code and no dialog exists to wait for. The notice never carries a value.
- **One honest line per start.** `SecretVaults.logStartupState()` logs exactly one line describing the current state: a WARNING naming what is unreadable, the reason code, and the recovery route (`sanad vault authorize`, no Keychain Access required) when the vault is closed, and an INFO line when it is available or still opening. Earlier recorded attempts are history: `drainStartupEvents()` replays `secret_vault_events.jsonl` at INFO, deduplicated, stamped `(recorded …)`, and never at the level that describes this start. A closed vault is deliberately not recorded, because every start observes it itself.
- A closed vault is reported, never buried: `sanad doctor` prints the reason code and the recovery steps (or `opening`), the daemon logs the one state line, and the local gateway `/health` payload carries `secret_vault: opening|available|unavailable` with `secret_vault_reason`. All of it is non-secret, and no path deletes a secret because the vault was closed.
- `AuthManager` no longer owns a second store: it uses the process's single `AgentSecretStore` (`getIt<AgentSecretStore>`, the vault's own backend), so one process performs one Keychain/DPAPI/Secret Service identity and one authorization decision. Cloud registration degrades exactly as before when the Device Credential cannot be read.
- Linux and Windows follow the same contract. `DBusLinuxSecretServiceClient` already sets `allowInteractiveAuthorization: false` and refuses a locked collection with a reason code, bounded by its 10-second D-Bus timeout; Windows DPAPI passes `CRYPTPROTECT_UI_FORBIDDEN` and cannot prompt at all. With the daemon policy forbidden and the open deferred, neither can put an unlock on the startup path.

- User decision 2026-10-21: deleting the legacy files is approved; downgrade compatibility is not required. An older Agent on the same Home loses those secrets.
- Test isolation: under the Dart test runner the vault refuses to open without explicit state isolation or for the real default Home, and the test runner and `SANAD_E2E_TEST_MODE=true` processes use the owner-only file store instead of the OS credential vault. E2E mode selects that store only for temporary roots: it refuses the real default Home and a state root that is not separate from the identity Home.
- An unavailable vault keeps legacy values readable and rejects writes with `AgentSecretStoreUnavailable`; it never writes plaintext.
- Vault lifecycle history (migration counts, a failed verification, an unreadable legacy file) is appended to the owner-only `secret_vault_events.jsonl` in Sanad Home, because the CLI has no agent log and the vault may open before a process logs. The daemon replays and clears the file at INFO after logging starts. Events carry namespaces and counts only. A closed vault is not recorded: it is current state and is reported by the start that observes it.

## 10. User secrets (Plan 84)

User secrets are credentials the user enters for the Agent to use in commands (for example a database password). They live only in the vault's `custom:` namespace, owned by `UserSecretVault`, keyed by their environment variable name.

### Names

A name matches `^[A-Za-z_][A-Za-z0-9_]{0,63}$` and must not be a protected operator variable (`ChildProcessSecurityContract.isProtectedOperatorKey`), so `PATH`, `LD_*`, `SANAD_*` or `GIT_SSH_COMMAND` can never be stored or injected. A provider or config credential name (`GROQ_API_KEY`, `OPENAI_API_KEY`, `LLM_API_KEY`, …) is accepted everywhere a user secret is named — save, acquire, use in `shell_execute`, delete, and the protocol commands — because the value comes only from the vault's `custom:` namespace: Sanad's own credentials are removed from the inherited child environment first, a name absent from the vault stays `secret_not_found` before the command runs, and a model request override of the same name is still rejected as a dangerous override. A stored value therefore wins over an inherited namesake, and no command without the secret in its `secrets` list ever sees one.

### Injection into a command

- `shell_execute` accepts an optional `secrets` list of at most 16 names. Exactly those names are injected into that one child process. A call without `secrets` gets no user secret: there is no default, wildcard, workspace-wide or session-wide injection.
- Injection requires a turn with stamped `owner` authority; otherwise the call is refused as `permission_denied` (`terminal_reason: secret_authority_required`) and the command does not run.
- An unknown name fails as `not_found` (`terminal_reason: secret_not_found`) before approval, and the command does not run. A malformed or reserved name is invalid input.
- The approval key of a call with secrets is `shell_execute::<command>::secrets=<sorted names>`, so a grant for a command without secrets never covers the same command with secrets, and the permission prompt shows the names (never values).
- Every output the Direct backend reports (progress checkpoints, final, partial, timeout and error output) has each injected value replaced by `[REDACTED:<NAME>]` before it becomes a tool result, history row, request dump or client timeline entry. Only verbatim echoes are caught.

### Acquisition

- `system_secrets` is the single owner-only secret tool and takes `action`: `list | request | save | delete`. It is offered, and runs, only on an `owner` turn. The `request` action takes a `reason` (at most 500 characters) and 1 to 10 `fields` (`name`, `label`, optional `description`, `masked` default true, `required` default true). Names are validated as above and must be unique. `request` fails without prompting when the vault is unavailable.
- The call suspends like `system_ask_user`: a durable checkpoint (tool name, fields, reason, and `replaces` for names already stored, never values) is written first, then `tool.permission_request` reaches the Client. The pending checkpoint and request payload keep the Plan 84 `tool_name: system_request_secret` so existing Clients, older phone apps and checkpoints saved before `system_secrets` keep working.
- The Client answers with `tool_permission_response` carrying `secret_values` (`{NAME: value}`) to save, or `allowed: false` to skip. `PlatformRuntimeBridge` accepts it only when the ingress stamped `owner` authority (`PERMISSION_DENIED` otherwise), refuses `answer`, unrequested names, non-text or oversized values and missing required values (`INVALID_SECRET_VALUES`), and in every refusal keeps the request pending and logs the code only.
- `SecretAcquisition` prepares a value-free `{allowed, secret_outcome: not_saved|stored|skipped|failed, secret_names}` decision. Its claim stores the sanitized decision as `not_saved` (no names) in `suspended_checkpoints.resolved_decision` before the vault write; only after the vault write commits does it become `stored` with the names and update the row on the live or restored path, while a vault refusal becomes `failed`. Only the sanitized decision is retained in memory, handed to the tool, or resumed after a restart, where `SuspendedResumeService` returns the same result instead of re-running the tool. A crash before the vault write, between the vault write and the result, or a vault failure resumes the honest result once without replaying the vault write: `not_saved`/`failed` reports `not_confirmed`/`failed` and asks the user again; a value never enters the checkpoint, database, log, or result. An elapsed wait deadline stays a cancellation: the checkpoint is deleted and the tool reports the cancelled answer. A stored decision that contradicts itself (a skip marker with `allowed: true`) is refused rather than authorized.
- The tool result is `{"status":"stored","secrets":[names]}`, `{"status":"skipped","fields":[names],"message":...}`, `{"status":"timed_out","fields":[names],"message":...}` (the wait's deadline elapsed before an answer), `{"status":"not_confirmed","message":...}` (unconfirmed after an interrupted secret submit) or `{"status":"failed","message":...}` (vault refused the write). `fields` names what was requested and is omitted when the request did not carry it. The timeout `fields` and stored `secrets` arrays are capped at 400 serialized characters, contain only whole names, and report any remaining count separately as `omitted_count`. Results never contain secret values. Re-entering a stored name replaces its value.
- Terminal clients do not collect secrets: `sanad run` never auto-approves a secret request and records `needs_input`, the REPL leaves it pending for the Sanad Client, and the in-process terminal platform skips it.

### Client

- `SecretRequestCard` (waiting card at the end of the conversation scroll and inline in the Background tasks Waiting section, en/ar) uses the shared `WaitingCardFrame` and shows the model's reason, one input per field (masked fields hide the value, disable suggestions and autocorrect, and offer a show/hide toggle), a "Replaces the saved value" note for names in `replaces` and the vault notice after the fields, then Skip / Save to vault in reading order, with Save emphasised and no close X. Permission cards share the same frame and action style: Deny, Always allow (menu with Allow in this conversation / Allow in this workspace) and Allow once emphasised, with the optional deny comment revealed only when Deny asks for it.
- Save requires every required field and sends `secret_values` exactly as typed through `ConversationInputCubit.submitSecretRequest`; Skip sends a plain denial. A refused Save keeps those values only in the masked controllers, re-enables Save/Skip, and allows retry on the same card without reopening; accepted Save, Skip, and disposal clear the controllers. Values never enter Client state, caches, the timeline, logs, error text, or storage. Driver keys are listed in [Flutter VM Driver CLI QA](../qa_maintenance/flutter_vm_driver_cli_qa.md).
- The timeline shows the tool call (reason, field names and labels) and the value-free result.

### Listing, deletion and revocation

- `system_secrets` `action: list` returns the sorted names in `custom:` only; it never lists `providers:` or `mcp:` entries.
- `system_secrets` `action: delete` takes 1 to 16 names. It is sensitive (`permission_class: secret_management`) and asks the user every time, then reports `deleted` and `not_found`. Deletion removes the vault entry and its index id, so later calls naming it fail as `secret_not_found`. A command already running keeps the environment it started with.
- `system_secrets` `action: save` takes `name` and `value_file` only; an inline `value` parameter is removed and a call that still sends it is refused by the argument check without repeating the value. The file holds only the value. An absolute `value_file` path is used as it is (the system temporary folder is the normal place) and a relative path resolves from the workspace; a relative path without a workspace is a clear error. Links are resolved before the refusal of Sanad-owned paths, which applies to external files too: the workspace `.sanad` folder and the Sanad home are refused. Missing, non-regular, empty or larger-than-`UserSecretVault.maxValueLength` files are refused. After the approval the path is resolved again and must still resolve to the approved path, not be Sanad-owned and be a regular file; the file is read through a bounded handle for at most one byte over the limit, then one trailing line break is stripped, the value is validated with the vault rules, and stored. `save` is sensitive (`permission_class: secret_management`) and asks every time. The card shows `Save Secret`, the name, the full resolved file path, and `replaces` when the name exists; that one approval covers reading the file (no second card), and the approval key is `system_secrets::save::name=<name>::file=<resolved path>`, never a value. The approval arguments and checkpoint keep only `action`, `name` and `replaces`; a save restored while awaiting approval cannot recover its path or value and fails with a clear error so the model calls save again. The permission card has only key/value detail rows and no descriptive detail line, so no deletion note is added. After a successful store the tool deletes the file only when the approved, resolved path lies inside a system temporary folder (`Directory.systemTemp`, and `/tmp` on macOS and Linux); a link inside temp that resolves elsewhere is not deleted, nor its target, and any other file is never deleted. A failed store keeps the file. The result reports `file_deleted`; when only deletion fails, the secret is saved and a message states that the file remains. The `delete` card shows `Delete Secret` and the names, with key `system_secrets::delete::names=<sorted names>`: a grant for one secret covers neither another name nor its deletion. Both actions run without a card under a `full_access` workspace policy; `list` never asks and `request` shows the form in both modes.
- Task 140 adds a **device-owner** list, add/replace, and delete authority beside the model's tools. Both surfaces act on the same `custom:` namespace; the model's tools are unchanged by it.

### Device-owner listing and rotation (Task 140)

- The owner lists stored secrets with non-secret metadata: name, a user-authored description (at most 256 characters), the arrival source (`agent_request` through an acquisition card, `user` through this path), and the created/updated instants. The metadata lives in `user_secret_metadata`, never in the vault; see [the agent database schema](agent_database_schema.md) §3.6.
- Add and replace are one command. Replacing never shows the old value: the form starts empty and the write is a single verified vault write. There is **no reveal**, for the user, the model, or support.
- A submitted value that is empty, longer than `UserSecretVault.maxValueLength`, or a redaction sentinel (`[REDACTED:<NAME>]`) is refused as `invalid_secret_value`, on both the Client and the Agent. The sentinel rule exists because a mask shown in a log, a tool result, or the timeline must never be written back as the secret itself.
- Deletion requires an explicit confirmation and removes the vault entry and its metadata row together. A later command naming the deleted secret fails as `secret_not_found`.
- A verified vault write is never reported as a failure because metadata could not be recorded; the metadata row is repaired by the next list read, with `source = agent_request`, so a repair never claims the owner typed a value in.
- The list projection is structurally value-free: it has no value field, add and replace return metadata, delete returns an outcome, and no command, response, event, or error carries a stored value in either direction. The handler and the catalog log the name and the outcome only.
- The protocol commands (`secrets.list`, `secret.set`, `secret.delete`) require stamped `owner` authority (`command_authority: owner`); any unverified or model caller is refused as `permission_denied` and mutates nothing. Successful mutations broadcast `secrets.changed` (`{name, change: 'set'|'deleted'}`) to every connected client on every platform. See [User Secret Management Protocol](secret_management_protocol.md).

### Limits

- Redaction catches verbatim echoes only. A command that encodes, splits or transforms a value, or a value cut at an output truncation boundary, is not detected. Injection therefore stays behind the shell approval (or Full Access) and the owner check.
- In Full Access, a command naming secrets runs without a prompt, as any other command does.
- Secret values travel from the Client to the Agent inside `tool_permission_response`; for a cloud client that path is the TLS Cloud Gateway relay. Neither side logs payloads.
- If the daemon stops after a decision is claimed and before the vault write completes, the recovered decision still reports `stored`; the next use then fails as `secret_not_found` and the user can enter it again.

