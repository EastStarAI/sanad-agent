---
title: "723: Agent - the bounded workspace file reader"
status: "done"
current_gate: "G3"
remaining_estimate: "0%"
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
reestimate_weight: 5
reestimate_time: "5h"
reestimate_lines: 480
reestimate_reason: "Accepted split: this file owns the reader and content policy (G1-G2 plus docs and archive); the command, Client transport and threat model moved to 727."
---

# 723 - Agent: the bounded workspace file reader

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
  new policy engine. An explicit registration by the owner in the Client or CLI
  is the trust decision; no second flag is planned. Unknown ids and unavailable
  roots are refused. The legacy workspace
  identity migration registers the folders of the owner's own earlier sessions;
  the Agent already works there for the owner, so these records count too
  (coordinator decision 2026-12-23). 727 uses `WorkspacePolicyStore.resolveBinding`.
- **Path identity.** Workspace-relative on the wire. Before bytes or metadata,
  static confinement of a regular file: refuse symlinks/reparse points,
  traversal, out-of-workspace paths, special files and protected Agent state,
  then one best-effort change check. The reader serves the owner on his own
  Agent: no operating-system-bound open, no snapshot guarantee, and hard links
  or swaps by a program with the owner's own rights are a written limit. Refuse
  where static policy cannot be enforced.
- **Secrets.** Apply the shared `.env` redaction to the whole capped file once
  per page, before slicing; refuse known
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

- **723 - reader and policy:** G1 caller authorization with static confinement, G2 bounded reader.
- **723b - command and transport:** G3 gateway command, protocol entries and negotiation, G4
  Client model, transport, repository method and joint test, G5 threat model, security review and
  archive. Filed as **727** (card 328, depends on 723); G3-G5 stay listed here until it is
  accepted, then move out so 723 can archive with every gate closed.

Safe open on the three targets: Dart exposes no no-follow open (`O_NOFOLLOW`) on macOS, Linux or
Windows, so the reader does not pretend to bind the open. It confines statically - workspace-relative
path, no link component, special files and protected roots refused, canonical containment - and
performs one best-effort path/stat recheck. The reader serves the owner on his own Agent: hard links
and swaps by a program with the owner's own rights are a written limit, not a defended boundary, and
no page is a snapshot. No FFI and no new package; the stance is recorded in the threat model.

## Gates

### G0 - Evidence and re-estimate
- [x] Confirm the cited open/read behavior and the credential/redaction surface; record it.
- [x] Re-estimate. If weight reaches 8, split into 723 (reader and policy) and a follow-up command/transport task, and stop here. Re-estimated to 8; the split is recorded above.
- [x] **Commit:** `docs(723): record the evidence and estimate`.

### G1 - Caller authorization and static confinement
- [x] **Red:** absent, untrusted, wrong-device, wrong-session and ambiguous callers are refused with no content and no metadata; a symlink file and ancestor, a traversal path, a special file and a protected path are refused; an authorized caller on a registered trusted workspace passes.
- [x] **Implement:** authorization + static confinement.
- [x] **Green:** policy tests (`test/interfaces/runtime/workspace_file_content_reader_test.dart`, 31 tests in the file, 1250 ms).
- [x] **Commit:** `feat(723): confine and bound workspace file reads` (G1 and G2 land together).

### G2 - Bounded reader
- [x] **Red:** a text file pages by logical lines with strictly advancing offsets; a revision change is refused; growth is re-checked; a file over each cap is clipped; binary is reported without content; `.env` is redacted across pages; a known key file is refused; slow I/O hits the deadline and leaves no early slot reuse; concurrent jobs stay bounded.
- [x] **Implement:** reader + limits.
- [x] **Green:** reader tests with secret fixtures (`test/interfaces/runtime/workspace_file_content_reader_test.dart`, 31 tests, 1250 ms).
- [x] **Commit:** `feat(723): confine and bound workspace file reads` (G1 and G2 land together).

### G3 - Docs, verification and archive
- [x] Document the reader policy, limits, refusal codes and the remaining risk; update `docs/llms.txt`.
- [x] `fvm dart analyze` clean; focused reader tests (31, 1250 ms) and model-read regressions (14, 3560 ms); agent guards (43, 14528 ms); both `scripts/ci` ruby guards exit 0; archive with timing.
- [x] **Commit:** `docs(723): archive the task`.

## Acceptance criteria

- [x] The model's authority is never consulted or inherited.
- [x] No content or metadata leaves the Agent on any refusal.
- [x] Limits, redaction, revision and credential refusals are tested.
- [x] The model tool's output is unchanged by the shared policy extraction.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) → 411a17e1-393e-4c59-b1fa-88575db044ed (terminal) | 45.7 | 72.8 | provider limit or slowness, seat wait, rework round, unclassified | attempt 1: 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal); attempt 2: 411a17e1-393e-4c59-b1fa-88575db044ed (terminal); attempt 3: 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal); attempt 4: 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal); route terminal-only; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 1.3m; seat wait 0.4m; rework round 70.7m; unclassified 0.4m |
| reviewer r1 [review-723-read-file] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.5 | 0.4 | seat wait | route terminal-only |
| reviewer r2 [review-723-read-file] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 3.5 | 54.5 | rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only |
| reviewer r3 [review-723-read-file] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 4.2 | 6.1 | provider limit or slowness, rework round, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; rework round 5.8m; unclassified 0m |
| critic | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 5.2 | 0.7 | provider limit or slowness, resources or environment, unclassified | cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.3m; resources or environment 0.3m; unclassified 0.2m |

Estimate vs actual: time 360m vs 135.5m wall; lines 420 vs 2260; weight 5 vs 5; review rounds 3
