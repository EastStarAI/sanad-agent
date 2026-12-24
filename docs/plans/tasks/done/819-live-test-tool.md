---
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 420
estimate_time: 150m
estimate_rationale: "M by two packages plus driver CLI and docs; weight 5 because batch steps, the scroll contract, and restart waiting touch separate test boundaries."
---

# Live Test Tool Obstacles (card 366)

## Goal

Remove the remaining live-test obstacles that cost testers minutes per run:
missing batch steps (`find`, `drag`, `texts`), the scroll delta sign and
missing horizontal direction on the file tree, and a requester-bound restart
that returns before naming that it does not wait for the port.

## Locked decisions and scope

- Audit the card against today's `sanad-dev` first and record each point as
  solved, no longer true, or open with one line of evidence.
- Reuse the existing driver extensions, VM controller, and `runBatch` step
  runner; no second execution path beside them.
- New batch steps:
  - `find` returns matching inspected elements with count and element data,
    accepts `key`, `text`, `type`, `query`, and `within`, and fails when
    nothing matches so `optional` can skip a missing target.
  - `drag` dispatches one synthetic touch drag from a selector target or
    coordinates by `dx`/`dy` over a bounded duration through a new
    `ext.sanad_client.drag` extension.
  - `texts` returns every non-empty inspectable text in a keyed row/subtree
    in order, each capped at `max_length` (default 200, bound 10000) with
    explicit truncation metadata, through `ext.sanad_client.inspect_ui`'s
    `texts` mode.
- `scroll --dy`/`--dx` are offset deltas: positive moves toward larger offset
  (down for vertical, right/forward for horizontal). `--direction` accepts
  `up`, `down`, `left`, and `right`. The default with no delta stays down.
- `sanad-dev restart agent` waits for the replacement port for every caller
  that is not the requesting tool call on that same Home. A requester-bound
  self-restart cannot wait on itself and prints plainly that it did not wait
  and that the port answers only after the replacement starts.
- Not here: the scripted provider modes, the file tree's own keys under
  `client/lib/features/right_panel`, and recipes outside the repository.

## Gates

### G0 - Discovery

- [x] Card points checked against current source with one evidence line each.

### G1 - Implementation

- [x] Batch `find`, `drag`, and `texts` steps implemented with existing
      controller/extension/step runner.
- [x] Scroll delta sign and horizontal direction repaired in the extension
      and CLI.
- [x] Requester-bound restart scoped to the same Home and clearly worded.

### G2 - Verification

- [x] Focused tests per repaired point with recorded durations.
- [x] Analyzer of each changed package clean; package guards green.

### G3 - Delivery

- [x] Owning contracts, technical spec, QA matrix, and tester skill updated.
- [x] Task moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and
      `ruby scripts/ci/check_done_gates.rb main` pass.

## Acceptance Criteria

- [x] A batch with `find`, `drag`, and `texts` runs in one connection and
      returns bounded results; `texts` caps each text at `max_length`.
- [x] `scroll --dy 300` on a vertical list starting at offset 0 moves down,
      and `--direction right`/`--dx` scrolls a horizontal list.
- [x] A tool-origin restart of another Home waits for the replacement port;
      a same-Home requester-bound restart says plainly it did not wait.
- [x] Progress lines stay on stderr so stdout is JSON only.

## Definition of Done

- [x] Focused tests and analyzers pass; guards pass.
- [x] No runtime, Test Home, or `~/.sanad` mutation; no secrets, no absolute
      paths, no attribution lines, no push or PR.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 37.1 | 0.0 | - | route terminal-only |
| reviewer r1 [review-819-live-test-tool] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 5.6 | 0.0 | - | route terminal-only |

Estimate vs actual: time 150m vs 43.1m wall; lines 420 vs 2201; weight 5 vs -; review rounds 1
