---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 140
estimate_time: 60m
estimate_rationale: "M by the four owning surfaces (workflow, envelope guard, operations page, bundled skill); weight 3 by the red-then-green guard, the local script suite, and one report."
---

# CI Hosting Envelope: Eight Concurrent Jobs

## Goal

Raise the Public CI hosting envelope from four to eight concurrent jobs (the two concurrent macOS jobs stay), so the eight Agent/Client test shards run as one wave and the governance and release-security lanes stop waiting behind the OS matrices, while a superseded pull-request run still stops on cancellation.

## Locked Decisions

1. Owner decision: at most 8 concurrent jobs in a run. The limit of 2 concurrent macOS jobs does not change.
2. `agent-tests` and `client-tests`: all four shards of each at once (8 jobs in that stage).
3. `docs-governance` and `release-security` move to the first stage, beside the analyzers.
4. The test lanes no longer need `sensitive-review`. Only the aggregate `All required checks pass` needs it, so re-running the label job re-runs nothing else but the aggregate. `protected-labels.yml` keeps working: it re-runs `Verify protected review labels` and its dependents, and the aggregate is the only dependent.
5. `client-web` no longer waits for the CLI and native lanes; it runs beside them. `sanad-dev-platforms` keeps waiting for both, because of the macOS limit.
6. No lane is removed and no check is weakened. A lane still runs when an earlier lane failed, as today.
7. A new push to a pull request must cancel the superseded run at once. `cancel-in-progress` is already true for pull requests, but GitHub keeps or starts a job whose condition is still true after a cancel request, and `always()` is one. Every lane uses `!cancelled()` instead (inside `${{ }}`), and only the aggregate `All required checks pass` keeps `always()`, because a skipped required check counts as passing.

## Round 2 Decisions (coordinator)

1. Ceiling: `docs-governance` and `release-security` join the `needs` of `agent-tests` and `client-tests`. They take 9 and 21 seconds and start with the analyzers (about 100 seconds), so nothing gets slower, and `!cancelled()` still runs the shards when one of them fails.
2. `sensitive-review` stays out of the shard needs, otherwise a label re-run restarts every shard. It is one job of a few seconds that starts with the analyzers; it is the single named exception, stated in the guard and in `docs/operations/continuous_integration.md`.
3. Guard `scripts/ci/test_hosting_envelope.rb`: (a) every lane except the aggregate must contain `!cancelled()`, and no `always` in any spelling; (b) the shard stage is the only stage at the ceiling, so every other CI job must be an ancestor or a descendant of both shard lanes, `sensitive-review` the only named exception; (c) a clear message when `all-required` drops `sensitive-review`.

## Round 3 Decisions (coordinator, simplification only)

1. `client-web` takes the same needs as its stage-3 siblings: `[classify, agent-tests, client-tests]`.
2. The guard replaces the overlap grouping with one short rule for the only stage at the ceiling: every other CI job is an ancestor or a descendant of both `agent-tests` and `client-tests`, except `sensitive-review`. No grouping, no second maximum.

## Gates

### G0 - Task record
- [x] Write this task file with the locked decisions.

### G1 - Envelope guard (red first)
- [x] `scripts/ci/test_hosting_envelope.rb`: ceiling 8, four-wide shard assertion, assertion that only the aggregate needs `sensitive-review`, assertion that no job except the aggregate uses `always()`.
- [x] Run it against the unchanged workflows and record the red output.

### G2 - Workflow graph
- [x] `.github/workflows/ci.yml`: shard `max-parallel: 4`; `docs-governance` and `release-security` need `[classify, history]`; `client-web` needs `[classify, client-tests]`; test lanes drop `sensitive-review`; every lane uses `!cancelled()` except the aggregate.
- [x] Update the stage comments, including the concurrency note.
- [x] Envelope guard is green.

### G3 - Docs and bundled skills
- [x] `docs/operations/continuous_integration.md`: stages, numbers, measured times, cancellation paragraph.
- [x] `sanad-orchestrator` section 6 (historical; now `references/release-hotfix-hosting.md` "Hosting safety (D30)"): the one sentence stating the limit of 4.
- [x] `cd agent && fvm dart run tool/generate_bundled_skills.dart`; run `test/capabilities/skills/bundled_skill_manager_test.dart` and `test/tool/generate_bundled_skills_test.dart`.
- [x] Leave `docs/plans/142-agentic-workflow.md` as history.

### G4 - Local verification
- [x] Envelope guard green; `actionlint` on `ci.yml` (already installed).
- [x] Every script the `docs-governance` and `release-security` jobs run, locally, with `LC_ALL=en_US.UTF-8` for Ruby; record what a host cannot run (no tool download, no `gh`).
- [x] Focused Agent tests that parse `ci.yml` stay green.

### G5 - Delivery
- [x] Commit each gate (no attribution lines); push the branch to the `gitlab` remote only.
- [x] Write the run report.
- [x] Hosted proof (2026-12-22): the run of PR 662 took 9 min 16 s with at most 8 concurrent jobs (15 min for the PR before it, 17.5 min at the start). On PR 663 a second push stopped the older run after about 30 s.

### G6 - Round 2 barrier and guard
- [x] Record the round-2 decisions (above).
- [x] Guard: strengthened lane, barrier, and aggregate assertions; red first, then green.
- [x] `ci.yml`: shard lanes also need `docs-governance` and `release-security`; comments updated.
- [x] Docs page states the single `sensitive-review` exception.
- [x] Guard green, CI tool tests green, bundled-skill check skipped because the skill did not change.
- [x] Commit locally; push to no remote.

### G7 - Round 3 simplification
- [x] Record the round-3 decisions (above).
- [x] `client-web` needs both shard lanes, like its stage-3 siblings.
- [x] Guard rule simplified to the ceiling-exclusivity rule; red first by removing `docs-governance` from one shard's needs.
- [x] Docs paragraph and this file shortened.
- [x] Guard green; CI tool tests green.
- [x] Commit locally; push to no remote.

## Acceptance Criteria

- [x] The envelope guard computes stages with a maximum of 8 jobs and at most 2 macOS jobs, and fails on the old ceiling.
- [x] No job except `All required checks pass` uses `always()`; every lane still runs after a failed or skipped earlier lane.
- [x] `sensitive-review` is needed only by the aggregate, and a re-run of it restarts no test shard.
- [x] No lane is removed and the aggregate still needs every lane and every shard.
- [x] The operations page's stage list, numbers, and measured times match the workflow.
- [x] The bundled skills are regenerated and both bundled-skill tests pass.
- [x] One hosted run measured (coordinator).

## Definition of Done

- [x] Envelope guard red first, then green; `actionlint` clean.
- [x] Local runs of the `docs-governance` and `release-security` script sets, with un-runnable items recorded.
- [x] Owning docs updated in the same commits; bundled skills regenerated.
- [x] Landed through the coordinator batch PR 662.
- [x] Report at `~/.sanad-delegate/runs/live-tooling/batch-20261215-p1/write-233-ci-eight-jobs/REPORT.md`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 17.8 | 2.7 | rework round | 3 attempts; route terminal-only; rework round 2.7m |
| agy | gemini-helium-medium (terminal) | 0.9 | 0.0 | - | route terminal-only |

Estimate vs actual: time 60m vs 20.5m wall; lines 140 vs -; weight 3 vs -; review rounds 0
