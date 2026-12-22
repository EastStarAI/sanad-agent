---
title: "619b1w: Provider-wait banner owned by a manual compaction"
status: "done"
current_gate: "G2 complete"
remaining_estimate: "0%"
priority: "medium"
parent_plan: docs/plans/619-context-compaction-first-class-operation.md
depends_on: "619b1 (stable manual owner and Stop)"
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: M
weight: 3
estimate_time: "1h"
estimate_lines: 140
estimate_rationale: "M by the three owning surfaces (notice, recovery command, tests); weight 3 by the exact-owner match. About 40 production and 100 test lines."
---

# 619b1w - Manual Compaction Wait Banner

## Goal

While a manual `/compact` waits for the provider, the existing wait banner is
shown for that compaction, and its Stop and Change provider act on it only.
Split from 619b1 on 2026-12-22 because it is its own write-and-review cycle.

## Locked decisions

- **Standalone `/compact` wait banner (owner decision 7, 2026-12-22, card
  226).** #212 removes this banner for now; this plan restores it as
  compaction-owned. While the reservation waits for the provider, publish the
  existing `RuntimeNotice` (status `waiting`, actions `stop` and
  `changeProvider`) attributed to the exact reservation: its compaction id is
  the owner identity, never the summary attempt id and never a turn's request
  id or run id. Stop goes through 619b1's Stop decision and cancels that
  compaction. Change provider is accepted only when the arriving `request_id`
  matches that notice: it rewrites the route and cancels only that compaction,
  never resuming a turn and never touching another owner's notice. A
  mismatched or stale request is refused with the notice, reservation and
  route unchanged. An automatic compaction inside a turn keeps #212's parent
  owner, so its wait is the turn's and the turn banner's Stop and Change
  provider stay correct.
- No second waiting or resuming transition, no schema, wire or Client change.
- Ceiling: 50 net production lines. Going over is a stop-and-report.

## Gates

### G1 - Notice and exact Change provider target

- [x] **Red**, in `agent/test/interfaces/compaction_queue_integration_test.dart`:
      a manual compaction in its provider wait publishes one waiting notice owned
      by the reservation, the snapshot stays `running` with `canStop`, no work
      item is parked or promoted, and the terminal clears the notice. Stop settles
      that reservation cancelled once and clears it. Change provider with its
      request id rewrites the route and cancels only that compaction; a mismatched
      or stale id is refused with notice, reservation and route unchanged.
- [x] **Red**, in `agent/test/interfaces/sanad_bridge_provider_test.dart`: a
      turn-owned notice still resumes the turn; the compaction-owned path never
      calls that resume.
- [x] **Implement** in the existing notice owner and
      `session_recovery_command_handler.dart` (`continue_with_provider`).
- [x] **Green:** both files, `runtime_recovery_service_test.dart`, the guards and
      `fvm dart analyze`.

### G2 - Documentation and archive

- [x] Update `docs/technical/context_compaction.md` where the contract changed.
- [x] Move this file to `done/` and index it in `docs/llms.txt`.

## Acceptance criteria

- [x] While a manual compaction waits for the provider, the existing banner is
      live; Stop cancels it; Change provider with its owner cancels only it; a
      stale action is a no-op that touches no turn.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 63.2 | 15.6 | seat wait, rework round | 2 attempts; route terminal-only; seat wait 6.8m; rework round 8.9m |
| reviewer r1 [review-243-compaction-wait-banner] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 5.9 | 4.5 | seat wait | route terminal-only |

Estimate vs actual: time 60m vs 89.5m wall; lines 140 vs 704; weight 3 vs -; review rounds 1
