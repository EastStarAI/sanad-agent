---
name: Sanad Pull Request Review
description: Review a Sanad pull request against its owning Issue, plan, contracts, tests, security boundaries, and protected-path label requirements.
---

# Sanad Pull Request Review

Use this skill for evidence-first review. It serves the **reviewer** and **critic** roles (D35) and is not loaded for writer or landing work. As the independent reviewer you run in a separate session with fresh context from the implementer (D51); a different model from the implementer is only a preference, never a requirement, and this skill names no model. If no separate reviewer session can be used, you fail closed with no substitute and state the gap explicitly in the report. The critic role is read-only: it reviews the study or design and reports findings without editing files. You review the change inside the isolation boundary and never claim an approval you cannot verify.

Load every skill your brief lists. For the external skills (`ponytail`, the `graphify` wrapper with its Home upstream guide) the install recipe and readiness are in `docs/agent_engine/capability_runtime.md`; the shared load directive and guardrails are in `sanad-orchestrator` (`references/delegation-and-briefs.md` "Brief boilerplate").

## Review Procedure

1. Read the linked Issue, accepted Discussion, or owning task plan and extract acceptance criteria.
2. Inspect the complete diff against the target branch, including renamed and generated files. Confirm the branch has a common ancestor with `main`.
3. Read the nearest `AGENTS.md` for every changed area and verify that owning `docs/` pages changed when behavior or design changed.
4. Review correctness, regressions, error handling, security/privacy, secret exposure, cross-platform behavior, agent/client protocol parity, dependencies, release impact, and rollback; flag a new competing path (asking the user, notifications, storage, and similar) that lacks the task file's written reason.
5. Verify focused tests and analyzers, then inspect the stable `All required checks pass` result. A skipped affected lane, fork secret access, or hidden failure is blocking. A native iOS, macOS or Android change (Swift, Objective-C, Kotlin, Java, Gradle, plist, Podfile, CMake, or C++ under `client/<platform>/` or a `client/third_party/*` plugin) is not approved without the writer's compile evidence for that platform, or the reviewer builds it; Windows and Linux native files are not covered yet. Use the bounded `pr-checks` monitor (`scripts/workflow_guards`) instead of fragile shell parsing for long check waits.
6. Map paths to protected labels:
   - `.github/`, governance, and the label manifest: `maintainer-reviewed`;
   - authentication, credentials, or security boundaries: `security-reviewed`;
   - release, signing, installers, or updaters: `release-reviewed`.
7. Confirm a user with triage/write authority supplied each required positive-review label, and that `protected-labels.yml` re-verified it for the current head SHA. Never add one merely to make CI green; a label applied or removed without that dispatch leaves the aggregate result stale.
8. Confirm the pull request also carries its mandatory non-protected labels: exactly one `type/*` and at least one `comp/*`, plus `platform/*` only when the change is platform-specific and a `size/*` entry when the size is material. Apply or request the missing labels, and report an unlabeled or misclassified pull request as a finding instead of reviewing around it. A green `All required checks pass` never proves these labels exist, because the protected-label job checks protected labels only.
9. Review dependency and lockfile diffs explicitly.
10. Treat the task file's size estimate as a signal: report a large deviation and review over-building, never fail a change on size alone, and never conflate the estimate with the `size/*` label.

## Database Upgrade Rehearsal

A diff that touches database schema or a migration under `agent/lib/evolution/db` is not approved until `cd agent && fvm dart run tool/database_upgrade_rehearsal.dart <old-database-path>` ran on a real old database, or its report says the rehearsal is still owed.

## Changed Tests Axis

For every added or changed test, confirm that it protects a named defect or contract, fails for the right reason when that behavior breaks, survives refactoring of the implementation, and reads clearly without opening the implementation. Flag tautological tests (still green with the production logic deleted), mocks that assert the value they returned, test-only production exports, hooks, or flags, snapshot-as-oracle tests, tests of deprecated paths, and new files where an existing test's table case would do.

## Findings Format

Sort every finding into one of two classes and give the verdict from the first class alone:

- **Blocks the merge:** a problem an ordinary user reaches through ordinary steps; the reviewer writes those steps. Data loss and a secret leaving the device always block. A broken card acceptance criterion blocks subject to the round-2 scope below.
- **After the merge:** everything else, however useful; record each finding as one line on the same card. It never holds the merge. From round 2 on, put any new finding you encounter in code the repair did not change here, unless it is data loss, a secret leaving the device, or a broken main path, which still block.

A failed or missing required check and missing mandatory labels stop the landing by themselves (steps 5 and 8); report them, they are not review findings to repair in another round. In round 1, list every blocker you can find. In later rounds, check the previous blockers and the repair diff; apply the rule above if you encounter a new finding outside that diff.

Each finding includes a precise path/location, impact, evidence, and actionable correction. If no finding remains, state the residual risks and exact verification reviewed. Do not claim approval for a security-sensitive change solely because this skill produced no findings.

The findings go to one destination: the review report file `<out-dir>/review.md` in the brief's out-dir. The writer reads it for rework and the Coordinator reads it for dispatch; the critic writes its study review there too. Post them as a pull request review only when a decision in force asks for it. Your own `workspace`, `spawnCwd` and `--execution-root` are your out-dir, never the writer's worktree; the brief names the writer worktree by absolute path to read and test, and only a D56 `review:` repair commits there.

## Repair Authority (Delegated Workflow)

Inside the delegated workflow, if there are blocking findings, weigh them together on the D44 scale (the Fibonacci scale 1, 2, 3, 5, 8, 13 of effort, complexity, uncertainty and risk; 1–2 means a small, clear, low-risk fix). When they weigh 1 or 2, need no design or owner decision, and you can test them, you MUST repair them yourself in the same round with a `review:` commit and a failing-then-passing test where code changes (D56), then approve. If blockers remain, reject with the fixed second line of the report, `Weight left: <n>`, the weight of all remaining blocking repairs together as you judge it. Give the report to the coordinator for dispatch (or to the writer if no coordinator owns dispatch). For self-repairs, keep the fix scoped to the reviewed change, re-run affected focused checks, then push and update the Draft PR so CI re-validates. The critic never edits. Ready conversion, merge, protected labels, and cleanups remain authorization boundaries.

## Maintainability Findings

Route measurable maintainability, SRP, or large-file findings to the coordinator, who decides whether they enter the backlog when they directly reduce active execution time, complexity, or risk. Each finding states the measured effect. Do not file cosmetic or architectural cleanup without an operational effect.

## Mutation Boundary

Do not merge, close linked work, dismiss reviews, approve your own sensitive change, or apply protected labels without explicit authorization from the responsible maintainer. Delivery and landing are owned by `sanad-pull-request-lifecycle`; this skill is not the landing entry point.

On delegated reviews and critiques, never start a runtime, an environment, or a copy of the app with any Home, even a temporary one; list what only a live run can prove in the report for the live test.

Never use `git stash` during review: its list is shared by every worktree.
