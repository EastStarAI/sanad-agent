---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 120
estimate_time: 25m
estimate_rationale: "S across supervisor-cards, launcher, events/watch formatting, focused tests, skill docs, and bundled skill regeneration; weight 2 by retry ordering and overtaking edge cases."
---

## Goal

Retry failed or timed-out card hook calls in the background a bounded number of times with exponential backoff until they succeed, without delaying task start or supervisor exit and without letting an older move overwrite a newer one for the same card.

## Locked Decisions and Scope

1. Task start never waits for the hook or its retries, and supervisor exit never waits for a pending retry (every retry timer is `unref()`'d).
2. A newer card move for the same card voids any older pending retry for that card: an old move never runs after a newer one (tracked per card, so overtaking one card leaves sibling cards alone).
3. Emit one `card_hook` event on the first failure (keeping its exact present wording so local watchers match it) and one on the final outcome (`succeeded` after `n` tries, or `given_up`), with nothing in between.
4. Reuse `backoffDelay` from `.agents/skills/delegate-task-supervisor/scripts/supervisor-retry.mjs` and `cardHookFailureReason` from `supervisor-events.mjs`; no new dependency, no persistent queue, no new CLI option.
5. Update the supervisor skill's card-hook reference text and regenerate bundled skills (`cd agent && fvm dart run tool/generate_bundled_skills.dart`).
6. Out of scope: touching `fix/367-failed-command`, push, PR, tracker updates, live runtimes, or attribution lines.

## Gates

### G0 — Task plan
- [x] Confirm plan number 755 is free on `main` and open PRs, write `docs/plans/tasks/755-card-hook-retry.md`, and commit.

### G1 — Tests first
- [x] Add focused tests in `.agents/skills/delegate-task-supervisor/test/card_hook_test.mjs` with a fake hook command covering: fails twice then succeeds; always fails; newer move for the same card overtakes (including partial multi-card overtake); late-finishing in-flight hook ordering via file written by the fake hook; overtaken cards omitted from first-failure and `given_up` reports (including overtaken-only sibling and non-batch failure finalization); task starts and supervisor exits without waiting (`< 1800ms`, before 1200ms hook completes); event wording for first failure and final outcomes. (Round 2: unticked after review round 1 findings, re-ticked with 24/24 `card_hook_test.mjs` pass.)

### G2 — Implementation
- [x] Add bounded background retry helper (`createCardHookRunner`) in `.agents/skills/delegate-task-supervisor/scripts/supervisor-cards.mjs` reusing `backoffDelay` and `cardHookFailureReason` with per-card in-flight serialization (`inFlightByCard`), single pending entry per card (no `Set`), no unreachable 60 s cap, generation cancellation, overtaken-card filtering on `lines`/`failed` (and final `given_up` when nothing is left to retry), and `unref()`'d timers. (Round 2: unticked after review round 1 findings, re-ticked after repair.)
- [x] Wire `createCardHookRunner` in `.agents/skills/delegate-task-supervisor/scripts/supervisor-worker/launcher.mjs` (`fireCardHook`).
- [x] Update `isActionableEvent` in `.agents/skills/delegate-task-supervisor/scripts/supervisor-events.mjs` and `card_hook` formatting in `.agents/skills/delegate-task-supervisor/scripts/supervisor-watch.mjs` with one shared outcome-line mapper while preserving exact first-failure wording. (Round 2: simplified to one mapper.)

### G3 — Docs and bundled skills
- [x] Update `.agents/skills/delegate-task-supervisor/references/task-specs.md` and `references/watch-and-events.md` (round 2: per-card serialization, overtaken cards omitted, removed unreachable 60 s cap).
- [x] Regenerate bundled skills with `cd agent && fvm dart run tool/generate_bundled_skills.dart` and verify with `--check`. (Round 2: valid, 8 skills, 76 files.)

### G4 — Verification and delivery
- [x] Run supervisor tests (`node --test test/*_test.mjs`) reporting each run's duration. (Round 2: `card_hook_test.mjs` 24/24 in `12486.93ms`; full suite 272/273 in `242253.94ms`, sole failure is pre-existing on `main` from task 753 unregistered prefixes in `supervisor_test.mjs`.)
- [x] Merge latest local `main` (including task 753; `launcher.mjs` keeps both changes).
- [x] Run landing checks: agent guards (`sanad-dev test -- test/guards`), `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb`, and `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.
- [x] Archive task file to `docs/plans/tasks/done/755-card-hook-retry.md`, update `docs/llms.txt`, commit, and write `REPORT.md`.

## Acceptance Criteria

- [x] A hook that fails twice then succeeds runs 3 times with growing pauses, writes one first-failure event keeping present wording, nothing in between, and one final success-after-3-tries event.
- [x] A hook that always fails stops after the bounded retry limit (`maxRetries` retries after the initial attempt), writes one first-failure event, nothing in between, and one final given-up event.
- [x] A newer card move for the same card voids the older pending retry and never lets an older in-flight hook complete its move after the newer one (per-card serialization, no overtaken card in stale reports, non-overtaken sibling cards still retry). (Round 2: verified by `card_hook_test.mjs` tests 21–23.)
- [x] Task start does not wait for the hook or retries, and pending retry timers are `unref()`'d so supervisor exit never waits for them. (Round 2: verified by test 24 — exit before 1200ms hook completes and `< 1800ms` total.)
- [x] Skill reference docs, regenerated bundled skills (`--check`), supervisor tests, agent guards, plan-number check, and done-gate check all pass.

## Definition of Done

- [x] All gates ticked and committed in order.
- [x] All verification and landing checks pass with bounded output.
- [x] Task file moved to `docs/plans/tasks/done/755-card-hook-retry.md` and `docs/llms.txt` updated.
- [x] Clean worktree with no push and no PR; report written.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 9.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-755-card-hook-retry] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 6.0 | 0.6 | provider limit or slowness, unclassified | cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.5m; unclassified 0.1m |
| writer | gemini-helium-high (terminal) | 8.5 | 0.0 | - | route terminal-only |
| reviewer r1 [review-755-card-hook-retry-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 6.4 | 0.3 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.1m |

Estimate vs actual: time 25m vs 32.7m wall; lines 120 vs 775; weight 2 vs -; review rounds 2
