---
title: "732: Remote workspace tree for the owner's cloud Client"
description: "The Agent-side rule that lets an owner's cloud Client list a registered workspace outside the managed root only for a session bound to it, confined inside it, by reusing the read_workspace_file caller binding."
status: "done"
current_gate: "G4"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../308-right-panel.md"
depends_on: "727"
base_branch: "plan/308-right-panel"
merge_into: "plan/308-right-panel"
size: S
weight: 3
estimate_time: "2h"
estimate_lines: 80
estimate_rationale: "S by files; weight 3 because the rule spans the gateway handler, the tree coordinator, one public binding method and the Client transport, and a wrong confinement is a remote path escape."
---

# 732 - Remote workspace tree for the owner's cloud Client

## Goal

A phone Client reaches its Agent only through the cloud. `browse_workspace_tree`
must be able to list a registered workspace outside the managed root when the
cloud admission passes, the request names a session of this Agent bound to that
workspace, and every listed path stays confined inside it.

## Locked decisions and scope

- One caller rule, shared with `read_workspace_file` (727): owner authority,
  admitted device, session bound to the requested registered workspace. The
  binding check is the workspace file reader's, not a second copy.
- The Client sends `session_id` with `browse_workspace_tree`.
- Without a bound session the tree stays confined to the managed root exactly
  as today; create, rename, delete and relocate outside the root stay refused.
- Listings keep skipping symbolic links, and a path crossing a link is refused.

## Gates

### G1 - Red tests
- [x] Handler tests: a bound session lists an outside registered workspace; another device, another session's workspace, an outside path, a leaving link and a missing session are each refused.

### G2 - Agent rule
- [x] The reader exposes its binding check; the tree coordinator accepts an authorized workspace root and confines below it; the handler passes it only for a cloud-admitted request.

### G3 - Client transport and docs
- [x] `browse_workspace_tree` carries the active session id; the rule is written in `docs/technical/workspace_folder_mutation_protocol.md`.

### G4 - Verification and archive
- [x] Analyzers, focused tests with durations, guards, plan-number and done-gate checks; task archived and `docs/llms.txt` updated.

## Acceptance Criteria
- [x] A bound session lists its registered workspace outside the managed root, and the reply never names a path outside it.
- [x] Another device, another session's workspace, an unregistered path, a leaving link, and a missing session are refused with a typed error and no listing.
- [x] Everything else about the managed root is unchanged (the managed confinement suite still passes).

## Definition of Done
- [x] Analyzers and focused tests are green; guards pass except the pre-existing `server_sanad_gateway_platform.dart` size ratchet (1011 lines, allowlisted at 1010) that this task does not touch.
- [x] The protocol doc states the rule and `docs/llms.txt` records this task.
- [x] The task plan is moved to `docs/plans/tasks/done/`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 27.1 | 2.8 | provider limit or slowness, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 1.3m; unclassified 1.5m |
| reviewer r1 [review-722b-remote-tree] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 11.2 | 6.7 | provider limit or slowness, seat wait, resources or environment, unclassified | cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.5m; seat wait 5.8m; resources or environment 0.3m; unclassified 0.1m |

Estimate vs actual: time 120m vs 48.3m wall; lines 80 vs -; weight 3 vs -; review rounds 1
