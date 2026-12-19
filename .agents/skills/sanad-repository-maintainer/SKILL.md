---
name: Sanad Repository Maintainer
description: Maintain the public Sanad Agent repository through its tracked governance, review labels, protected checks, fork-safety rules, and verified GitHub workflows.
---

# Sanad Repository Maintainer

Use this skill when maintaining `EastStarAI/sanad-agent`. It is written for human maintainers and for development agents acting on their behalf. Read-only inspection is safe by default. An agent must obtain explicit authorization from the responsible human before any GitHub mutation.

## Start With Repository State

1. Confirm the target repository, authenticated GitHub account, available repository role, default branch, and current commit.
2. Read `.github/GOVERNANCE.md` and the nearest tracked manifest or documentation page for the surface being maintained.
3. Compare tracked desired state with the live repository before proposing a mutation.
4. Report drift, missing permission, and rollback impact before changing live state.
5. Query the postcondition after every mutation; an accepted API request is not evidence that the intended state is live.

Never hardcode mutable rule, category, run, branch, webhook, or secret identifiers. Discover them from the target repository when needed.

## Permission Boundary

GitHub roles and organization policies may change. Verify the live permission instead of assuming it from a username.

- Public/read access may inspect metadata, Issues, Discussions, pull requests, checks, workflows, and other public repository state.
- Triage-capable maintainers may classify work and manage ordinary labels or Issue/Discussion state within project governance.
- Write or maintain access may update review branches and merge an eligible pull request when project policy and human authorization allow it.
- Administrative repository settings, branch protection or rulesets, Actions permissions, secrets, webhooks, security features, and organization-owned surfaces require the corresponding live administrative permission and separate action-specific authorization.

If the authenticated role cannot perform an operation, stop. Do not seek a bypass, weaker setting, alternate token, or unrelated organization permission.

## Pull Requests and Protected Review

1. Require a Conventional Commits title, common ancestry with current `main`, resolved conversations, and the latest successful `All required checks pass` result.
2. Map changed paths to `maintainer-reviewed`, `security-reviewed`, and `release-reviewed` using `.github/GOVERNANCE.md` and `.github/workflows/ci.yml`.
3. Apply a protected review label only after an authorized maintainer confirms the corresponding review. A label is review evidence, not a mechanism for hiding a failure. A coordinator applies one only when a decision in force covers it, after its own review of the diff, with an evidence comment. Label changes start no run of their own, so after applying or removing one, dispatch `protected-labels.yml` with the pull request number and confirm the re-verification run and the resulting aggregate check; rerun an orphaned aggregate job.
4. Preserve read-only, secret-free execution for fork pull requests.
5. Merge only through the repository's enabled squash flow and only after the responsible maintainer authorizes the merge. The merge precondition includes the completed task plan or plan being moved to its `done/` folder with `docs/llms.txt` updated, and the merge order checks `BEHIND` first, before any CI wait — never wait for CI on a behind head. `main` requires the pull-request head to contain the current `main` tip, and there is no merge queue, so the sequence is fixed:
   1. Update the branch with `gh pr update-branch <number>` when it is behind, and resolve conflicts with the repository's fail-closed merge procedure.
   2. Verify the head commit, the complete diff, resolved conversations, and the mandatory non-protected label set.
   3. Re-check the protected labels against the current head: read the `completed_at` of the latest Public CI run's `Verify protected review labels` job, read `GET /issues/N/events` for `labeled` and `unlabeled` events on a protected label after that time, and dispatch `protected-labels.yml` when any exist or the data is ambiguous; require a green `All required checks pass` on the same head before continuing.
   4. Merge with `gh pr merge <number> --squash --match-head-commit <sha>`. A rejection because the branch is behind restarts step 1, at most three times, then stop and report the blocker instead of retrying again.

   After each merge, update the next queued pull requests at once so their CI runs in parallel. The merge agent owns branch freshness, conflicts, and the label re-check; a coordinator only reviews and dispatches.
6. Verify the resulting default-branch commit, CI result, branch cleanup, and any bounded downstream notification.

Use short status queries. Do not leave indefinite watch or follow commands running.

## Managed Repository Surfaces

- Treat `.github/labels.yml`, `.github/discussion-categories.yml`, and `.github/branch-protection.yml` as desired-state manifests.
- Dry-run or compare first, apply only the intended drift correction, then verify idempotency.
- Preserve the stable aggregate check, current protected-review model, resolved-conversation requirement, force-push and deletion blocks, and documented merge policy unless an approved governance change explicitly replaces them.
- Keep Issue Forms, Discussion categories, support routes, CODEOWNERS, and public documentation consistent with their tracked sources.
- Keep the Discord feed limited to merged pull requests and published Stable Releases announced after their Production assets deploy. Do not add raw Issues, CI runs, security events, fork activity, or direct-push notifications.

## Release Boundaries

Mechanics live in the release delivery procedure (`sanad-pull-request-lifecycle` release reference and the tracked release/operations documentation). These governance rules apply to every release:

- Ask the user first unless a decision in force covers it: releases and tags, production deploys, store submissions, deleting orphan resources.
- Before any release, list merged server-side dependencies; if one is not deployed, say what breaks and get the deploy or a go-ahead first.
- A release-preparation PR merges before the validation candidate; the release contract keeps a stable marketing version and the release candidate's identity comes from the tag; notes stay short and user-facing.
- User-added checks are release blockers; "pre-existing" never overrides one; server CPU/RAM during an operation is part of the check.
- Never dispatch a release candidate while a full macOS test suite is running.
- A failed approved tag is fixed on main: delete the SAME tag and its Draft, re-push it on the verified commit, and never bump the version; rerun known slow-runner timeouts first; only the authorized maintainer touches tags, and the user is told.
- A PR that changes the FFI ABI is accepted on the next main candidate before any tag.

## Secret and Security Handling

- Never read, print, copy, log, comment, or commit a secret value. Inspect only secret names and update metadata when necessary.
- Never place credentials in workflow inputs, artifacts, pull-request comments, or evidence files.
- Do not use `pull_request_target` to obtain secrets for fork code.
- Route undisclosed vulnerabilities through Private Vulnerability Reporting; do not recreate their contents in public Issues or Discussions.
- Security, webhook, or secret rotation requires explicit authorization and a bounded verification and rollback plan.

## Excluded Procedures

This repository-maintenance skill does not define release publication, signing, installer or update publication, Appcast management, TestFlight delivery, Web deployment, production deployment, DNS, or TLS procedures. Use the separately reviewed release or operations procedure that owns those actions; the release governance rules above still apply.

When target identity, permission, review evidence, authorization, or rollback is ambiguous, stop before mutation and request the missing decision.