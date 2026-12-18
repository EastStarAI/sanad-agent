---
title: "Prepare Stable release v1.0.29"
status: complete
current_gate: closed
remaining: "none"
---

# 633 — Prepare Stable release v1.0.29

## Goal

Prepare the Stable `v1.0.29` metadata release pull request from current `main`
(`a320626d`): raise both packages to `1.0.29+29`, refresh the release contract
through the release tool, write the release notes, Agent changelog, and curated
store copy from merged changes since `v1.0.28`, and prove the release validates
against the deployed hosted Backend.

## Gates

### G1 — Task plan
- [x] Confirm task number 633 is free on `main` and open PRs; record goal, gates, acceptance.

### G2 — Version and contract
- [x] Run `release_tool.dart prepare-release --version 1.0.29 --build-number 29`; never hand-edit generated values.
- [x] Run `check-preparation` and `validate-contract`.

### G3 — Release prose
- [x] Write `release/release-notes.md` from merged PRs in `v1.0.28..origin/main`, retaining the Windows unsigned-build disclosure and iOS build note.
- [x] Replace the `agent/CHANGELOG.md` 1.0.29 placeholder with Agent-side changes.

### G4 — Store copy
- [x] Write `release/store-whats-new.en.txt` and `.ar.txt` for 1.0.29.
- [x] Pass `scripts/release/store_whats_new.py` for Play and App Store limits.

### G5 — Hosted server dependency audit
- [x] Audit merged changes touching hosted wire/relay/registration/capabilities against the deployed Backend; report in the run out-dir only.

### G6 — Verification and delivery
- [x] Run focused validators/tests from the release-delivery SOP; review the full diff.
- [x] Push branch and open `chore(release): prepare v1.0.29` PR.

### G7 — Follow-up merge
- [x] Include #513 (merged to main as cde9d43e)

## Acceptance criteria

- [x] Both packages are `1.0.29+29`, contract/tag/artifact filenames are consistent, and the contract validator passes.
- [x] `release/release-notes.md`, `agent/CHANGELOG.md`, and both store copy files describe 1.0.29 and pass their validators.
- [x] The hosted Backend compatibility audit states whether any server change is required and cites the proving code.
- [x] Focused release preparation test, analyzers, and store copy validator pass; `verify_metadata_release_diff.sh` reports only the intentional task-plan and store-copy paths outside its 12-file narrow exception.

## Definition of Done

- [x] Prepared commits pushed on `chore/release-v1.0.29`; PR opened with no attribution lines.

## Follow-ups

- Optional cloud parity: the hosted Backend `DeviceCapabilities` schema does not
  yet declare the additive `agent_version` and `pending_steer_send_now_v1`
  capability keys; the deployed schema ignores them safely, so cloud Clients
  treat them as absent until a Backend change preserves them.
