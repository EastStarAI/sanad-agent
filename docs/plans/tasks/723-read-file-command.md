---
title: "723: Agent - the bounded read-file-content command"
status: "in_progress"
current_gate: "G1"
remaining_estimate: "G1-G2 remain in 723 (split at G0)"
priority: "normal"
parent_plan: "../308-right-panel.md"
depends_on: "none"
base_branch: "plan/308-right-panel"
merge_into: "plan/308-right-panel"
size: M
weight: 5
estimate_time: "6h"
estimate_lines: 420
estimate_rationale: "M by files; weight 5 because it is a new content-readable boundary. If the G0 re-estimate reaches 8, split into a reader task and a command/transport task before writing."
reestimate_weight: 8
reestimate_time: "14h"
reestimate_lines: 900
reestimate_reason: "G0 evidence: two packages, the cited file chain, five red/green gates and a security, secrets, concurrency and protocol surface; the first estimate covered roughly half. Split into 723 (reader and policy) and 723b (command and transport)."
---

# 723 - Agent: the bounded read-file-content command

## Goal

One Client-addressable command that returns a workspace file as bounded text,
authorizing the caller (not the model) and enforcing one file-content policy.

## Locked decisions and scope

- Command `read_workspace_file`: `workspace_id`, workspace-relative `path`,
  `offset`, `limit`. Response: `content`, `size`, `modified_at`, `binary`,
  `redacted`, `truncated`, `next_offset`, `revision`, typed error.
- **Caller authority only.** The request must come from an authenticated caller
  allowed to use the target device and the active session; the workspace must be
  registered to that session and trusted. The model's permission mode neither
  grants nor blocks this command: no approval prompt is raised, no session state
  is mutated, and no external-root grant or full-access mode is inherited. No
  new policy engine.
- **Path identity.** Workspace-relative on the wire. Before bytes or metadata,
  a race-safe root-bound open of a regular file: refuse symlinks/reparse points,
  traversal, out-of-workspace paths, special files and protected Agent state.
  Where safe open or policy enforcement is unavailable, disable content reads.
- **Secrets.** Apply the shared `.env` redaction before paging; refuse known
  private-key and credential files. Filename rules alone are not a guarantee:
  content is never logged, persisted or published to history; replies are
  private and request-correlated.
- **Limits.** 10 MiB actual read ceiling, 2000 lines, 2000 chars/line, 50k output
  chars, a wire-byte cap, an Agent-side deadline and bounded concurrency; a
  timeout must not accumulate abandoned I/O.
- **Paging contract.** Zero-based logical-line offsets, strictly advancing next
  offsets, page truncation distinguished from clipped lines, a revision token
  that refuses mixed revisions. Negotiated support (or a proven old-Agent
  response); never fall back to a model turn or a local file.
- The model tool's output and directory listing behavior stay unchanged.

## Reference map at head (repository-relative)

- `agent/lib/interfaces/platforms/sanad_gateway/handlers/workspace_command_handler.dart:174` (add a branch; `:167-192` is tree admission, not content authorization).
- `agent/lib/interfaces/runtime/local_workspace_runtime_service.dart:300-310`.
- `agent/lib/interfaces/runtime/workspace_file_system_coordinator.dart:51,130`.
- `agent/lib/capabilities/runtime/workspace_tools/file_read_handler.dart:11-14,34-55,69-75,143-162`.
- `agent/lib/capabilities/runtime/tool_builders/workspace_file_tools.dart:42-75` - the model tool can pass an approved external root; this command must not inherit it.
- `agent/lib/capabilities/runtime/workspace_tools/project_env_redactor.dart:13-33`.
- `agent/lib/capabilities/permissions/workspace_policy.dart:81-89` - daemon-owned.
- `agent/lib/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart:214-215,338-344`.
- `agent/lib/interfaces/platforms/sanad_gateway/protocol/canonical_command_translator.dart:26`.
- `agent/lib/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart:572`.
- `agent/lib/interfaces/platforms/sanad_gateway/server_sanad_gateway_platform.dart:47`.
- `client/lib/features/conversations/data/transport/workspace_commands.dart:87-108`.
- `client/lib/features/conversations/data/transport/conversation_commands.dart:698-701`.
- `client/lib/features/conversations/data/clients/socket_conversation_client.dart:606`.
- `client/lib/features/conversations/data/repositories/socket_conversation_repository.dart:525`.
- `client/lib/features/conversations/data/repositories/conversation_cache_repository.dart:498`.

## G0 evidence and re-estimate

Confirmed at head (2026-12-22):

- **Model read path** - `file_read_handler.dart:11-14` owns the four limits (10 MiB, 2000 lines,
  2000 chars/line, 50k output chars); `:34-55` resolves through `WorkspacePathResolver`
  (canonicalize, then root check, plus an optional `authorizedExternalRoot`) before dispatching
  directory or file; `:69-75` stats, size-checks, binary-probes, reads the whole file and redacts
  only a project env file; `:143-162` extracts lines with the line/char/output caps. It returns a
  model-shaped `ToolExecutionResult`, and `workspace_file_tools.dart:42-75` feeds it the turn's
  approved external root, so the command cannot reuse it as is. Reuse means extracting one shared
  bounded-text owner (limits, line extraction, binary probe, redaction) that the model tool keeps
  using with identical output.
- **Credential/redaction surface** - `project_env_redactor.dart:13-33` is the only redactor: a
  name rule (`.env`, `.envrc`, `*.env`, `.env.*`; exact templates exempt) plus assignment
  redaction. Nothing refuses a private-key or credential file and nothing protects Agent state in
  the read path (no `id_rsa`/`PRIVATE KEY` handling exists in `agent/lib`). Filename rules alone
  stay insufficient: the command adds the refusal list and the protected-state check.
- **Tree admission is not content authorization** - `workspace_command_handler.dart:167-195`
  delegates to `local_workspace_runtime_service.dart:300-310` ->
  `workspace_file_system_coordinator.dart:51-100`; the only admission is
  `ManagedCommandAdmission.rejectManagedRemote`, which correlates the envelope device and
  request id and never checks the session's workspace or caller authority.
- **Workspace policy is daemon-owned, not a content policy** - `workspace_policy.dart` holds
  permission mode, execution mode, host discovery and tool allow/deny/ask; it has no
  file-content rule. The command gets one small policy owner of its own, not a policy engine.
  `WorkspacePolicyStore` already resolves a registered workspace id to its live root, which is
  the trust source to reuse instead of a second registry lookup.
- **Session identity** - `session_state.dart:23` stores `workspaceId`, which is either a
  registered workspace or `exec_root:<path>` (`session_workspace_scope.dart:14-27`); "registered
  to that session" must refuse the execution-root identity.
- **Wire** - a command's accepted name is its canonical event type
  (`canonical_command_translator.dart:13-20`) dispatched by the bridge switch
  (`sanad_protocol_bridge.dart:572-576`). An unknown command is silently ignored today
  (`sanad_protocol_bridge.dart:986-988`, `local_daemon_server_platform.dart:601`), so no old-Agent
  error reply can be relied on: support is negotiated through the additive capability
  advertisement (`capabilities.dart` `toJson`; Client `capability.dart` reads known keys and
  ignores unknown ones) and an old Agent maps to one explicit unsupported state.
- **Client chain** - `workspace_commands.dart:87-108` -> `conversation_commands.dart:698-701` ->
  `socket_conversation_client.dart:606` -> `socket_conversation_repository.dart:525` ->
  `conversation_cache_repository.dart:498`; `conversation_command_gateway.dart` correlates replies
  by `request_id` and returns `null` on timeout.

Re-estimate: **weight 8** (was 5). The task changes two packages, the cited file chain, and five
red/green gates with a security, secrets, concurrency and protocol surface. The weight-5 anchors
each covered many files with a joint contract, or data safety with concurrency; this is both plus
a content-disclosure boundary. The first estimate (420 lines) covered roughly half.

Split:

- **723 - reader and policy:** G1 caller authorization with root-bound open, G2 bounded reader.
- **723b - command and transport:** G3 gateway command, protocol entries and negotiation, G4
  Client model, transport, repository method and joint test, G5 threat model, security review and
  archive. The coordinator allocates the 723b task file; G3-G5 stay listed here until it exists,
  then move out so 723 can archive with every gate closed.

Safe open on the three targets: Dart exposes no no-follow open (`O_NOFOLLOW`) on macOS, Linux or
Windows. The reader resolves the path, compares it with the canonical workspace root immediately
before and after the read, and refuses any difference; no FFI and no new package. Remaining risk:
a swap after the final comparison is not provable from Dart alone. It is narrowed by the
before/after root comparison and a file-identity check, and the residual window is recorded in
the threat model.

## Gates

### G0 - Evidence and re-estimate
- [x] Confirm the cited open/read behavior and the credential/redaction surface; record it.
- [x] Re-estimate. If weight reaches 8, split into 723 (reader and policy) and a follow-up command/transport task, and stop here. Re-estimated to 8; the split is recorded above.
- [x] **Commit:** `docs(723): record the evidence and estimate`.

### G1 - Caller authorization and safe open
- [ ] **Red:** absent, untrusted, wrong-device, wrong-session and ambiguous callers are refused with no content and no metadata; a symlink swapped after the check, a traversal path, a special file and a protected path are refused; an authorized caller on a registered trusted workspace passes.
- [ ] **Implement:** authorization + root-bound open.
- [ ] **Green:** policy tests.
- [ ] **Commit:** `feat(723): authorize and safely open workspace files`.

### G2 - Bounded reader
- [ ] **Red:** a text file pages by logical lines with strictly advancing offsets; a revision change is refused; growth is re-checked; a file over each cap is clipped; binary is reported without content; `.env` is redacted; a known key file is refused; slow I/O hits the deadline and leaves no abandoned read; concurrent reads stay bounded.
- [ ] **Implement:** reader + limits.
- [ ] **Green:** reader tests with secret fixtures.
- [ ] **Commit:** `feat(723): bound workspace file reads`.

### G3 - Gateway command and protocol
- [ ] **Red:** the command round-trips through the real handler; a refusal carries a typed error only; an old peer gets a proven unsupported response.
- [ ] **Implement:** handler branch, protocol entries, negotiation.
- [ ] **Green:** handler tests.
- [ ] **Commit:** `feat(723): add the read_workspace_file command`.

### G4 - Client transport and joint test
- [ ] **Red:** the real Client decoder parses a real Agent handler response; each error maps to a state; no local fallback exists.
- [ ] **Implement:** transport, model, repository method.
- [ ] **Green:** joint test.
- [ ] **Commit:** `feat(723): read workspace files from the client`.

### G5 - Threat model, review and archive
- [ ] Write the threat model and protocol section; document the disabled-target behavior.
- [ ] Security review is required before merge; address findings.
- [ ] `fvm flutter analyze` on the Client, agent analyze and tests; archive with timing; update `docs/llms.txt` for the threat model section.
- [ ] **Commit:** `docs(723): archive the task`.

## Acceptance criteria

- [ ] The model's authority is never consulted or inherited.
- [ ] No content or metadata leaves the Agent on any refusal.
- [ ] Limits, redaction and revision rules are tested.
- [ ] Phone-width check: the 390x844 panel smoke test from 721 still passes (no UI here).
