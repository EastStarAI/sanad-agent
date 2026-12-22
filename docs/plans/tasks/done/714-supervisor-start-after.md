---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 65
estimate_time: 60m
estimate_rationale: "M by three touched owners (spec, launcher, stall policy) plus tests; weight 3 by the restart/handover and refusal matrix."
---

# Task 714 — Supervisor: a task that starts after another task (card 260)

## Goal

Let a task spec name an earlier task of the same run with `startAfter`, so a
reviewer waits in the queue until its writer completed with a READY report,
without a workflow engine or a new conditions language.

## Locked decisions and scope

1. One new optional spec field, `startAfter`, the id of a task of the same run.
   Two reviewers may name the same writer. The only allowed length is writer,
   then one or two reviewers: a task that itself waits cannot be named, and an
   unknown id or a circle is refused at `start` and `enqueue`.
2. A waiting task starts only when the named task is `completed` AND the first
   line of its report says READY. The report is `REPORT.md` beside the named
   task's brief, which the spec already records (`briefPath`). Anything else
   (failed, cancelled, blocked, no report, another first line) starts nothing:
   one actionable `start_after_unmet` event tells the coordinator, and the
   waiting task stays queued until he starts it by hand, changes it, or cancels
   it. Existing commands cover that: `cancel`, `continue` of the named task, and
   `enqueue --spec` for a changed one; no new command is added.
3. A waiting task takes no concurrency seat and is no queued stall; status
   shows `waits for <task>`. It survives a recorded handover (narrowed after the review)
   because the gate reads the persisted task list and manifest. A later
   `continue` of the writer is judged by the newest attempt, and the reviewer
   starts once.
4. The card hook works as today when the attempt starts; no other board change.

Out of scope: automatic review after the writer, Jev or any decision model,
multi-step chains, automatic merges.

## Gates

### G0 — Task file and discovery
- [x] Task file written with the locked decisions.
- [x] Existing queue, events, status, and spec owners read.

### G1 — Spec and gate
- [x] `startAfter` validated (shape, unknown id, self/circle, named task waits).
- [x] `launchAvailable` starts a waiter only after `completed` + READY report.
- [x] Non-READY end journals one actionable event and starts nothing.
- [x] Status reason `start_after` shows `waits for <task>` and is never a stall.

### G2 — Tests and docs
- [x] Focused tests: starts after READY, each other end, two reviewers,
      restart while waiting, refused specs.
- [x] Supervisor skill and task-spec reference document the field; bundled
      skills regenerated.

## Acceptance criteria

- [x] A reviewer spec after a writer spec starts only when the writer's
      `REPORT.md` first line says READY, and never for another end.
- [x] Two reviewers naming one writer both start after it.
- [x] A waiting task appears as `waits for <task>`, holds no seat, raises no
      queued stall, and keeps waiting after a recorded handover.
- [x] `start`/`enqueue` refuse an unknown id, a self reference, a circle, and a
      named task that itself waits.
- [x] `node --test test/*_test.mjs` passes and the supervisor analyzer/tests
      report the measured duration.

## Definition of Done

- [x] Focused tests beside the existing supervisor tests pass.
- [x] `agent/` bundled skills regenerated with
      `fvm dart run tool/generate_bundled_skills.dart`.
- [x] Local commits only; no push.
- [x] Net production lines ≤ 100 (80).

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 19.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-260-start-after] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 9.0 | 1.5 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-260-start-after] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 0.7 | 0.2 | rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only |

Estimate vs actual: time 60m vs 33.1m wall; lines 65 vs 536; weight 3 vs -; review rounds 2
