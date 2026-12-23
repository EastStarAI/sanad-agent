---
title: "252gj: additive background contract, capability, two requests and the Client controls"
status: "done"
current_gate: "done"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../252-background-tools.md"
depends_on: "252ab"
base_branch: "plan/252-background-tools"
merge_into: "plan/252-background-tools"
size: M
weight: 5
estimate_time: "3h"
estimate_lines: 300
estimate_rationale: "M by files across Agent protocol and Client; weight 5 because a malformed or mis-gated request could cancel the wrong call or break an old Client."
---

# 252gj - Additive contract and controls

## Goal

Define the whole wire contract in one place and ship the user's controls: the
`background` metadata block, the Agent capability, and the two Client-to-Agent
requests `tool_background_request` and `tool_cancel_request`, with the tool-row
"Send to background" button and the small x.

## Locked decisions and scope

- `cancelled` already exists on the wire and in the Client (`EventStatus`); this
  task defines no new status and no new event type beyond the two requests.
- The two requests carry a request id and the tool call id. An Agent that does
  not support them ignores them safely (no exception, no state change).
- The Client shows both controls only when the Agent advertises the capability,
  and only on a running call of a background-capable tool. No optimistic
  terminal state: the row follows the Agent's events.
- The x uses `ConversationActionStyle` (28 px button, 15 px icon, alpha 0.6) so
  it matches the copy button. The "Send to background" label is a text button
  in the same row.
- The wire block is documented in `docs/technical/communication_protocols.md`
  as an additive field older Clients ignore.
- The joint test runs the real Agent producer into the real Client mapper; no
  generated golden or checked-in fixture.

## Reference map at head (repository-relative)

- `agent/lib/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart:171,253` - event names.
- `agent/lib/interfaces/platforms/sanad_gateway/sanad_gateway_behavior.dart:103` - command dispatch.
- `agent/lib/interfaces/runtime/platform_runtime_bridge.dart:283` - bridge handler.
- `agent/lib/interfaces/platforms/sanad_gateway/capabilities.dart:146-151,235` - capability philosophy and `protocolVersion`.
- `client/lib/features/conversations/data/transport/conversation_commands.dart:869` - command sender pattern.
- `client/lib/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart:18-20` - running indicator.
- `client/lib/features/conversations/presentation/widgets/tools/tool_group_tile.dart` - grouped rows.
- `client/lib/shared/widgets/copy_button.dart:8-27` - the shared action style.
- `docs/technical/communication_protocols.md:182,381-382,1100-1102` - additive-field rule.

## Gates

### G1 - Contract and capability
- [x] **Red:** the capability is advertised by a new Agent and absent from an old one; the protocol doc test or sample covers the block shape.
- [x] **Implement:** the two request names, the `background` block shape, the capability, the doc section.
- [x] **Green:** the capability test and the protocol sample.
- [x] **Commit:** `feat(252gj): define the background tool contract`.

### G2 - Agent dispatch
- [x] **Red:** each request reaches the bridge for a supported Agent; an unknown command is ignored without an error event; a request for an unknown or terminal call id changes nothing.
- [x] **Implement:** dispatch in the gateway behaviour and the bridge handler.
- [x] **Green:** the gateway command test and the bridge test.
- [x] **Commit:** `feat(252gj): dispatch background and cancel requests`.

### G3 - Client senders and controls
- [x] **Red:** the controls appear only for a supported Agent on a running call; the button sends one background request; the x sends one cancel request; the row shows no terminal state before the Agent's event.
- [x] **Implement:** the senders and the row controls.
- [x] **Green:** the command test and the tool-row widget test.
- [x] **Commit:** `feat(252gj): add the tool row controls`.

### G4 - Joint skew
- [x] **Red/Green:** the real Agent output is decoded by the real Client mapper for both directions; an old Client parser ignores the block.
- [x] **Commit:** `test(252gj): prove the background wire in both directions`.

### G5 - Verification and archive
- [x] Analyzers pass; every focused file runs through `sanad-dev test`.
- [x] Archive this file and add its entry to the plan index.
- [x] **Commit:** `docs(252gj): archive the task`.

## Acceptance criteria

- [x] Old Client/new Agent: the tool renders normally, the block is ignored.
- [x] New Client/old Agent: no controls, no unknown request sent.
- [x] Each control sends exactly one request.
- [x] The x matches the copy button's size and design.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 75.0 | 7.3 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 4.1m; unclassified 3.3m |
| reviewer r1 [review-737-background-contract] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 21.7 | 1.6 | provider limit or slowness, resources or environment, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 1.1m; resources or environment 0.3m; unclassified 0.3m |

Estimate vs actual: time 180m vs 106.3m wall; lines 300 vs -; weight 5 vs -; review rounds 1
