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
- [x] Add focused tests in `.agents/skills/delegate-task-supervisor/test/card_hook_test.mjs` with a fake hook command covering: fails twice then succeeds; always fails; newer move for the same card overtakes (including partial multi-card overtake); task starts without waiting; event wording for first failure and final outcomes.

### G2 — Implementation
- [x] Add bounded background retry helper (`createCardHookRunner`) in `.agents/skills/delegate-task-supervisor/scripts/supervisor-cards.mjs` reusing `backoffDelay` and `cardHookFailureReason` with per-card generation cancellation and `unref()`'d timers.
- [x] Wire `createCardHookRunner` in `.agents/skills/delegate-task-supervisor/scripts/supervisor-worker/launcher.mjs` (`fireCardHook`).
- [x] Update `isActionableEvent` in `.agents/skills/delegate-task-supervisor/scripts/supervisor-events.mjs` and `card_hook` formatting in `.agents/skills/delegate-task-supervisor/scripts/supervisor-watch.mjs` for final outcomes while preserving exact first-failure wording.

### G3 — Docs and bundled skills
- [x] Update `.agents/skills/delegate-task-supervisor/references/task-specs.md` and `references/watch-and-events.md`.
- [x] Regenerate bundled skills with `cd agent && fvm dart run tool/generate_bundled_skills.dart` and verify with `--check`.

### G4 — Verification and delivery
- [x] Run supervisor tests (`node --test test/*_test.mjs`) reporting each run's duration.
- [x] Merge latest local `main` (re-running affected tests if updated).
- [x] Run landing checks: agent guards (`sanad-dev test -- test/guards`), `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb`, and `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main`.
- [x] Archive task file to `docs/plans/tasks/done/755-card-hook-retry.md`, update `docs/llms.txt`, commit, and write `REPORT.md`.

## Acceptance Criteria

- [x] A hook that fails twice then succeeds runs 3 times with growing pauses, writes one first-failure event keeping present wording, nothing in between, and one final success-after-3-tries event.
- [x] A hook that always fails stops after the bounded retry limit (`maxRetries` retries after the initial attempt), writes one first-failure event, nothing in between, and one final given-up event.
- [x] A newer card move for the same card voids the older pending retry so the old move never runs after the newer one (and leaves non-overtaken sibling cards retrying).
- [x] Task start does not wait for the hook or retries, and pending retry timers are `unref()`'d so supervisor exit never waits for them.
- [x] Skill reference docs, regenerated bundled skills (`--check`), supervisor tests, agent guards, plan-number check, and done-gate check all pass.

## Definition of Done

- [x] All gates ticked and committed in order.
- [x] All verification and landing checks pass with bounded output.
- [x] Task file moved to `docs/plans/tasks/done/755-card-hook-retry.md` and `docs/llms.txt` updated.
- [x] Clean worktree with no push and no PR; report written.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
