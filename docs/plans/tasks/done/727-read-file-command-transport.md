---
title: "727: read_workspace_file command and Client transport"
description: "The Client-addressable read_workspace_file gateway command, negotiated support, the Client model/transport/repository method, the joint decoder test and the threat model for the bounded workspace file reader from 723."
status: "done"
current_gate: "G3"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../308-right-panel.md"
depends_on: "723"
base_branch: "plan/308-right-panel"
merge_into: "plan/308-right-panel"
size: M
weight: 5
estimate_time: "5h"
estimate_lines: 420
estimate_rationale: "M by files; weight 5 because it is the wire contract of a content-readable boundary: one handler branch, one negotiated capability, a Client decoder and a joint test, with the threat model required before merge."
---

# 727 - read_workspace_file command and Client transport

## Goal

Expose the bounded workspace file reader of 723 as one Client-addressable
gateway command, `read_workspace_file`, with negotiated support and one clear
Client state per outcome. No Client UI, no model turn and no local file
fallback.

## Locked decisions and scope

- Command `read_workspace_file`: `workspace_id`, workspace-relative `path`,
  `offset`, `limit`, `expected_revision`. Response: `content`, `size`,
  `modified_at`, `binary`, `redacted`, `truncated`, `next_offset`, `revision`,
  typed error.
- **Caller authority only.** The handler builds the caller from the
  authenticated transport: the stamped `CommandAuthority`, the device bound to
  the connection and the envelope's session. The workspace must be registered
  to that session and trusted. The model's permission mode neither grants nor
  blocks the command: no approval prompt, no session mutation, no inherited
  external-root grant or full-access mode.
- **Additive wire.** An old Agent silently ignores an unknown command
  (`sanad_protocol_bridge.dart` default branch), so support is negotiated
  through the additive capability advertisement, never assumed from a version
  number. An old Agent maps to one explicit unsupported state.
- **Errors are states**, not dialogs: outside workspace, binary, too large,
  missing, truncated and unsupported Agent each map to exactly one Client
  state; a refusal carries a typed error and no content or metadata.
- **Secrets at the wire.** Content is never logged, persisted or published to
  history; replies stay private and request-correlated. The wire-byte cap is
  enforced here on top of 723's output cap.
- The model tool's output and directory listing behavior stay unchanged; the
  reader in 723 is the only content path.

## Reference map at head (repository-relative)

- `agent/lib/interfaces/platforms/sanad_gateway/handlers/workspace_command_handler.dart` - add the read branch beside `buildWorkspaceTreeEnvelope`.
- `agent/lib/interfaces/runtime/workspace_file_content_reader.dart` (723) - the reader and its caller model.
- `agent/lib/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart` - command and result type constants.
- `agent/lib/interfaces/platforms/sanad_gateway/protocol/canonical_command_translator.dart` - the payload command table.
- `agent/lib/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart` - the dispatch switch.
- `agent/lib/interfaces/platforms/sanad_gateway/capabilities.dart` and `client/lib/features/devices/domain/models/capability.dart` - the additive negotiation.
- `agent/lib/interfaces/platforms/sanad_gateway/handlers/support/managed_command_admission.dart` - managed/remote admission.
- `client/lib/features/conversations/data/transport/workspace_commands.dart`
- `client/lib/features/conversations/data/transport/conversation_commands.dart`
- `client/lib/features/conversations/data/clients/socket_conversation_client.dart`
- `client/lib/features/conversations/data/repositories/socket_conversation_repository.dart`
- `client/lib/features/conversations/data/repositories/conversation_cache_repository.dart`
- `client/lib/features/conversations/domain/models/workspace_file_content.dart` (new)

## Gates

### G1 - Gateway command and protocol

- [x] **Red:** the command round-trips through the real handler; a refusal carries a typed error only; an old peer gets a proven unsupported response.
- [x] **Implement:** handler branch, protocol entries, negotiation.
- [x] **Green:** handler tests.
- [x] **Commit:** `feat(727): add the read_workspace_file command`.

### G2 - Client transport and joint test

- [x] **Red:** the real Client decoder parses a real Agent handler response; each error maps to a state; no local fallback exists.
- [x] **Implement:** transport, model, repository method.
- [x] **Green:** joint test.
- [x] **Commit:** `feat(727): read workspace files from the client`.

### G3 - Threat model, review and archive

- [x] Write the threat model and protocol section; record the owner-only stance (static confinement plus best-effort change checks, no operating-system-bound open, no snapshot guarantee, hard links and same-rights swaps as a written limit) and the disabled-target behavior.
- [x] Security review is required before merge; address findings.
- [x] `fvm flutter analyze` on the Client, agent analyze and tests; the 390x844 panel smoke test from 721 still passes (no UI here); archive with timing; update `docs/llms.txt`.
- [x] **Commit:** `docs(727): archive the task`.

## Acceptance criteria

- [x] The model's authority is never consulted or inherited at the handler.
- [x] An old Agent yields one clear unsupported state, never a model turn or a local read.
- [x] Every refusal carries a typed error and no content or file metadata.
- [x] The real Client decoder is exercised against a real Agent handler response.
- [x] Phone-width check: the 390x844 panel smoke test from 721 still passes (no UI here).

## Definition of Done

- [x] Analyzers of both packages and focused tests are green.
- [x] The protocol and threat model are documented and `docs/llms.txt` is updated.
- [x] The task plan is moved to `docs/plans/tasks/done/` and the plan's task list records it.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 60.8 | 9.0 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 5.3m; unclassified 3.7m |
| reviewer r1 [review-727-read-command] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 14.7 | 2.9 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 2m; unclassified 0.9m |
| reviewer r2 [review-727-read-command] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 2.0 | 0.6 | rework round | route terminal-only |

Estimate vs actual: time 300m vs 90.4m wall; lines 420 vs 1263; weight 5 vs -; review rounds 2
