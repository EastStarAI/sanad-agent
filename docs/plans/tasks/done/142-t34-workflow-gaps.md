---
title: "Task 142 T34 — Workflow Gaps from Operation"
description: "Fix the six workflow gaps found in operation in their owning skills and supervisor code (D50 a–f)."
status: done
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
size: M
weight: 5
estimate_lines: 380
estimate_time: 2h30m
estimate_rationale: "M by four owning skills plus two supervisor modules and their tests; weight 5 because the retry/recovery semantics of the daemon and the path-ownership boundary are real unknowns, a wrong guard either cancels a live recovery or rejects valid concurrent tasks, and the task needs a writer plus an independent reviewer."
---

# Task 142 T34 — Workflow Gaps from Operation

## Goal

The six workflow gaps found in operation on 12-21 are fixed where they belong: the
delegation skills carry the recovery policy and the brief first line, the supervisor no
longer lets a route-changing retry cancel the daemon's own recovery, `add` rejects a spec
that still points at another task's paths, the developer skill reuses derived data only
from the exact current source, and the coordinator status form names tools as tools and
keeps a right-to-left line in its direction.

## Locked Decisions and Scope

D50 is settled and is not reopened; this file does not re-decide it. Each gap is fixed in
its owning skill or code, one line per rule, with no rule duplicated across skills (a
second skill points to the owner instead). D46 owns the status form that (c) and (f)
extend, and D49 keeps a route change an actionable event the recovery policy reads.

- **(a) Recovery policy.** A session blocked by a provider usage limit resumes in the
  SAME session: a `continue` brief of one word with the role's fallback route passed
  explicitly. A route-changing `retry` must not cancel the daemon's recovery. The
  supervisor refuses `retry --provider/--model` while the task is `retrying` (the daemon
  owns a scheduled attempt) and points to `continue` with the flags; a plain retry stays
  allowed, and a route change on a `blocked` task stays allowed because no recovery is
  pending. Owning skills: `sanad-delegate` §7.4 and the coordinator skill's recovery
  policy; mechanism: `delegate-task-supervisor`.
- **(b) Brief first line.** Every brief's first line is `TASK <id> — <role> — <short
  name>`, so session titles differ. One line in the coordinator skill's brief
  boilerplate.
- **(c) Tool versus agent wording.** A status report names a deterministic tool by what
  it is (supervisor, watcher, test queue, script) and keeps "agent" for an AI session.
  One line in the status form of the coordinator skill.
- **(d) Spec path ownership.** A task spec derived from another task's spec resets every
  task-specific path (workspace, execution root, out-dir, brief, result). The supervisor
  rejects an added spec whose path belongs to another task of the run or of the same
  submitted batch, and the brief path is recorded with the task so a later `add` can
  compare it. A shared workspace remains legal when it is part of one deliberate
  `start` spec; the guard applies to the `add` / `enqueue --spec` delta, where a copied
  spec is the defect.
- **(e) Exact-or-rebuild derived data.** A code graph, a cache, or a copy is reused only
  when it was derived from the exact current source; otherwise it is rebuilt, never a
  nearest or approximate fallback. One line in the developer skill; the concrete
  graph procedure stays in the graph wrapper skill.
- **(f) Right-to-left line start.** When the owner's language is written right to left,
  every line of a report begins with a word in that language so the line keeps its
  direction. One line in the status form of the coordinator skill.

No owner names, private paths, product names, or fixed language in repository text.

Out of scope: changing the daemon's recovery implementation or its exception types;
a tracker integration for any of these rules; re-deciding D46 or D49; a general rewrite
of the supervisor.

## Gates

### G0 — Task file and scope lock (15 min)
- [-] Write this task file with the goal, the locked D50 a–f decisions, ordered gates,
      acceptance criteria, and the D44 size, weight, expected time and rationale.
- [-] Commit it on the task branch and back the branch up to the backup remote.

### G1 — Route-changing retry keeps the daemon's recovery (25 min)
- [x] Add one pure decision (in the supervisor retry policy module) that refuses a
      route-changing retry while the task is `retrying`, with one shared refusal message
      naming the same-session `continue` with the fallback route and a one-word brief.
- [x] Apply it in the `retry` CLI pre-flight and in the worker's retry handler; a plain
      retry and a route change on a `blocked` task are unchanged.
- [x] Regression tests: the pure decision (refused while retrying, allowed when blocked,
      plain retry always allowed) and the CLI refusal with a fabricated manifest.

Evidence: `planManualRetry`/`manualRetryRefusal` in `supervisor-retry.mjs`, used by `retryCommand`
and the worker's `retryTask`; `node --test test/retry_policy_test.mjs` → 13 passed; the new CLI test
in `supervisor_test.mjs` → passed.

### G2 — A spec may not point at another task's paths (30 min)
- [x] Record the brief path on the validated task and in the manifest entry.
- [x] In spec validation, when a delta is added to a run, reject a task whose workspace,
      execution root, out-dir, brief or result path equals another task's path or lies
      inside another task's out-dir (existing tasks and earlier tasks of the same batch).
- [x] Pass the run's tasks from `add` and `enqueue --spec`; `start` keeps its current
      behavior.
- [x] Test: copied workspace, out-dir, brief and result paths are rejected; a spec with
      its own paths validates; update the existing add/enqueue fixtures that shared one
      workspace.

Evidence: `validateSpec` takes the run's task map (from `add` and `enqueue --spec`) and compares
workspace, execution root, out-dir, brief and result; the new `supervisor_test.mjs` case covers
each copied path, a clean spec, a same-batch collision, and the unchanged `start` freedom.
`node --test` for the four impacted tests → 4 passed.

### G3 — Recovery policy and brief first line (25 min)
- [x] `sanad-delegate` §7.4: a usage-limit block resumes the same session with a
      one-word `continue` brief and the fallback route passed explicitly; a route-changing
      `retry` while the daemon retries cancels its recovery, so it is refused.
- [x] The coordinator skill's recovery policy says the same in one line and points to
      `sanad-delegate` for commands, replacing any conflicting wording.
- [x] The coordinator skill's brief boilerplate starts with the `TASK <id> — <role> —
      <short name>` first line.

Evidence: `sanad-delegate` §7.4 now states the same-session resume and the refused route
change; the coordinator's recovery policy was rewritten to match and still ends with
"Commands and limits in `sanad-delegate`"; the brief boilerplate opens with the first-line rule.

### G4 — Status form wording (15 min)
- [x] Add to the status form: name a deterministic tool by what it is and keep "agent"
      for an AI session.
- [x] Add to the status form: for a right-to-left owner language every line begins with a
      word in that language.

Evidence: both rules are two sentences in the status-form item of the coordinator skill's §3.

### G5 — Derived data from the exact source only (15 min)
- [x] Add one line to the developer skill: a code graph, cache or copy is reused only
      from the exact current source, otherwise rebuilt, never from a nearest or
      approximate fallback.

Evidence: the developer skill's §1.C states the rule; the graph wrapper keeps the concrete
graph procedure.

### G6 — Regeneration and bounded verification (25 min)
- [x] From `agent/`: regenerate the bundled skills (`--check` first when the sources are
      settled) and run the generator test with bounded output.
- [x] From the supervisor skill directory: `node --test` for the touched tests with
      `TMPDIR` outside any repository.
- [x] `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb` and
      `git diff --check`; scan the diff for absolute paths, owner names, product names,
      and fixed language.

Evidence: generator → 8 skills, 66 files; `--check` → valid (hash `4e50c3fb`); generator test →
12 passed; full supervisor suite → 194 passed; governance → 43 labels, 27 YAML files, 17 skill
role records; `fvm dart analyze` on the generated file → no issues; `git diff --check` clean;
the neutrality scan found no absolute path, owner name, product name, or Arabic literal.

### G7 — Delivery (15 min)
- [x] Merge the latest `plan/142-agentic-workflow`, resolve conflicts, rerun G6.
- [x] Move this file with `git mv` to `docs/plans/tasks/done/`, update `docs/llms.txt`
      if the index needs it, commit, and push the branch to the backup remote.
- [x] Write `REPORT.md` in the out-dir.

Evidence: merged `plan/142-agentic-workflow` at `37042dd5` with no conflict and no change to
the touched areas; after the merge the generator `--check` stayed valid, governance passed, and
`git diff --check` is clean.

### G8 — Review round 2 (25 min)
- [x] W1/S2: a continued task's brief path is updated on the task and in the manifest, and
      the path guard is proven through `add` on a live run, including the continue case.
- [x] W2/S1: `sanad-delegate` §7.4 is one state machine (block versus reset; daemon
      `retrying`, recovery ended finished, still parked `blocked`), with no duplicated
      plain-retry clause; the supervisor pointer and the refusal message say what to do
      when recovery ends `blocked`.
- [x] W3: the coordinator's route-flag rule names the intended-switch exception so it no
      longer contradicts the adjacent recovery bullet.
  Evidence: `continueTask` sets `task.briefPath` and passes `briefPath` to the
  transition; the new `add --run` test rejects a copied workspace, then continues task A
  with a delta brief, rejects a derived spec keeping that brief, and asserts the manifest
  brief path. It fails without the fix (manifest kept `brief-a.md`) and passes with it;
  `node --test` for both path-guard tests → 2 passed.
  §7.4 now defines a block (daemon keeps retrying or stops) versus a reset, and decides
  by state: `retrying` → plain retry only; finished → `continue` with the fallback route
  and a one-word brief; `blocked` → direct route switch or cancel-then-continue. The
  repeated plain-retry clause is gone, and the supervisor pointer plus
  `manualRetryRefusal` name both endings. `retry_policy_test.mjs` → 13 passed; the CLI
  refusal test → passed; full supervisor suite → 195 passed.
  W3: the coordinator's route-flag bullet now exempts an intended switch and names the
  explicit fallback route on a post-block continuation; its recovery bullet separates a
  finished turn from one still parked `blocked`, both pointing at `sanad-delegate`.

## Acceptance Criteria

- [-] Given a task in `retrying`, when `retry --task <id> --provider <p>` runs, then it is
      refused before any control request is sent and the message points to the same-session
      `continue` with the route flags and a one-word brief.
- [-] Given a task in `blocked`, when the same route-changing retry runs, then it is sent
      as before; given any status, a plain retry without route flags is never refused by
      this guard.
- [-] Given a run with task A, when a spec for task B keeps A's workspace, execution root,
      out-dir, brief or result path, then `add` rejects it naming both tasks; a spec with
      B's own paths is accepted.
- [-] Given the delegation skills, then the recovery policy says same session, one-word
      brief, explicit fallback route, and no route change while the daemon recovers, and
      the commands live in `sanad-delegate` only.
- [-] Given a brief, then its first line is `TASK <id> — <role> — <short name>`.
- [-] Given a status report, then a deterministic tool is named by what it is, "agent" is
      kept for an AI session, and a right-to-left owner language starts every line with a
      word in that language.
- [-] Given derived data (code graph, cache, copy), then it is reused only from the exact
      current source, otherwise rebuilt.
- [-] The bundled skills are regenerated, the touched supervisor tests pass, governance
      passes, and `git diff --check` is clean.

## Definition of Done

- [-] Analyzer/tests: touched supervisor Node tests pass with `TMPDIR` outside any
      repository; the bundled-skill generator check and its test pass from `agent/`;
      governance validation passes; `git diff --check` is clean.
- [-] Documentation: this task file carries the gate evidence, the owning skills are
      updated in the same change, and `docs/llms.txt` is updated if needed.
- [-] Delivery: the branch is backed up after each gate-closing commit, the task file is
      moved to `done/`, and `REPORT.md` is written in the out-dir.
- [-] No owner name, private path, product name, fixed language, or attribution line in
      the change.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
