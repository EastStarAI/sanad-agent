---
base_branch: chore/sync-local-main-20261222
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

## Gates

### G0 - Task record
- [x] Write this task file with the locked decisions.

### G1 - Envelope guard (red first)
- [ ] `scripts/ci/test_hosting_envelope.rb`: ceiling 8, four-wide shard assertion, assertion that only the aggregate needs `sensitive-review`, assertion that no job except the aggregate uses `always()`.
- [ ] Run it against the unchanged workflows and record the red output.

### G2 - Workflow graph
- [ ] `.github/workflows/ci.yml`: shard `max-parallel: 4`; `docs-governance` and `release-security` need `[classify, history]`; `client-web` needs `[classify, client-tests]`; test lanes drop `sensitive-review`; every lane uses `!cancelled()` except the aggregate.
- [ ] Update the stage comments, including the concurrency note.
- [ ] Envelope guard is green.

### G3 - Docs and bundled skills
- [ ] `docs/operations/continuous_integration.md`: stages, numbers, measured times, cancellation paragraph.
- [ ] `sanad-orchestrator` section 6: the one sentence stating the limit of 4.
- [ ] `cd agent && fvm dart run tool/generate_bundled_skills.dart`; run `test/capabilities/skills/bundled_skill_manager_test.dart` and `test/tool/generate_bundled_skills_test.dart`.
- [ ] Leave `docs/plans/142-agentic-workflow.md` as history.

### G4 - Local verification
- [ ] Envelope guard green; `actionlint` on `ci.yml` (already installed).
- [ ] Every script the `docs-governance` and `release-security` jobs run, locally, with `LC_ALL=en_US.UTF-8` for Ruby; record what a host cannot run (no tool download, no `gh`).
- [ ] Focused Agent tests that parse `ci.yml` stay green.

### G5 - Delivery
- [ ] Commit each gate (no attribution lines); push the branch to the `gitlab` remote only.
- [ ] Write the run report.
- [ ] Hosted proof: one hosted run measured - **left open for the coordinator**, who opens the pull request.

## Acceptance Criteria

- [ ] The envelope guard computes stages with a maximum of 8 jobs and at most 2 macOS jobs, and fails on the old ceiling.
- [ ] No job except `All required checks pass` uses `always()`; every lane still runs after a failed or skipped earlier lane.
- [ ] `sensitive-review` is needed only by the aggregate, and a re-run of it restarts no test shard.
- [ ] No lane is removed and the aggregate still needs every lane and every shard.
- [ ] The operations page's stage list, numbers, and measured times match the workflow.
- [ ] The bundled skills are regenerated and both bundled-skill tests pass.
- [ ] One hosted run measured (coordinator).

## Definition of Done

- [ ] Envelope guard red first, then green; `actionlint` clean.
- [ ] Local runs of the `docs-governance` and `release-security` script sets, with un-runnable items recorded.
- [ ] Owning docs updated in the same commits; bundled skills regenerated.
- [ ] Branch pushed to `gitlab` only; no pull request, no `gh`, no push to `origin`.
- [ ] Report at `~/.sanad-delegate/runs/live-tooling/batch-20261215-p1/write-233-ci-eight-jobs/REPORT.md`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
