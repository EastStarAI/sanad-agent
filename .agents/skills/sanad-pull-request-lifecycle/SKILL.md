---
name: Sanad Pull Request Lifecycle
description: Prepare and deliver a focused Sanad pull request through an isolated worktree, bounded verification, CI repair, protected review, and squash merge. Use this skill for ordinary PR delivery and whenever the user asks to prepare, cut, create, publish, or ship a Sanad RC or Stable release.
---

# Sanad Pull Request Lifecycle

Use this skill after work is accepted and scoped. It is the single owner of the landing sequence and of the backup push after a merge. It may prepare local changes and a review handoff, but it must not push, merge, close an Issue, delete a branch, or mutate repository settings without explicit authorization. A tracker card or a brief can convey explicit human authorization for named actions; having a card never grants authorization by itself.

## Delegated Gate Flow

In the delegated workflow (writer produces the change, reviewer reviews it, the coordinator verifies and lands it), open a **Draft PR after the first accepted gate** so CI runs on every push. Draft-to-Ready conversion, merge, and protected labels remain authorization boundaries unless the brief or a decision in force granted them up front. Mandatory `type/*` and `comp/*` labels are never deferred to review or to merge time.

## Label Gate

An unlabeled pull request is an incomplete deliverable, not a cosmetic gap: without `type/*` and `comp/*` the change cannot be triaged, routed, or reviewed by category, and the protected-label CI job proves nothing about them.

1. Read `.github/labels.yml` before classifying, and never apply a label that is absent from the manifest.
2. Derive the labels from the complete changed-path list (`gh pr diff --name-only`), not from the pull-request summary or from the Issue it closes.
3. Apply the mandatory minimum: exactly one `type/*` and at least one `comp/*`. Add `platform/*` only for platform-specific behavior and a `size/*` entry when the size is material.
4. Apply non-protected labels with `gh pr edit <number> --add-label "<label>,<label>"`, then verify the applied set with `gh pr view <number> --json labels`. Re-verify before handoff whenever later commits change the diff, and repair the set in the same session.
5. `All required checks pass` is never label evidence: the `Verify protected review labels` job checks protected labels only, so a green run can coexist with a pull request that carries no `type/*` or `comp/*` label.
6. A protected review label (`maintainer-reviewed`, `security-reviewed`, `release-reviewed`) is honoured only after that job re-reads it, and label changes start no run of their own. After an authorized maintainer applies or removes one, dispatch the re-verification and watch it:

   ```bash
   gh workflow run protected-labels.yml -f pr_number=<number>
   gh run list --workflow protected-labels.yml --limit 1
   gh run watch <run-id> --interval 30 --exit-status --compact
   ```

   A protected label that was never followed by a dispatch leaves the aggregate check stale, so report it instead of treating the previous green result as current.
7. Re-check protected labels against the current head immediately before the merge. `main` requires the head to contain the current `main` tip and merges never wait for a queued run, so nothing re-reads a label after a green run: read the `completed_at` of the latest Public CI run's `Verify protected review labels` job, read `GET /issues/N/events` for `labeled` and `unlabeled` events on a protected label after that time, and dispatch the re-verification above when any exist or the data is ambiguous. Require a green `All required checks pass` on the same head before merging.

## Prepare

1. Confirm the owning Issue or plan, acceptance criteria, dependencies, and required protected-review labels.
2. Search for an existing branch or pull request before creating another.
3. Use an isolated worktree for parallel, broad, risky, or review-bound work. Follow the repository's worktree runtime and FVM contracts.
4. Read the closest `AGENTS.md` before editing and update owning documentation in the same change.

## Implement and Verify

1. Keep the diff focused and reusable; do not mix unrelated cleanup.
2. Add focused tests and run the affected analyzer. Run focused tests through the shared runner (`sanad-dev test [--] <test args...>`; `.agents/skills/sanad-agentic-developer/SKILL.md` §4.1) and keep analyzer output bounded while preserving exit status.
3. Review the full diff and scan for secrets, personal paths, private infrastructure, generated output, and dependency changes.
4. Update the owning task checklist and evidence only after verification. When a task or plan is completed as part of the PR, move its file via `git mv` (task plan from `docs/plans/tasks/<name>.md` to `docs/plans/tasks/done/<name>.md`, or roadmap/major plan from `docs/plans/<name>.md` to `docs/plans/done/<name>.md`) and include the file relocation in the PR commit. This move is a merge precondition; a completed plan still in the active folder blocks merge.
5. Commit inside the owning checkout or worktree with a descriptive, plan-referenced message.
6. Push the branch (the review head) to the authorized remote once before opening or updating the pull request. When the brief restricts pushes — for example local mode where only a backup remote is named and the hosting remote is unavailable — follow that restriction instead.
7. Use a Conventional Commits pull-request title. The human PR will be squash merged, so the title must describe the final commit.
8. Write the pull request with Problem/Goal, linked `Closes #...`, Changes, Verification (including any large deviation from the task file's size estimate), risk, cross-platform impact, documentation, and rollback.
9. Apply the mandatory labels before creating the pull request, following the Label Gate above: exactly one `type/*` and at least one `comp/*`, plus `platform/*` only when the scope is platform-specific and `size/*` when the size is material. For any required protected positive-review label (`maintainer-reviewed`, `security-reviewed`, or `release-reviewed`), report why it is required and ask the responsible maintainer for explicit authorization after presenting the review evidence; never add a protected label merely to make CI pass. If authorization is withheld or unavailable, leave the label absent and report the merge blocker.
10. Never use `git stash`: its list is shared by every worktree.

Before the report, run the landing checks once: `test/guards` of every changed package, and from the root with `LC_ALL=en_US.UTF-8`: `ruby scripts/ci/check_plan_numbers.rb` and `ruby scripts/ci/check_done_gates.rb main`.

## Release Delivery Route

When the request is for an RC or Stable release, read and follow
[references/release-delivery.md](references/release-delivery.md). A direct
request for an exact release or the unambiguous next Stable release supplies the
bounded commit/push/PR/merge/tag authorization defined there; it never supplies
the final publication approval. Keep ordinary PR invocations on this main file
so they do not load release-only procedure tokens.

## CI Repair Loop

1. Inspect the first failing affected job and its bounded evidence.
2. Fix the root cause; never hide a failure by weakening a check or marking an affected lane skipped.
3. Repeat focused local verification before updating the review branch.
4. Stop after a bounded repair loop and report the unresolved blocker rather than churning.
5. Fork-origin jobs must work without signing, deployment, or repository secrets.

## CI Following

Only the agent landing the change follows its CI. Run one bounded watch command and wait for its result: the repository monitor below (or `gh run watch <run-id> --interval 30 --exit-status --compact` for a single run). Never wrap `gh` or any hosting CLI in a shell loop (`for`, `while`, or `until`). Writers and reviewers never poll CI.

```bash
fvm dart run scripts/workflow_guards/bin/pr_checks_watch.dart <pr-number>
```

`pr_checks_watch.dart` polls `gh pr checks --json` every 30 seconds (default and minimum; `--interval 5` is rejected with exit 2), stops on the first failed check (fail-fast), enforces a 7-minute maximum, prints bounded per-poll summaries, and preserves its exit status (0 success, 1 first failure, 124 timeout). It is Windows-safe (no `for /f` parsing) and cross-platform; see `scripts/workflow_guards/README.md` for flags and exit codes.

## Merge, Rebase, and Conflict Safety

Resolving a conflict must be fail-closed, especially on Windows where transient `cmd` quoting/expansion can corrupt a resolved file:

1. Prefer an explicit three-way reconstruction when the merge driver is ambiguous. With both trees staged, extract the stages and rebuild the file deterministically:
   - base: `git show :1:<path>`
   - ours (HEAD / target): `git show :2:<path>`
   - theirs (incoming / feature): `git show :3:<path>`
   Then resolve into the working tree using explicit argument arrays or tracked tooling; never pipe a resolved file through hand-built `for /f` or quoted `cmd` one-liners.
2. Before staging a resolved file, run the reusable validation gate:

   ```bash
   fvm dart run scripts/workflow_guards/bin/merge_validate.dart <resolved-file>...
   ```

   It rejects leftover conflict markers (`<<<<<<<`, `=======`, `>>>>>>>`) and corrupt JSON/JSONL syntax, and exits nonzero (3 markers, 4 syntax, 2 usage/missing) so `git add` refuses a corrupt file.
3. Re-run the focused syntax check or affected tests for the resolved file before staging: analyzer for Dart, `flutter test`/`dart test` for behavior, strict JSON parse for data files.
4. Never `git add` (or force-commit) a file with markers or syntax corruption; reconstruct and re-validate instead.

No broad merge framework is introduced here: these are the smallest fail-closed guards with regression coverage.

## Pre-Merge Handoff

Before merge, update the branch from current `main`, inspect the complete resulting diff, rerun affected checks, resolve review conversations, and confirm the mandatory non-protected label set (exactly one `type/*`, at least one `comp/*`, plus any `platform/*` or `size/*` that reflects the change) together with the protected labels and `All required checks pass`. Confirm the merge precondition: the completed task plan or plan has been moved to its `done/` folder and `docs/llms.txt` is updated. Preserve human attribution through Git authorship, appropriate `Co-authored-by` trailers, and release notes.

Check `BEHIND` first, before any CI wait — never wait for CI on a behind head. A branch that falls behind cannot merge, because `main` requires the head to contain the current `main` tip. The merge sequence is: `gh pr update-branch <number>` → CI once → protected-label re-check → `gh pr merge <number> --squash --match-head-commit <sha>` → push the merged target branch to the configured backup remote → remove the worktree and branch. The backup push happens after every successful merge, on any branch, before cleanup; a failed backup push leaves the delivery incomplete and is reported, never silently ignored. After each merge, update the next queued PRs at once so their CI runs in parallel. A rejection because the branch moved again restarts the sequence, at most three times; then stop and report the blocker rather than looping.

Squash merge only after the required human decision. Then verify the final commit and linked Issue state, and delete the branch only when authorized. No lifecycle step that merges, closes work, or changes protection may run without explicit authorization.
