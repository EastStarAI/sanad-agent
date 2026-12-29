---
title: "Task 142-T1 — Lighten hosted CI"
description: "Drop the half-hourly release-surface timer, make pull requests a light Linux check, run the full OS matrix only for releases, platform paths, explicit opt-in, and one guarded daily schedule, and keep every required check name."
status: done
current_gate: G4
remaining_estimate: 0%
base_branch: main
merge_into: main
---

# Task 142-T1 — Lighten hosted CI

This record describes the original rollout. Release tags no longer start Public CI;
they still start the release workflow and its macOS suite. See the
[active trigger contract](../../../operations/continuous_integration.md).

## Goal

Make hosted CI spend proportional to risk: pull requests run a light Linux check
of the packages they change, while the full OS matrix, mobile lanes, and
`macos-full-suite.yml` run only for releases, platform-path pushes to `main`,
an explicit pull-request opt-in, and one guarded daily run.

## Locked decisions and scope

- Plan 142 decision D14 is owner-approved; do not reopen it.
- Light pull-request check: Linux (`ubuntu-24.04`) only, analyzer plus the lanes
  of the packages the pull request changed (existing path classification),
  `concurrency` with `cancel-in-progress: true`, explicit `timeout-minutes`, and
  docs-only changes skip the heavy lanes.
- Full matrix (`cli-automation`, `native-stt`, `sanad-dev-platforms` on every
  OS, the release tag events, and `macos-full-suite.yml`) runs only for:
  - `push` of release tags (`v*`),
  - `workflow_dispatch`,
  - `push` to `main` touching an automatically detected platform path: native
    platform folders under `client/` and `agent/`, `pubspec.yaml`/`pubspec.lock`,
    build and signing configuration (`client/release/`, `release/`,
    `.github/workflows/`, `.github/actions/`), and install/upgrade scripts,
  - a pull request carrying the opt-in label **`ci-full`**.
- Proposed opt-in label: one label, `ci-full` (not one per OS). It is read at
  run time through the pull-requests API, never from the event payload, because
  `scripts/community/validate_governance.rb` forbids stopping and restarting
  Public CI on label events. Applying the label and re-running the workflow (or
  pushing the next commit) selects the full matrix. Creating the repository
  label itself is a one-line follow-up outside this task because `labels.yml`
  groups are validated as exact sets.
- One scheduled full run per day on `main`, guarded to
  `EastStarAI/sanad-agent` so forks skip it; the schedule is in `ci.yml` and
  `macos-full-suite.yml` runs as a reusable job bound to that scheduled run's
  exact commit inside `All required checks pass` (no detached dispatch).
- `release-surface-verifier.yml` loses its `*/30` schedule and keeps
  `workflow_run` and `workflow_dispatch`.
- Required check names are unchanged (`All required checks pass`,
  `Verify protected review labels`, and the lane job names grepped by release
  tooling and tests). Jobs are skipped by condition, never deleted.
- Out of scope: merging queue rollback work, release/deploy/store behavioral
  changes beyond the triggers named above, and adding new CI lanes.

## Gates

### G0 — Task plan (15 min)
- [x] Write this task file with `base_branch: main`, `merge_into: main`.
- [x] Commit G0 on `ci/142-t1-light-ci`.

### G1 — Triggers and light pull-request check (25 min)
- [x] `release-surface-verifier.yml`: remove the `*/30` `schedule`; keep
      `workflow_run` and `workflow_dispatch`; update comments.
- [x] `ci.yml`: add `push` tags `v*`, the daily `schedule` (`0 3 * * *`), and
      canonical-repository guard on every job (fork-safe for non-schedule events).
- [x] `classify`: diff `push` commits, detect platform paths, read the `ci-full`
      pull-request label at run time, and emit `full`.
      - Evidence: `scripts/ci/pr_label_check.sh` reads `GET /pulls/{number}`
        `.labels` for both workflows, surfaces API/response errors, and exits
        non-zero instead of swallowing them; `scripts/ci/test_pr_label_check.sh`
        covers labeled, unlabeled, API-error, malformed, and missing-number
        cases (5/5). Commits `79e7ede9`, `f7b11d0b`.
- [x] Full-matrix jobs select all OS runners only when `full == 'true'`; light
      pull requests run only `ubuntu-24.04`.
      - Evidence: a full-matrix push (tag/platform/fallback) skips proof reuse
        entirely; the new `light-pr-proof-platform-push` fixture proves a valid
        light pull-request proof keeps `complement=false` and run-every-lane
        (`scripts/ci/test_post_merge_proof.sh`, 19/19). Commit `b49f8db2`.
- [x] Add explicit short `timeout-minutes` to every job that lacked one.
- [x] Docs-only pull requests skip all heavy lanes.

### G2 — Full-matrix workflow triggers (20 min)
- [x] `macos-full-suite.yml` runs on platform-path pushes to `main`,
      `workflow_dispatch`, an opt-in `ci-full` pull request, reusable calls from
      the daily Public CI schedule and from a tag release; fork guard retained.
      - Evidence: gate uses the shared `pr_label_check.sh` helper and fails
        visibly on API errors; platform-path triggers mirror the canonical
        `scripts/ci/platform_paths.txt` including `client/third_party/**`,
        `client/config/prod.json`, `agent/tool/pubspec_overrides*.yaml`,
        `.github/release/**`, `agent/tool/release_*.dart`,
        `scripts/ci/list_test_shard.sh`, and `scripts/ci/dart_sdk_version.txt`;
        `scripts/ci/test_platform_paths.sh` checks 16 platform and 4
        non-platform representative paths against both definitions. Commits
        `f7b11d0b`, `80db7a2e`.
- [x] The macOS suite jobs are skipped unless the gate says run; concurrency
      group and `cancel-in-progress` stay exactly as guarded by
      `ci_post_merge_proof_test.dart`.
- [x] Enforce the D30 hosting envelope: at most 2 concurrent macOS jobs and 4
      concurrent full-matrix jobs.
      - Review r2 finding (D30): resolved. `agent-tests` and `client-tests` cap
        `max-parallel: 2`; Public CI stages jobs so per-stage worst-case active
        jobs are 4 or fewer (classify+history=2, analyzers=4, test shards=4,
        CLI+native=3 with <=2 macOS, sanad/client-web/docs/release=4 with <=1
        macOS), and the scheduled reusable macOS suite runs after every CI job
        (including `cli-automation`, `native-stt`, and `sanad-dev-platforms`)
        with at most 2 macOS jobs. `scripts/ci/test_hosting_envelope.rb` now
        computes full-matrix concurrency per dependency stage and asserts both
        global invariants plus transitive suite ordering
        (`ci: s0=2/0mac s1=4/0mac s2=4/0mac s3=3/2mac s4=4/1mac s5=2/2mac
        s6=1/0mac; macos-suite: s0=1/0mac s1=2/2mac s2=2/2mac`). Docs updated to
        the enforced stages. Commit `a94d1dbc`.
- [x] Release gate: a tag release runs `macos-full-suite.yml` as a reusable job
      on the tag commit before `validate`, `validate` verifies the current run's
      macOS test jobs actually succeeded, and a publishing dispatch rejects
      gate-only/skipped runs.
      - Review r2 finding (preflight): resolved. Cheap `preflight` job validates
        the contract/tag identity and rejects an existing immutable or Draft
        release before the reusable macOS suite; the suite job has
        `needs: preflight`, `validate` needs `[preflight, macos-full-suite]`
        (requiring preflight success) and still requires the suite's actual
        macOS test jobs on a tag. `scripts/ci/test_release_macos_gate.sh` now
        asserts the preflight ordering structurally and passes 6/6 cases.
        Commit `14da36ff`.
- [x] Daily run: `ci.yml` calls `macos-full-suite.yml` as a reusable job on the
      scheduled run's exact SHA and `All required checks pass` requires it on
      `schedule`.
      - Evidence: `macos-full-suite on schedule` replaces the detached
        `gh workflow run` dispatch; all-required `needs` and result check cover
        it. Commit `09a519cb`.

### G3 — Documentation (20 min)
- [x] Update `docs/operations/continuous_integration.md` (pipeline model, lanes,
      full-matrix triggers, schedule, fork guard, macOS full suite section).
      - Review r2 finding (D30 docs): resolved; documents the enforced staged
        concurrency (four concurrent jobs, two macOS per stage) and the
        scheduled reusable suite's ordering after all CI jobs. Commit `a94d1dbc`.
- [x] Update `docs/operations/release_and_signing.md` (macOS full suite trigger).
- [x] Update `docs/qa_maintenance/release_verification.md` (surface verifier has
      no timer; macOS proof timing).
- [x] Update `agent/AGENTS.md` if its CI/macOS statement is stale.
- [x] Documentation states one consistent timing: tag runs the complete macOS
      suite in the release run before `validate`; dispatch publication requires
      verified same-commit test jobs; `validation_only` warns only. Commit
      `a621673a`.

### G4 — Verification and delivery (20 min)
- [x] Parse every `.github/workflows/*.yml` with Ruby YAML and run `actionlint`.
      - Evidence: all 12 workflow files parse; `actionlint -shellcheck=` exits 0
        with no findings on `ci.yml`, `macos-full-suite.yml`, `release.yml`, and
        `release-surface-verifier.yml`. Plain `actionlint` reports only
        pre-existing ShellCheck diagnostics: `ci.yml` 39 issues (SC2012 1,
        SC2016 17, SC2221 4, SC2222 4, SC2251 13) and `release.yml` 3 issues
        (SC2012 1, SC2100 1, SC2295 1); `macos-full-suite.yml` and
        `release-surface-verifier.yml` are clean. New shell helpers and fixture
        scripts pass `shellcheck`. Commit `d70c274d`.
- [x] `ruby scripts/community/validate_governance.rb` (passed: 43 labels, 27
      YAML files, 3 contribution skills, 1 maintainer skill).
- [x] `scripts/ci/check_workflow_fork_guards.rb` and
      `scripts/ci/test_workflow_fork_guards.sh` (passed).
- [x] `bash scripts/ci/test_post_merge_proof.sh` (19/19) and the Agent workflow
      tests with `TMPDIR=/Volumes/Storage/development/.tmp-tests` (rerun with r2
      fixes):
      - Review r2 nit: resolved; unused `gh` dependency check removed from
        `scripts/ci/test_pr_label_check.sh` (5/5 cases, shellcheck clean). Commit
        `96d3345b`.
      - Evidence: Agent tests `ci_post_merge_proof_test.dart`,
        `ci_lane_inputs_test.dart`, `native_runtime_package_contract_test.dart`,
        `native_builder_script_test.dart` (56 passed, 1 skipped); fixtures
        `test_post_merge_proof.sh` 19/19, `test_pr_label_check.sh` 5/5,
        `test_platform_paths.sh` 16+4, `test_release_macos_gate.sh` 6/6,
        `test_hosting_envelope.rb` (global per-stage invariants),
        `test_sync_labels.sh`, `simulate_workflows.rb`,
        `scripts/release/test_promote_release_candidate.sh` 63/63,
        `scripts/release/test_store_dispatch_step.sh`; governance and fork
        guards pass.
- [x] `git mv` this task to `docs/plans/tasks/done/` and update `docs/llms.txt`.
- [x] Commit each gate and push the branch to the `gitlab` backup remote.

## Acceptance Criteria

- [x] Given an ordinary pull request, when CI runs, then only Linux jobs run and
      only the lanes for the changed packages execute; docs-only pull requests
      skip analyzer/test lanes.
- [x] Given a pull request with the `ci-full` label (applied before the run or
      followed by a re-run), when CI runs, then every OS matrix lane runs.
      - Evidence: shared helper fixture proves a labeled PR response selects the
        opt-in and an API error is visible and fails the gate.
- [x] Given a push to `main` touching only `agent/lib/` or `docs/`, when CI runs,
      then the full OS matrix does not run; given a push touching a native
      platform folder, a pubspec, a build/signing file, a workflow, or an install
      script, then it does.
      - Evidence: canonical `platform_paths.txt` + mirrored macos trigger paths
        pass representative path tests, including the review's missing release
        inputs; light-PR -> platform-push fixture does not reuse partial proof.
- [x] Given a release tag, `workflow_dispatch`, or the daily schedule on the
      canonical repository, when CI runs, then the full matrix runs; every job
      of the scheduled workflow carries the canonical-repository guard.
      - Evidence: tag release runs the cheap preflight before the reusable macOS
        suite and `validate` requires the suite's actual jobs; daily schedule
        runs the reusable macOS suite on its own SHA after all CI lanes inside
        `All required checks pass`; staged run stays within four concurrent jobs
        and two concurrent macOS jobs; fork guards and fixtures pass.
- [x] `release-surface-verifier.yml` has no `schedule` trigger and no cron
      faster than daily exists anywhere in `.github/workflows/`.
- [x] `All required checks pass`, `Verify protected review labels`, and every
      lane job name referenced by tests or validators are unchanged.
      - Evidence: governance validator and all Agent workflow contract suites
        pass.
- [x] Workflow YAML parses, validators/tests pass, and documentation describes
      the new lanes.
      - Evidence: YAML parse, actionlint without ShellCheck, fixture scripts,
        and docs consistency updates in `a621673a`.

## Definition of Done

- [x] Workflow YAML parsed and `actionlint` reported with and without shellcheck
      (pre-existing ShellCheck diagnostics listed above; no non-ShellCheck
      findings; clean-lint is not claimed).
- [x] `ruby scripts/community/validate_governance.rb` passes.
- [x] Fork-guard lint and its fixture test pass.
- [x] Post-merge proof harness and Agent workflow contract tests pass.
- [x] Documentation updated in the same change; no stale 30-minute schedule,
      contradictory macOS proof timing, or "every push to main runs macOS full
      suite" statements remain.
- [x] Task moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Branch pushed to `gitlab` backup remote after gate commits.
