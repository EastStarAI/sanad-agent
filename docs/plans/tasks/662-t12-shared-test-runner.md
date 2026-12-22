---
title: "Task 142 T12 — Shared Test Runner"
description: "One shared sanad-dev test command for every agent test run, with a machine-local queue switch, a machine-wide cap on concurrent runner-managed test workloads, and a one-day trial that lets the owner set the default (D18, D21)."
status: active
remaining_estimate: "G5 review/landing + G6 one-day trial + report"
current_gate: "G5"
base_branch: main
merge_into: main
estimate_lines: 350
estimate_time: "2h hands-on plus 1 day elapsed trial (baseline + observation + report)"
---

# Task 142 T12 — Shared Test Runner

## Goal

Every agent test run goes through one command, `sanad-dev test ...`. With the machine-local
queue switch off (provisional default until the trial) it runs the test at once in the
caller's worktree with ordinary scheduling; with the switch on it admits at most N
concurrent runner-managed test workloads on the machine. A one-day trial with a short
queue-off baseline measures the result, and the owner records the final default switch
value.

## Locked Decisions and Scope

- D18 is settled and is not reopened: one runner command for every test run; the switch is
  machine-local; the trial plus owner decision sets the default. Provisional default is
  **off** until the trial; the trial runs with limit **2**, fixed for the day, after a short
  queue-off baseline. The owner decides the final default after the trial report.
- D21 existing path first: reuse the local test queue's primitives —
  `TestQueueOsLock` (`scripts/sanad_dev/lib/src/infrastructure/test_queue_lock.dart`) and
  `readTestQueueSystemCapacity`
  (`scripts/sanad_dev/lib/src/developer/developer_test_queue_lanes.dart`) — and the
  existing `sanad-dev test-queue` for whole-branch full-lane jobs. The whole-branch
  `test-queue` worker does **not** participate in the runner's cap; queue-off runs keep
  ordinary scheduling (no nice or load-based throttling added).
- A slot covers the live test workload, not just the invoking CLI. A dedicated holder
  process, independent of the invoking CLI, owns the slot lock, starts and waits for the
  complete test child-process tree, and releases the lock only after that tree is gone; no
  manual lock cleanup. Do not substitute a PID-file reclaim protocol for the OS advisory
  lock, and do not imply that the invoking CLI itself retains the lock when it is killed.
- Settings changes apply while idle in v1: the runner reads the switch and limit at
  admission, and a settings change is refused with a clear message while a runner-managed
  workload holds a slot. No live limit-lowering is promised.
- The one new state root is machine-wide: `~/.sanad/dev/test-runner/` (settings, slot locks,
  bounded logs, trial records), resolved from the real user home via
  `resolveUserHomeDirectory`, never `SANAD_HOME` (worktree-scoped) and never a repository
  path. The queue's root exists only because `<git-common-dir>/sanad-test-queue/` is shared
  by every worktree of one repository (`.agents/skills/sanad-agentic-developer/SKILL.md`
  §4.1), while the switch and cap are per machine. That is the written reason D21 asks for.
- Keep the surface lean (D20): owner-controlled machine-local switch and limit, the
  existing lock and capacity helpers, bounded output, and exit-code fidelity. No production
  environment overrides, no `--no-wait`, no `--verbose`, no owner sidecar files, no
  auto-tuning limit formula, no elaborate busy-slot status. Tests use an isolated test-only
  state fixture, not a product knob. Records capture only trial-needed evidence in
  owner-only storage with safe concurrent appends; no raw argv or worktree metadata and no
  open-ended history.
- Supported hosts: POSIX (macOS, Linux) only, matching `test-queue`. Unsupported contexts
  (Windows shell, unknown package directory, no usable FVM) are rejected with a clear
  message and never silently bypass the runner.
- Out of scope: changing `test-queue` jobs or lanes or making its worker consume runner
  slots; build admission locking; least-effort installers; tracker setup; CI policy; the
  T11 tester-skill restructuring.

## Gates

### G0 — Task file, search record, and alignment (15–30 min)
- [x] Place this plan at `docs/plans/tasks/662-t12-shared-test-runner.md`; confirm scope,
  command name, the separate settings and test command forms, provisional-off default,
  trial limit 2, and idle-only settings with the coordinator; record a lean lines and
  hands-on-time estimate as a signal, not a cap (report large variance per D22).
- [x] Before editing skills, record a bounded search of a skill registry, a popular skills
  repository, available curated reference clones, and existing Sanad skills: queries,
  closest results, adopt/adapt/reject, and why any new wording is needed. Recommended
  outcome is adapting the existing first-party procedures only; no external material is
  evidenced as adopted today. For any external material used, record source, applicable
  license and required notices; install whole adopted skills through the manifest, never
  copy them.
- [x] Check every skill/reference path this task will touch against
  `agent/bundled_skills.json`: the four named skills (agentic developer, client tester,
  subagent developer, pull-request lifecycle) are not bundled, so record the no-match and
  leave generated output alone; if any bundled source or reference is later touched,
  regenerate in the same change, run the generator's `--check`, and run focused bundle
  tests.

#### Search record (D34)

Queries (bounded web and local search, one pass):

- web: "agent skill shared test runner queue concurrency limit machine-wide clamp skill
  registry"; "anthropics skills repository test runner skill automated testing skill".
- local reference clones (`refrence_projects/`): names of anthropic-skills, trending-skills,
  and vercel-skills skill catalogs; content grep for `test runner`, `test-runner`,
  `concurrency limit`, `flock`, `advisory lock`.
- local existing Sanad skills: grep for `test-queue`, `fvm flutter test`, `fvm dart test`,
  `tail -5` under `.agents/skills/` and the root/client/agent contracts.

Closest results:

- Web: no skill for a machine-wide test concurrency gate; only subagent concurrency-limit
  descriptions (admission queueing inside one subagent package), not a test-runner
  procedure. Rejected.
- `anthropic-skills/skills/webapp-testing`: browser E2E testing workflow, not a local
  shared runner. Rejected.
- `vercel-skills/skills`: only `find-skills`. No match.
- `trending-skills/skills`: no test-runner skill; matches were unrelated harness/agent
  projects. No match.
- Existing Sanad skills: `.agents/skills/sanad-agentic-developer/SKILL.md` §4.1 is the
  canonical local test SOP (queue for whole-branch suites); `sanad-client-tester`
  references and the subagent/PR-lifecycle skills still carry direct `fvm ... test`
  commands. Adapt.

Decision: adapt the existing first-party procedures only. No external material is adopted,
so no license notice or manifest entry is added; nothing is copied. New wording is needed
only because §4.1 covers the whole-branch queue and not focused per-test runs.

Manifest check: `agent/bundled_skills.json` has zero matches for
`sanad-agentic-developer`, `sanad-client-tester`, `sanad-subagent-developer`, and
`sanad-pull-request-lifecycle`; generated output stays untouched unless a bundled source
is touched later (then regenerate with `agent/tool/generate_bundled_skills.dart`, run its
`--check`, and run `agent/test/tool/generate_bundled_skills_test.dart`).

Estimate: ~350 lines and 2 hours hands-on plus the elapsed trial; a signal only (D22).

### G1 — Settings and slot lifecycle proof (25–30 min)
- [x] Settings: read/write `~/.sanad/dev/test-runner/settings.json`
  (`{"queue":"on|off","limit":N}`) through the owner-only atomic secure runtime file
  boundary; unset settings resolve to switch off; limit is a positive integer, with the
  trial value set explicitly (no formula). Refuse a settings change while any slot is held
  (settings-command exit status `75`); an unwritable or invalid state root fails with a
  diagnostic and exit status `74`; usage errors exit `64`; unsupported host/package/FVM
  contexts exit `69`.
- [x] Serialize settings and admission through one existing lock primitive: a coordination
  lock (`TestQueueOsLock`) covers the short settings read plus slot acquisition and every
  settings mutation. Admission acquires its slot before releasing the coordination lock; a
  settings mutation checks for held slots and writes under the same lock; the coordination
  lock is never held for the test's lifetime. The clear refusal must not rely only on a
  sampled busy count.
- [x] Slot lifecycle: reuse `TestQueueOsLock`; a dedicated holder process, independent of
  the invoking CLI, owns the slot lock, starts and waits for the complete test child-process
  tree, and releases the lock only after that tree is gone. Prove this smallest supported
  lifecycle first with a process probe at limit 1 (kill the invoking CLI while its test
  runs, verify no overlap, verify the slot stays held until the test tree exits, verify
  eventual admission after it exits), across processes and across worktrees. If
  implementation proof rejects this holder mechanism, stop and return to design rather
  than weaken the no-overlap check.
- [x] A permanent state error (unwritable or invalid state root, or an impossible lock
  open) fails clearly with a diagnostic and non-zero exit rather than waiting forever.
  One wait notice is printed when all slots are busy; polling is bounded to normal
  waiting, and no stale-holder reclaim or deletion of lock files exists.

### G2 — Command, wrapper, and supported contexts (25–30 min)
- [x] Add `sanad-dev test` with two distinct command forms: a **settings command**
  (`sanad-dev test --queue on|off [--limit N]`, `sanad-dev test --limit N`, and bare
  `sanad-dev test --queue` to print the switch, limit, state path, and busy slots) that
  changes or prints machine settings and exits, allowed to change settings only while
  idle; and a **test command** (`sanad-dev test [--] <test args...>`) that reads those
  settings and never changes or overrides them. `--limit N` is not accepted on a test
  invocation. Runner options (`--queue`, `--limit`) before the test arguments are rejected
  on a test invocation with a clear message; `--` ends runner options and passes everything
  after it verbatim. Test arguments stay in the caller's worktree and are never rewritten.
- [x] Package resolution selects `fvm flutter test` under `client/` and `fvm dart test`
  under `agent/`, `scripts/sanad_dev/`, `scripts/workflow_guards/`, `release/contract/`,
  and `shared/*/`; any other directory, Windows, or a missing FVM is rejected clearly.
  Extend the `scripts/sanad-dev` wrapper's source-run bypass (beside the `test-queue`
  state commands) so the command runs from package source through FVM without the
  prepared runtime CLI.
- [x] Public wrapper smoke from nested Client and Agent package directories in a linked
  worktree, using `sanad-dev` on PATH (not `./scripts/sanad-dev` from inside `client/`):
  a process probe verifies the working directory, FVM and package command selection,
  literal argument passthrough (including after `--`), bounded output, and exit code.

### G3 — Focused regression checks (25–30 min)
- [x] Focused regression run for the cap, kill, queue-off, and settings cases: queue off
  starts immediately with no slot and ordinary scheduling; queue on admits at most `limit`
  concurrent runner-managed workloads and waits beyond it; the limit-1 kill-invoking-runner
  probe shows no overlap and eventual admission; a settings change is refused while busy
  and takes effect when idle; a settings request racing an admission is serialized by the
  coordination lock (a deterministic seam is enough) so refusal is never based only on a
  sampled busy count; a test invocation cannot override the stored limit; exit codes are
  preserved; output is bounded to the last five lines plus one summary line naming the
  bounded log path.
- [x] Records append safely from concurrent runs into owner-only storage with only
  trial-needed fields (run and wait timing, capacity at start and end, exit/failure,
  package kind, switch, limit, slot); diagnostics are bounded logs with a fixed retention
  count; history is bounded.
- [x] Tests use process probes and an isolated test-only state fixture: no real Flutter or
  Dart test suites and no network.

### G4 — Contracts, skills, and docs (25–30 min)
- [x] Amend the opening of existing
  `.agents/skills/sanad-agentic-developer/SKILL.md` §4.1 as the canonical test execution
  SOP: focused tests run through `sanad-dev test`, whole-branch lanes through the existing
  queue, and machine-local settings change only with owner authorization.
- [x] In `.agents/skills/sanad-client-tester/references/automated-testing.md`,
  `.agents/skills/sanad-subagent-developer/SKILL.md`, and
  `.agents/skills/sanad-pull-request-lifecycle/SKILL.md`, replace stale direct test
  commands with runner examples where useful and link to §4.1; keep analyzer guidance.
- [x] Amend the existing root bounded-output rule (`AGENTS.md`), the relevant
  `client/AGENTS.md` and `agent/AGENTS.md` lines, and `scripts/sanad_dev/AGENTS.md` §§2, 11,
  and 12 where applicable — no new §13. Update leaf contracts only to fix stale statements.
  Add a short runner/QA subsection to `docs/qa_maintenance/local_test_queue_qa.md` (no
  second runbook) and update `docs/llms.txt` only for changed entries.
- [x] Consistency check: review every touched section for contradictory direct-test
  guidance and duplicate normative rules; confirm the bundle manifest no-match and leave
  generated output untouched.

### G5 — Verification and delivery (15–30 min, review wait is external)
- [x] Bounded analyzer, the focused sanad_dev suite run through the new runner, and
  `git diff --check`; no absolute paths in code or docs; no tracker product, identifier, or
  endpoint named. Evidence: `fvm dart analyze` in `scripts/sanad_dev/` clean;
  `../../scripts/sanad-dev test test/developer/sanad_dev_test_runner_test.dart` from
  `scripts/sanad_dev/` printed `13 tests passed` plus the summary line with the log path
  and exit 0 (17 total with `sanad_dev_queue_state_bootstrap_test.dart`); `git diff --check`
  clean; no absolute paths or tracker names added.
- [ ] Independent review, then authorized delivery into `main`. This landing is an external
  milestone before G6, not part of the gate's active time.

### G6 — One-day trial and report (elapsed: baseline + one working day + report)
- [ ] Setup (15 min): owner confirms machine-local start and limit; use the settings
  command (`sanad-dev test --queue on --limit 2`) while idle before the day begins and the
  test command (`sanad-dev test [--] <test args...>`) during the day; capture a short
  comparable queue-off baseline on the same machine with similar workload and concurrent
  sessions; state the wait budget unambiguously before starting; record the actual setting
  and date in the local report.
- [ ] Observation: one working day with the switch on and limit 2 set at start, fixed for
  the day with no mid-trial limit change; all agents use the runner. From a session tally,
  explicitly record runs interrupted or missing before writing records instead of treating
  them as zero; note any overlapping whole-branch queue jobs so they are not mistaken for
  runner-managed load.
- [ ] Report (15–30 min): compare baseline and trial waits, durations, load and memory,
  and failures; state the sample size and any incomparable or missing evidence; recommend
  ON only if there are no stalls, wait is within the agreed budget, and comparable duration
  is not materially worse, otherwise recommend OFF and say why. Obtain the owner's default
  decision before closure; if it changes the default or guidance, make that small
  follow-up change; then `git mv` this plan to `docs/plans/tasks/done/` and update
  `docs/llms.txt`.

## Acceptance Criteria

- [ ] Given the switch is off (and unset settings resolve off), when an agent runs
  `sanad-dev test <path>`, then the test starts immediately in that worktree with ordinary
  scheduling and the command exits with the test's exit code.
- [ ] Given the switch is on and the limit is N, when more than N agents run tests, then at
  most N concurrent runner-managed test workloads run and the rest wait.
- [ ] Given a test invocation carries `--limit` or another runner option before `--`, then
  it is rejected with a clear message and cannot override the stored limit.
- [ ] Given a workload is running at limit 1, when only the invoking runner CLI is killed,
  then the slot stays held by the holder process until the test workload tree is gone, no
  second workload overlaps it, the next run is admitted afterward with no manual lock
  cleanup, and a leftover diagnostic or owner file never blocks admission while a live
  holder's lock still blocks until its holder exits.
- [ ] Given a settings change is requested while a runner-managed workload holds a slot,
  then it is refused clearly with the settings-command exit status; given the runner is
  idle, then the change succeeds and the next run uses it; an admission racing the request
  is serialized by the coordination lock.
- [ ] Given a test prints more than five lines, then only the last five lines and one
  summary line with the log path are printed and the exit code is preserved.
- [ ] Given callers in nested `client/` and `agent/` directories of a linked worktree,
  then `fvm flutter test` and `fvm dart test` run with literal arguments (including after
  `--`), and unsupported contexts are rejected without silently bypassing the runner.
- [ ] Given the trial completes, then a report with baseline comparison, sample size,
  missing/interrupted runs, and a recommendation is delivered and the owner has recorded
  the default switch value.
- [ ] Automated tests prove the cap, workload-covered kill behavior, queue-off bypass,
  idle-only settings, last-five output, literal argument passthrough, and exit-code
  preservation.

## Definition of Done

- [ ] Focused `scripts/sanad_dev` tests (through the new runner) and analyzer pass;
  `git diff --check` clean.
- [ ] Touched skill and doc paths verified against `agent/bundled_skills.json`; bundled
  regeneration and `--check` only if a bundled source is touched, otherwise the no-match is
  recorded and generated output is untouched.
- [ ] No `test-queue` behavior or queue state changed; no raw argv or worktree metadata in
  records; no production environment knobs added.
- [ ] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated at the end of
  G6.

## Critique Applied

| Critique finding | Edit in this draft |
| --- | --- |
| BLOCKER 1: lock caps wrappers, not live tests; orphan allowed | Scope: slot covers the live test workload through a dedicated holder process; admit only after workload gone, no PID-file reclaim; G1 proves the lifecycle with a limit-1 kill-invoking-runner probe before the CLI; G3 and acceptance criterion updated; idle-only settings replace live lowering; per-invocation limit override removed. |
| BLOCKER 2: G0 lacked D34 skill-search evidence | G0 replaces the checkbox with the bounded search record (queries, results, adopt/adapt/reject, license/notice for any external use, manifest-only installs), recommending adaptation of first-party procedures only. |
| BLOCKER 3: trial could not apply its own rule | G6 adds a queue-off baseline, fixed limit 2, pre-declared wait budget, session tally for interrupted/missing runs, sample size and incomparable evidence, and owner decision before closure; wording aligns with the locked coordinator decisions. |
| SHOULD-FIX: D21 rationale and second rule | Corrected the queue state description (shared by worktrees of one repository); amend existing §4.1 as the canonical SOP, replace stale commands with links, amend `AGENTS.md` and `scripts/sanad_dev/AGENTS.md` §§2/11/12 instead of a new §13, add a subsection to the existing queue QA page, update the index only for changed entries. |
| SHOULD-FIX: gate exits not independently checkable | Every gate now states its own exit artifact and time box; G2's wrapper smoke uses `sanad-dev` on PATH from nested Client and Agent directories; admin-vs-test parsing with `--` and unsupported-context rejection are explicit; POSIX-only support stated and Windows not claimed verified; review/landing moved to an external milestone. |
| SHOULD-FIX: bundle verification unconditional | G0 and G4 check touched skill paths against `agent/bundled_skills.json`, recording the no-match for these four skills and regenerating only if a bundled source or reference is touched; DoD states the same. |
| SHOULD-FIX: cut settings/telemetry surface | Removed the production limit override, `--no-wait`, `--verbose`, owner sidecars, auto-tuning formula, and busy-slot status; kept one wait notice, owner-only bounded logs, safe concurrent records with trial-needed fields only, no argv/worktree metadata, and an isolated test-only state fixture; lean estimate replaces the 700-line guess and prescribes no fixed file count. |
| NIT: wording of the cap | Goal and scope use "admits at most N concurrent runner-managed test workloads" and note the whole-branch worker does not participate. |
| Owner-only recommendations: provisional default, trial limit/start, non-participation | Provisional switch off with owner-only final default; trial starts at limit 2 on the next normal multi-agent workday after reviewed landing and the baseline, fixed that day; `test-queue` unchanged and queue-off keeps ordinary scheduling. |
| R2 BLOCKER: lock owner and workload definition | Locked Decisions and G1 now require a dedicated holder process independent of the invoking CLI to own the slot lock, start and wait for the complete child-process tree, and release only after it is gone; G1 stops and returns to design if proof rejects it; gate wording no longer implies the invoking CLI holds the lock. |
| R2 BLOCKER: `--limit` contradiction | Goal kept; G2 defines separate settings and test command forms; G0 confirms both forms; G6 uses the settings command before the day and the test command during it; G2, G3, and acceptance state that `--limit` is not accepted on a test invocation and cannot override the stored limit. |
| R2 SHOULD-FIX: idle check not atomic with admission | G1 and G3 require one existing lock primitive (`TestQueueOsLock`) as a coordination lock over settings read plus slot acquisition and settings mutation, with the slot held before releasing it; focused race check with a deterministic seam. |
| R2 NIT: leftover state file wording | Acceptance limits "never blocks admission" to leftover diagnostic/owner files and states a live holder's lock still blocks until its holder exits. |
| R2 NIT: failure status separation | G1 records settings-command exit `75` for a refused idle change, `74` for an unwritable/invalid state root, `64` for usage, and `69` for unsupported host/package/FVM contexts. |
