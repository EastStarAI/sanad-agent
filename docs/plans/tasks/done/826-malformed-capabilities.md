---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 90
estimate_time: 25m
estimate_rationale: "S by one model file and its unit suite; weight 2 for a parsing contract and one role."
---

# Malformed Client Capabilities (card 472, first point)

## Goal

The Client keeps reading an Agent's capability payload when a field or list
entry has a type the model does not expect, and nothing is granted by a
malformed value.

## Locked decisions and scope

- One tolerance rule per JSON shape, shared by every field of that shape in
  `client/lib/features/devices/domain/models/capability.dart`: a wrong-typed
  boolean capability is not offered, a wrong-typed string or map field reads as
  absent, a wrong-typed list reads as empty, and a wrong-typed list entry is
  dropped while its valid neighbours are kept.
- Only `permission_modes`, `thinking_modes_list`, and `workplaces_list`
  reproduced the fault; `permission_categories`, `approval_scopes`,
  `slash_commands_list`, `appearance`, `attachment_media_v1`, the nested
  `capabilities` object, and the scalar capability fields followed the same
  rule so no field keeps a private guard.
- Nothing is granted by a malformed value: an unreadable permission, mode, or
  capability is absent; a sound payload parses exactly as before.
- No log line per entry.
- Not here: the second card point (the cloud server size limit), any protocol
  or server change, any Agent-side reader.

## Gates

### G0 - Discovery

- [x] Fault reproduced by reading `Capability.fromJson`: `List<String>.from`,
      `as num?`, `as String?`, and `?? false` casts threw on wrong types.

### G1 - Implementation

- [x] Shared shape readers in `Capability`: a single list reader drops
      unreadable entries, including slash commands without a readable command.
      An unreadable stream contract does not enable repair.

### G2 - Verification

- [x] Unit coverage: each of the three fields as a string, a number, a map,
      and a list with one bad entry, plus a sound list unchanged; the other
      list, map, flag, and slash-command fields under the same shapes.
- [x] Affected suites, `fvm flutter analyze` on the client, and
      `client/test/guards` green.

### G3 - Delivery

- [x] Task moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] No documentation sentence became wrong.

## Acceptance Criteria

- [x] `permission_modes`, `thinking_modes_list`, and `workplaces_list` given a
      string, a number, a map, or a list with one bad entry parse without
      throwing, yield no unreadable entry, and keep every valid neighbour.
- [x] A sound list is unchanged.
- [x] A capability or permission that cannot be read is not offered.

## Definition of Done

- [x] Focused tests and analyzer pass; `client/test/guards` passes.
- [x] No runtime, no Test Home, no `~/.sanad` mutation; commit local only, no
      push, no PR, no attribution lines, no tracker.
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and
      `ruby scripts/ci/check_done_gates.rb main` pass.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 10.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-826-malformed-capabilities] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.8 | 0.0 | - | route terminal-only |

Estimate vs actual: time 25m vs 15.3m wall; lines 90 vs 383; weight 2 vs -; review rounds 1
