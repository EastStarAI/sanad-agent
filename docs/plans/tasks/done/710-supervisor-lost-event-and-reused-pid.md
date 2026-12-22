---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 120
estimate_time: 60m
estimate_rationale: "S by code: two small repairs in the watcher and the worker; weight 3 for two independent behaviors, two test files, and the bundled-skill regeneration."
---

# 710 - Supervisor lost event and continued verdict (card 253)

## Goal

A `watch` that prints an event in its final cycle exits as a normal success instead of declaring a timeout, and a continued attempt prints its own result instead of the cancelled attempt's stale verdict.

## Locked decisions and scope

- Card 253: the timeout branch keeps exit 4 and the `watch timed out` line only when the final forced cycle printed nothing. A quiet timeout is unchanged. A successful `continue` archives the old verdict and clears `result`/`laterResult` before queuing the next attempt. The external board label is not changed: the owner's correction says the label defect is the continued attempt's stale result.
- Decision A (critic, 2026-12-22, binding): land card 253 alone; drop the card 280 changes and close 280 as a known limitation with the new-task-id workaround. Keep existing `continue` refusals and cancellation unchanged; if PID reuse blocks a finished task, verify its old worker/session has stopped, then enqueue under a fresh task id. Never kill the reported PID to clear the refusal. Durable group identity and race-safe signalling are separate follow-up work, not delivered here.
- Split: keep `b83d69347`'s watch repair and lift only the verdict reset out of `954dcb706`; drop the rest of it and all of `1e8572cdd`. Keep the cursor assertions `e118f2d04` added; do not replay that commit wholesale.
- Budget: at most +9 net handwritten production lines for 253 (+5 watch, +4 verdict reset), excluding tests, docs, and generated output; 0 net production lines for 280. No ownership code in this delivery.
- Excluded: the running supervisor and its run folder, and any unrelated tracker behavior.

## Gates

### G1 - Card 253: the last event is not a timeout, and an attempt prints its own result

- [x] In `scripts/supervisor-watch.mjs`'s timeout branch, exit 0 with no timeout text when the final forced cycle printed an event; a quiet timeout keeps exit 4 and its message.
- [x] In `continueTask`, clear the previous attempt's visible `result`/`laterResult`; they remain in `attempts`.
- [x] One incident-regression test (`2026-12-22/card-253-last-attempt`) proves all three: a held external line flushed by the final cycle prints once with exit 0 and no timeout; replaying with the saved cursor is quiet with exit 4; the completed attempt after a cancelled one prints `result completed`, never `result cancelled`.

## Acceptance Criteria

- [x] A last-cycle event exits 0 with no `watch timed out`; a quiet timeout still exits 4.
- [x] A replay from the saved cursor prints nothing and exits 4.
- [x] A completed attempt after a cancelled one prints `result completed`, never `result cancelled`.
- [x] Card 280 is dropped with 0 net production lines: its known limitation and the new-task-id workaround are recorded here and in `docs/agent_engine/sanad_delegate_relay.md`.

## Definition of Done

- [x] `main` merged first; new commits only, no history rewrite.
- [x] Changed test files run once, independent files side by side, with their durations recorded.
- [x] `test/guards` of every changed package, plus `check_plan_numbers.rb` and `check_done_gates.rb main`, pass.
- [x] Bundled skills regenerated in `agent/`.
- [x] One local commit, no push, no attribution lines.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 85.9 | 16.1 | rework round, unclassified | 3 attempts; route terminal-only; rework round 15.9m; unclassified 0.3m |
| reviewer r1 [review-253-280-supervisor-fixes] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 6.0 | 0.0 | - | route terminal-only |
| reviewer r2 [review-253-280-supervisor-fixes] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 4.6 | 45.2 | rework round | route terminal-only |
| critic | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.3 | 0.5 | unclassified | route terminal-only |

Estimate vs actual: time 60m vs 102m wall; lines 120 vs 224; weight 3 vs -; review rounds 2
