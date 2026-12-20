---
title: "Task 142-T1 — Lighten hosted CI"
description: "Drop the half-hourly release-surface timer, make pull requests a light Linux check, run the full OS matrix only for releases, platform paths, explicit opt-in, and one guarded daily schedule, and keep every required check name."
status: active
current_gate: G1
remaining_estimate: 80%
base_branch: main
merge_into: main
---

# Task 142-T1 — Lighten hosted CI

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
  `macos-full-suite.yml` follows that scheduled run through `workflow_run`.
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
- [ ] `classify`: diff `push` commits, detect platform paths, read the `ci-full`
      pull-request label at run time, and emit `full`.
  - Review finding (ci-full): read labels from `GET /pulls/{number}` `.labels`,
    surface API errors, and cover both workflows with simulation/fixtures.
- [x] Full-matrix jobs select all OS runners only when `full == 'true'`; light
      pull requests run only `ubuntu-24.04`.
  - Review finding (proof reuse): Linux-only proof must not suppress full-matrix
    lanes; make proof OS-aware or skip proof reuse when `full=true`, and add a
    light-PR -> platform-push regression case.
  - Review finding (D30): cap full-matrix macOS jobs at 2 and overall concurrent
    jobs at 4.
- [x] Add explicit short `timeout-minutes` to every job that lacked one.
- [x] Docs-only pull requests skip all heavy lanes.

### G2 — Full-matrix workflow triggers (20 min)
- [ ] `macos-full-suite.yml` runs on platform-path pushes to `main`, release
      tags `v*`, `workflow_dispatch`, an opt-in `ci-full` pull request, and the
      daily scheduled Public CI run via `workflow_run`; fork guard retained.
  - Review finding (ci-full): the macOS gate must read `GET /pulls/{number}`
    `.labels` and fail visibly on API errors.
  - Review finding (platform paths): cover `client/third_party/**`,
    `client/config/prod.json`, `agent/tool/pubspec_overrides*.yaml`, and other
    release build inputs in both workflows; share one definition where possible
    and test representative paths.
  - Review finding (release gate): a tag must not race its macOS evidence and
    the gate must reject runs whose macOS jobs all skipped; run the suite for
    the tag SHA as a reusable workflow and require those jobs.
  - Review finding (daily run): bind the macOS follow-up to the scheduled run's
    SHA and keep it inside `All required checks pass`.
- [x] The macOS suite jobs are skipped unless the gate says run; concurrency
      group and `cancel-in-progress` stay exactly as guarded by
      `ci_post_merge_proof_test.dart`.
- [ ] Enforce the D30 hosting envelope: at most 2 concurrent macOS jobs and 4
      concurrent full-matrix jobs.

### G3 — Documentation (20 min)
- [ ] Update `docs/operations/continuous_integration.md` (pipeline model, lanes,
      full-matrix triggers, schedule, fork guard, macOS full suite section).
  - Review finding (docs): state one consistent rule for when macOS proof is
    produced and required, matching the release gate.
- [ ] Update `docs/operations/release_and_signing.md` (macOS full suite trigger).
  - Review finding (docs): remove the contradiction about proof before/after tag.
- [x] Update `docs/qa_maintenance/release_verification.md` (surface verifier has
      no timer).
- [x] Update `agent/AGENTS.md` if its CI/macOS statement is stale.

### G4 — Verification and delivery (20 min)
- [ ] Parse every `.github/workflows/*.yml` with Ruby YAML and run `actionlint`.
  - Review finding (lint): report `actionlint` with and without shellcheck; do
    not claim clean lint while shellcheck diagnostics remain.
- [x] `ruby scripts/community/validate_governance.rb`.
- [x] `scripts/ci/check_workflow_fork_guards.rb` and
      `scripts/ci/test_workflow_fork_guards.sh`.
- [ ] `bash scripts/ci/test_post_merge_proof.sh` and the Agent workflow tests:
      `fvm dart test test/tool/ci_post_merge_proof_test.dart
      test/tool/ci_lane_inputs_test.dart test/tool/native_runtime_package_contract_test.dart
      test/tool/native_builder_script_test.dart` in `agent/` with
      `TMPDIR=/Volumes/Storage/development/.tmp-tests`.
  - Review finding (fixtures): add the light-PR -> platform-push proof case and
    workflow simulation/fixture coverage for the new behavior.
- [x] `git mv` this task to `docs/plans/tasks/done/` and update `docs/llms.txt`.
- [x] Commit each gate and push the branch to the `gitlab` backup remote.

## Acceptance Criteria

- [x] Given an ordinary pull request, when CI runs, then only Linux jobs run and
      only the lanes for the changed packages execute; docs-only pull requests
      skip analyzer/test lanes.
- [ ] Given a pull request with the `ci-full` label (applied before the run or
      followed by a re-run), when CI runs, then every OS matrix lane runs.
  - Review finding (ci-full): the label endpoint was invalid and errors were
    swallowed; fixture must prove a labeled PR selects the full matrix and an
    API error is visible.
- [ ] Given a push to `main` touching only `agent/lib/` or `docs/`, when CI runs,
      then the full OS matrix does not run; given a push touching a native
      platform folder, a pubspec, a build/signing file, a workflow, or an install
      script, then it does.
  - Review finding (proof reuse): partial proof must not suppress full-matrix OS
    lanes or tags.
  - Review finding (platform paths): the listed release inputs must be covered.
- [ ] Given a release tag, `workflow_dispatch`, or the daily schedule on the
      canonical repository, when CI runs, then the full matrix runs; every job
      of the scheduled workflow carries the canonical-repository guard.
  - Review finding (daily run): bind the macOS suite to the scheduled SHA inside
    the required aggregate.
  - Review finding (release gate): a tag run must carry its own same-SHA macOS
    evidence without racing.
  - Review finding (D30): full-matrix concurrency stays within 2 macOS and 4
    total jobs.
- [x] `release-surface-verifier.yml` has no `schedule` trigger and no cron
      faster than daily exists anywhere in `.github/workflows/`.
- [ ] `All required checks pass`, `Verify protected review labels`, and every
      lane job name referenced by tests or validators are unchanged.
  - Review finding (release gate): preserve the release gate and required check
    compatibility while sequencing macOS evidence before release jobs.
- [ ] Workflow YAML parses, validators/tests pass, and documentation describes
      the new lanes.
  - Review finding (docs): documentation must agree on the macOS proof timing.

## Definition of Done

- [ ] Workflow YAML parsed and `actionlint` reported with and without shellcheck
      (pre-existing shellcheck diagnostics listed, no new non-shellcheck findings).
  - Review finding (lint): the clean-lint claim was not reproduced.
- [x] `ruby scripts/community/validate_governance.rb` passes.
- [x] Fork-guard lint and its fixture test pass.
- [ ] Post-merge proof harness and Agent workflow contract tests pass.
  - Review finding (proof reuse/fixtures): include the new regression and
    simulation cases.
- [ ] Documentation updated in the same change; no stale 30-minute schedule,
      contradictory macOS proof timing, or "every push to main runs macOS full
      suite" statements remain.
  - Review finding (docs): one consistent statement of when macOS proof is
    produced and needed.
- [x] Task moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Branch pushed to `gitlab` backup remote after gate commits.
