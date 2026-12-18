---
title: "Fix store publication dispatch run id after candidate promotion"
status: complete
current_gate: closed
remaining: "none"
---

# 636 — Store dispatch passes the tag run id after candidate promotion

## Goal

A Stable release promoted from a validated `workflow_dispatch` candidate reaches
Google Play and the App Store with no manual step: `store-publication-dispatch`
passes the promoted candidate run id as `release_run_id` so `release-stores.yml`
finds the `client-android` and `client-ios-private` artifacts, while every other
path keeps the current release workflow run id (`github.run_id`).

## Locked decisions and scope

1. **Reuse existing candidate outputs.** `candidate` already exposes `mode` and
   `candidate_run_id`; no new job output is added.
2. **Gate on `mode == 'promote'`.** Never use `verdict` (`shadow` is
   `would-promote` with `mode=rebuild`) or a non-empty `candidate_run_id`
   (populated on failed-verification/`shadow` rebuild paths).
3. **Fail closed.** If `mode == 'promote'` and `candidate_run_id` does not match
   `^[1-9][0-9]*$`, record `status=failed`, annotate, write the summary, and make
   no `gh` call.
4. **Keep the gate.** `store-publication-dispatch` keeps
   `needs: [validate, publish, client-download-aliases, candidate]` plus
   `always() && !cancelled()` and the existing channel/switch conditions, so a
   skipped `candidate` on a non-tag publication dispatch still runs. Do not add a
   candidate-success test to the store gate.
5. **Minimal surface.** No `lib/` change. `.github/workflows/release-stores.yml`
   behavior is unchanged (its `head_sha == tag commit` guard binds the named run);
   only its input description/comment is updated. No new production script.
6. **Out of scope:** requiring workflow identity in the manual store resolver
   beyond the existing `head_sha` binding, any live repository variable/tag
   operation, any real workflow dispatch, and any change to `deploy.yml` or store
   signing/publishing.

## Gates

### G1 — Task plan

- [x] Confirm the pinned tree has no task numbered 636; the duplicate checker
      validates the new file after it is added.
- [x] Apply critique items 1–5 to this plan and commit
      `docs/plans/tasks/636-store-dispatch-candidate-run.md` on
      `fix/636-store-dispatch-candidate`; push and open the Draft PR
      (`Closes #636`).

### G2 — Failing-first contract check

- [x] In `.github/workflows/ci.yml` `release-security` (`Validate workflow trust
      boundaries`, lines 1045–1215), replace the
      `needs: [validate, publish, client-download-aliases]` count assertion (line
      1196) with one parsed-YAML check covering both jobs:
      `production-assets` keeps exactly `validate`, `publish`,
      `client-download-aliases`; `store-publication-dispatch` gets those three
      plus `candidate` (its `needs` is at `.github/workflows/release.yml:1452`
      and its job gate is at `:1453–1456`).
- [x] In the same check, pin the normalized `store-publication-dispatch` job gate
      and inspect only the named `Dispatch the store workflow at the released tag`
      step: its three `env` values must equal complete expressions assembled in
      Ruby from `36.chr + 123.chr * 2`, the expected context path, and
      `125.chr * 2` (with surrounding spaces); its run body must contain
      `--ref "$RELEASE_TAG"`, `-f release_run_id="$artifact_run_id"`, the literal
      promote gate `if [[ "$CANDIDATE_MODE" == promote ]]; then`, and the
      `[[ "$CANDIDATE_RUN_ID" =~ ^[1-9][0-9]*$ ]]` guard. Scope the SHA pin to the
      `resolve` `identity` step in `.github/workflows/release-stores.yml` and
      check the run lookup, tag comparison, and `exit 1` rejection together; cut
      any free-floating grep.
- [x] Use a quoted Ruby heredoc so the CI `run` body contains no raw expression
      opener even in comments.
- [x] Run the fail-fast trust-boundary command against the unmodified
      `release.yml` and record the expected nonzero exit and the named assertion
      (`missing candidate dependency`); replace the old count check before this
      run so it cannot fail first for an unrelated reason.
  - Evidence (red): exit 1, `missing candidate dependency for store-publication-dispatch`.
  - Evidence (green after G3): exit 0.

### G3 — Fix, behavior test, and operator docs

- [x] `.github/workflows/release.yml` `store-publication-dispatch` (anchors:
      candidate outputs `:200–216`; candidate summary `:332–342`; candidate
      re-upload `:354–364`; lane skips `client-linux-web` if `:922`,
      `client-android` if `:985`, `client-macos` if `:1032`, `client-windows` if
      `:1099`, `client-ios` if `:1164`, `assemble` `:1226`; job `needs` `:1452`
      and gate `:1453–1456`): add `candidate` to `needs`; add `CANDIDATE_MODE`,
      `CANDIDATE_RUN_ID`, `TAG_RUN_ID` env; compute `artifact_run_id` so that if
      mode is exactly `promote`, the step dispatches only with a valid candidate
      ID (`^[1-9][0-9]*$`), and if it is invalid, records `status=failed`,
      annotates, writes the summary, and makes no `gh` call; otherwise it
      dispatches with the current run ID (`github.run_id`), irrespective of any
      selected candidate ID, when the existing job gate is met. Dispatch with
      `--ref "$RELEASE_TAG"` and `-f release_run_id="$artifact_run_id"`; keep the
      step nonfatal on both invalid ID and `gh` failure
      (`.github/workflows/release.yml:1484–1501`). Emit the recovery command with
      actual validated values on `gh` failure; for an invalid ID, report no usable
      ID and point to the candidate summary/runbook rather than guessing the tag
      run.
- [x] Add the focused fake-`gh` behavior check
      `scripts/release/test_store_dispatch_step.sh` (extracted dispatch step, no
      live dispatch, no new production script) and call it from `ci.yml`
      `release-security`: valid promotion → candidate ID; rebuild/shadow with a
      stale candidate ID and empty/skipped mode → current run ID; empty, zero, or
      malformed promote ID → no call, failed summary, annotation; simulated `gh`
      failure → failed summary, annotation, successful step exit.
  - Evidence: `scripts/release/test_store_dispatch_step.sh` exited 0
    (`Store dispatch step tests passed.`), covering promote-valid,
    rebuild-stale, shadow-stale, skipped-candidate, promote-empty, promote-zero,
    promote-malformed, and gh-failure.
- [x] `.github/workflows/release-stores.yml`: update the optional
      `release_run_id` input description/comment for both artifacts
      (`client-android` and `client-ios-private`) and the candidate-run case; keep
      the input optional (empty rebuilds Play and skips the iOS upload,
      `release-stores.yml:107–118,125–134`).
- [x] Update `docs/operations/release_and_signing.md` (lines `:80–82`,
      `:566–570`, `:746–752`, `:788–815`) and
      `docs/qa_maintenance/release_verification.md` (lines `:336`, `:526–543`):
      remove the stale "same `needs`"/"exact gate" claim (also in
      `.github/workflows/release.yml:1443–1449` and `.github/workflows/ci.yml:1189–1192`)
      and state the shared publication prerequisites and parallel start with one
      extra already-resolved `candidate` dependency for outputs. Document where
      to find the verified candidate ID (the tag run's candidate summary at
      `release.yml:332–342`), the 14-day retention on the artifact-producing run
      (not a new window starting at promotion), and put the canonical recovery
      command in the operations runbook linked from QA:
      `gh workflow run release-stores.yml --repo EastStarAI/sanad-agent --ref "$RELEASE_TAG" -f release_run_id="$ARTIFACT_RUN_ID"`.
      Use the verified candidate ID for promotion and the current release run ID
      for rebuild/non-tag publication. Note that a stale ID after expiry does not
      trigger a Play rebuild (omit it for that fallback) and that a direct App
      Store submit cannot recreate or upload the IPA
      (`appstore-submit.yml:3–5`).
- [x] Rerun the fail-fast trust-boundary command and
      `scripts/release/test_store_dispatch_step.sh`; both must exit zero.
  - Evidence: both commands exited 0; `shellcheck` on the extracted dispatch
    step is clean.

### G4 — Verification and delivery

- [x] Run focused verification: fail-fast trust-boundary command, fake-`gh`
      behavior test, `actionlint` on the edited workflows (confirm no new
      findings against the baseline), `LANG=en_US.UTF-8 ruby
      scripts/community/validate_governance.rb`, and
      `ruby scripts/ci/check_plan_numbers.rb`. Review the full diff.
  - Evidence after merging latest `origin/main` (`9cbc351d`):
    `scripts/release/test_store_dispatch_step.sh` exited 0; the extracted
    trust-boundary step exited 0; `actionlint` finding counts match baseline
    (ci.yml 39, release.yml 3, release-stores.yml 0; shellcheck on the extracted
    dispatch step clean); governance validator and plan-number checker exited 0.
- [x] Tick gates and record verification evidence in this file; commit and push.
- [x] Merge latest `origin/main` into the branch (never rebase), resolve
      conflicts, rerun changed test files one at a time plus the trust-boundary
      step and `actionlint` on the edited workflows, push, and mark the PR ready.
      Name the protected labels later required by the coordinator
      (`maintainer-reviewed` for `.github/workflows/*`, `release-reviewed` for
      release workflow/docs paths); never add labels yourself. Verify mandatory
      PR classification and current-head required checks; do not claim labels or
      hosted verification before they exist.
  - Evidence: merged `origin/main` (`9cbc351d`) into the branch at merge commit
    `67333c16` with no conflicts; reran the behavior test and trust-boundary step
    one at a time after the merge and both exited 0. Protected labels and hosted
    checks were not applied or claimed here.

## Acceptance Criteria

- [x] On a promoted tag run (`candidate.outputs.mode == 'promote'`) with a valid
      candidate ID (`^[1-9][0-9]*$`), `store-publication-dispatch` dispatches
      `release-stores.yml` with `release_run_id` equal to the promoted candidate
      run id.
- [x] If mode is exactly `promote`, the step dispatches only with a valid
      candidate ID. If it is invalid, the step records `status=failed`,
      annotates, writes the summary, and makes no `gh` call. Otherwise it
      dispatches with the current run ID, irrespective of any selected candidate
      ID, when the existing job gate is met.
- [x] Simulated `gh` failure records a failed summary and error annotation with
      the actual validated recovery command (or no-guess guidance for an invalid
      ID), and the step still exits zero.
- [x] `release-stores.yml` behavior is unchanged; its `resolve` step still
      refuses a named run whose `head_sha` differs from the tag commit.
- [x] The trust-boundary CI contract check fails against the old workflow with
      the named assertion and passes after the fix; the fake-`gh` behavior test
      covers every promotion/rebuild/invalid-ID/failure case.
- [x] Docs describe candidate ID discovery, the canonical recovery command,
      artifact retention on the producing run, and the optional input's
      empty-ID behavior.

## Definition of Done

- [x] Focused commands pass (fail-fast form):
      ```bash
      (
        set -eo pipefail
        tmp=$(mktemp -d "${TMPDIR:-/tmp}/store-dispatch.XXXXXX")
        trap 'rm -rf "$tmp"' EXIT
        ruby -ryaml -e 'job = YAML.load_file(".github/workflows/ci.yml").dig("jobs", "release-security"); step = Array(job && job["steps"]).find { |s| s["name"] == "Validate workflow trust boundaries" }; abort("trust-boundary step missing") unless step && !step["run"].to_s.strip.empty?; print step["run"]' > "$tmp/step.sh"
        bash -n "$tmp/step.sh"
        bash -e "$tmp/step.sh" 2>&1 | tail -5
      )
      ```
  - `scripts/release/test_store_dispatch_step.sh`
  - `actionlint .github/workflows/release.yml .github/workflows/release-stores.yml .github/workflows/ci.yml`
    (baseline findings only: release.yml SC2100@78, SC2012@1012, SC2295@1075;
    ci.yml SC2221/SC2222@77, SC2251@1046; release-stores.yml clean)
  - `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb`
  - `ruby scripts/ci/check_plan_numbers.rb`
- [x] Docs updated; the nearest owner is root `AGENTS.md:27–28`; no nested
      contract exists in the touched paths and no law change is required; no
      `lib/` file is touched, so the File Size Ratchet is unaffected (no
      ratchet-suite runs or extraction work).
- [x] Task gates ticked with verification evidence; branch merged with latest
      `origin/main` (never rebased), pushed, and the PR marked ready for
      protected review; protected labels and hosted verification are coordinator
      responsibilities and are not claimed here.
