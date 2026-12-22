---
base_branch: feat/189-role-skills
merge_into: main
size: S
weight: 2
estimate_lines: 220
estimate_time: 1h
estimate_rationale: "S: one CLI guard with its tests, two short skill sentences, and a draft anchors file; weight 2: two repositories and one shared rule, no live runtime."
---

# Card Fields on Every New Card

Card 193. The rule that a shaped card carries Size and Points lived only in
`sanad-planner` ("Estimation"), Component and Platform only in plan 142 D47, and
the Coordinator also creates cards without its skill saying so. The tracker CLI
accepted a card with none of them.

## Goal

Every card created by an agent carries Size, Points, Component, and (when the
work is platform-specific) Platform, enforced where cards are created and stated
once in the skills that shape and create them.

## Locked decisions

- **CLI guard:** creating a card of any type except `Decision` stops before any
  request when Size, Points, Component, or Platform is absent; one line names
  every missing flag. A platform value of `none` states "not platform-specific"
  and leaves Platform empty. A value passed through the generic field flag
  counts. Updating a card is unchanged.
- **Skills, text only:** `sanad-planner` "Estimation" states the rule once for
  every new card whoever creates it, with the Decision exemption;
  `sanad-orchestrator` §2 adds one sentence that a Coordinator-created card
  follows it.
- **No tracker product name or command** in repository text.
- **Anchors:** a draft `estimation-anchors.md` with three finished tasks
  (weights 1, 3, and 5 or 8), each with its real timing table, goes to the
  out-dir; the Coordinator places it.

## Gates

### G0 - Discovery

- [x] Owning contracts read (root and local `AGENTS.md`, Planner, Coordinator,
      developer and pull-request lifecycle skills), and number 678 is free in
      `docs/plans/tasks/` and `docs/plans/tasks/done/`.
- [x] Callers of card creation checked: the tracker repository's live E2E tests
      and README/SKILL examples would fail without the fields (examples and E2E
      callers updated, E2E not run live); no creation path exists in the delegate
      `bin` or the watcher.

### G1 - Tracker CLI guard

- [x] Tests first: `TestCreateShapingFields` (7 tests) was red on the missing
      refusal and the platform note, then green; a non-Decision create with any
      of the four fields missing is refused before a request, naming every
      missing flag. Rework 1 adds the effective last value: a repeated field is
      judged by the value that wins, a blank override counts as missing, and the
      regression asserts no client call.
- [x] A platform value of none is accepted, states "not platform-specific", and
      sends no Platform value.
- [x] A generic field value counts as the named field.
- [x] `cards update` keeps today's behavior (covered by the same test class).
- [x] The create contract is documented in the tracker repository's README,
      skill (both copies) and API notes.

### G2 - Skills

- [x] `sanad-planner` "Estimation": one statement for every new card, with the
      Decision exemption.
- [x] `sanad-orchestrator` §2: one sentence for a Coordinator-created card.
- [x] Bundled skills regenerated: 8 skills, 76 files; `--check` reports
      `20954a8b...`.

### G3 - Anchors draft

- [x] `estimation-anchors.md` draft in the out-dir: real anchors at weights 3 and
      5 (two), each with what it was, why that weight, estimated and actual time,
      and its real timing table; the weight-1 gap is stated because no finished
      weight-1 task has a timing table.

### G4 - Verification and delivery

- [x] Focused tests in both repositories and the bundled-skills check pass:
      tracker 96 tests in 1.520s; bundled-skills 12 tests in 3068ms; analyze
      clean in 10s.
- [x] Latest local `main` merged: main advanced to `8cb01796` during delivery
      (test-queue job 51), so it was merged after the delivery commit with no
      conflict.
- [x] Committed, and the repository branch pushed to `gitlab` only.
- [x] `REPORT.md` in the out-dir.


## Acceptance Criteria

- [-] Given a non-Decision create missing Size, Points, Component and Platform,
      when it runs, then it exits 1 with one line naming all four flags and no
      request is made.
- [-] Given a platform value of none, when the card is created, then the CLI
      states "not platform-specific" and sends no Platform value.
- [-] Given Size passed through the generic field flag, then it is not reported
      missing.
- [-] Given a Decision card with no fields, then creation proceeds.
- [-] Given the skills, then the rule appears once in the Planner and once as a
      sentence in the Coordinator, with no tracker product name.
- [-] Given the draft anchors, then each of the three tasks has a real timing
      table from `docs/plans/tasks/done/`.

## Definition of Done

- [x] Tracker CLI tests pass with `TMPDIR` on the shared test volume.
- [x] `fvm dart test test/tool/generate_bundled_skills_test.dart` passes from
      `agent/`.
- [x] Bounded `fvm dart analyze` in `agent/`.
- [x] No runtime, queue, or live board touched.
- [x] Task file consistent with `docs/llms.txt`; moved to
      `docs/plans/tasks/done/`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 19.6 | 3.7 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-193-card-fields] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.9 | 0.0 | - | route terminal-only |
| reviewer r2 [review-193-card-fields] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 0.7 | 6.5 | rework round | route terminal-only |

Estimate vs actual: time 60m vs 24.9m wall; lines 220 vs 925; weight 2 vs -; review rounds 2

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
