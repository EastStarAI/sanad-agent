---
name: Sanad Agentic Developer
description: Standard operating procedures for live and isolated Sanad development, multiple managed Agents and Clients, sanad-dev runtime control, automated macOS Client sign-in, diagnostics, verification, Git worktrees, and Pull Request delivery.
---

# Sanad Agentic Developer Protocol

Use this protocol to choose the correct development boundary, modify Sanad, verify the result, control the active runtime, and deliver reviewable changes.

Load every skill your brief lists. For the external skills (`ponytail`, the `graphify` wrapper with its Home upstream guide) the install recipe and readiness are in `docs/agent_engine/capability_runtime.md`; the shared load directive and guardrails are in `sanad-orchestrator` (`references/delegation-and-briefs.md` "Brief boilerplate").

## Progressive References

Load only the detailed procedure needed for the current task:

- Read [Public Multi-Runtime Development](references/public-multi-runtime-development.md) before running multiple Agents, Homes, Clients, devices, worktrees, or workspaces concurrently.
- Read [Local macOS Authentication](references/local-macos-auth-login.md) before automating a fresh macOS Client sign-in through `sanad-dev ui` and `agent-browser`.
- Read [Daemon CLI Live Acceptance](references/daemon-cli-live-acceptance.md) before executing live agent acceptance tests, multi-phase session turns, or provider/compaction verifications against a background daemon via the CLI.
- Read [Test Pruning](references/test-pruning.md) only when a task prunes, consolidates, or deletes existing tests.

## 1. Choose the Development Mode

### A. Live Current-Checkout Development

Use the currently running source checkout when the requested change is focused, the user wants the active Sanad instance updated in place, no parallel branch isolation is required, and focused verification can prove that the daemon will start again.

The active daemon can safely participate in its own source update:

1. Confirm that `sanad-dev status` selects the runtime for the current checkout.
2. Inspect the owning contracts and source before editing.
3. Make the focused source and documentation changes in the current checkout.
4. Run the required analyzer and focused tests before restarting anything.
5. Review the diff and keep a known rollback path. Do not live-restart a risky bootstrap, dependency-injection, database-migration, or supervisor change unless startup/recovery coverage passes; use isolated mode instead when failure could strand the active agent.
6. Inspect a bounded pre-restart log window:

   ```bash
   sanad-dev logs agent -n 100
   ```

   Agent tool calls must use bounded log reads that terminate naturally. Never invoke `sanad-dev logs` with `-f` or `--follow`: follow mode blocks until interrupted, returns to the tool only by timeout, and can prevent the controlled-restart checkpoint from becoming safe. Continuous following is reserved for a human-owned terminal outside agent tool execution.
7. Request the controlled restart:

   ```bash
   sanad-dev restart agent --timeout 120
   ```

   The default timeout is 120 seconds (two minutes): the daemon drains every active session, freezes new tool starts and provider requests, and stops commands still running at that deadline with an interrupted unknown outcome before returning its single success response. For a tool-origin request, `sanad-dev` forwards the requester session/tool-call identity; after the response, the coordinator waits for that exact `shell_execute` result to persist in an `after_tool_result` checkpoint before the child exits. A timeout without `--force` only refuses when a blocker no deadline can stop remains, and leaves the daemon running. Never replace a rejected safe restart with a process kill.

   When invoking this command through `shell_execute`, set the tool's own `timeout_ms` above the restart timeout plus transport overhead (for example, at least 130000 for the default 120) so the wrapper does not cancel the request just before the daemon responds.
8. Startup recovery reclaims the same durable turn under the updated source. After the turn reconnects, check status and bounded logs, then repeat the focused behavioral verification:

   ```bash
   sanad-dev status
   sanad-dev logs agent -n 100
   ```

9. For client-only source changes, keep the daemon running and use `sanad-dev reload client` or `sanad-dev restart client` according to the changed Flutter state boundary.

### Same-Turn Self-Repair Loop

Live mode supports more than deploying a completed patch. The recovered turn loads the updated runtime catalog and tool implementations, so it can continue an iterative repair loop against the same checkout:

1. Capture the failing tool result or bounded logs.
2. Read the owning source and contracts, then make the smallest repair.
3. Analyze and run focused tests before applying the change.
4. Request `sanad-dev restart agent` with `shell_execute.timeout_ms: 130000` or higher; let the restart tool result reach its durable checkpoint.
5. Continue in the restored turn, retry the repaired tool, and verify its real result.

For a stubborn runtime bug, add one temporary structured log flag, analyze/test, restart through the same checkpoint-safe path, reproduce the behavior, and read a bounded post-restart log window. Fix the first violated ownership boundary, add regression coverage, remove the temporary logs, and restart/verify again in the same durable turn.

This loop depends on the daemon returning successfully. If the modified bootstrap, supervisor, dependency graph, database migration, or recovery path could prevent startup or turn restoration, use isolated worktree mode instead.

### B. Isolated Worktree Development

Use an isolated Git worktree for parallel work, broad or risky changes, PR-bound tasks, experiments, migrations, supervisor/bootstrap changes, or any task where the active runtime must remain available as the developer while another copy is tested.

- Worktree path convention: `.agent/worktrees/<plan_id>-<branch_name>`.
- Create and enter the worktree before editing or testing:

  ```bash
  git worktree add .agent/worktrees/<plan_id>-<branch_name> <branch_name>
  ```

- Run `sanad-dev` from that worktree. It detects the caller through Git, allocates daemon and VM-service ports, injects the selected local gateway URL, creates one worktree-scoped `SANAD_HOME` for identity, credentials, providers, databases, memories, dumps, and runtime state, and isolates client preferences with the same home-derived boundary.
- Do not set `SANAD_STATE_HOME`, hand-assign ports, or edit tracked `.env`/JSON files for normal worktree runs. `sanad-dev` removes inherited `SANAD_STATE_HOME` from its worktree runtime environment.
- Remove the worktree after the branch is merged or abandoned:

  ```bash
  git worktree remove .agent/worktrees/<plan_id>-<branch_name>
  ```

### C. Derived Data Comes Only From the Exact Source

A derived artifact — a code graph, a cache, a copied checkout or output folder — is reused only when it was built from the exact current source (the same checkout at the same commit); otherwise rebuild it. Never fall back to a nearest, older, or another branch's copy.

## 2. Task Plan Contract

Before implementation, align the task in `docs/plans/tasks/` when the repository contract or task scope requires a tracked plan. Keep the plan machine-checkable and useful during execution rather than writing a narrative progress log.

Every task file must include:

1. **Goal:** one bounded statement of the user-visible or system outcome.
2. **Locked decisions and scope:** confirmed behavior, boundaries, and exclusions needed to prevent ambiguity.
3. **Split tasks that share a contract (D57):** when one piece of work is split into tasks that share an interface (a wire protocol, a file format, an API), the task files name one contract owner, and one joint contract test runs one side against the real other side before either task is accepted.
4. **Execution gates:** ordered Markdown sections containing `- [ ]` checklist items. Each gate groups work that can be completed and reviewed together.
5. **Acceptance criteria:** explicit `- [ ]` checks describing observable, testable outcomes. Criteria may be global or attached to a gate, but they must be more precise than implementation activities.
6. **Definition of Done:** analyzer/tests, documentation, graph maintenance, live verification when requested, and delivery constraints relevant to the task.
7. **Current status:** frontmatter or a compact status section with the current gate and remaining-work estimate when the user requests progress tracking.
8. **Last delivery item:** the final gate must end with moving the completed plan and recording it: `git mv` the task file from `docs/plans/tasks/<name>.md` to `docs/plans/tasks/done/<name>.md` (or a roadmap/major plan from `docs/plans/<name>.md` to `docs/plans/done/<name>.md`) and update `docs/llms.txt`. A completed task plan left in the active folder is not delivered.
9. **Scope discipline:** never add compatibility or migration work for a feature that has never shipped.
10. **Frontmatter keys:** required `base_branch` (the branch the work starts from) and `merge_into` (where the work lands: usually `main`, or a plan branch for plan tasks). Optional `sync_to` names a plan branch that pulls the change after it lands on `main` — the case of a task found inside a plan but owned by `main`.
11. **Size, weight and estimate (D44):** `size` (`S`, `M`, `L`), `weight` (1, 2, 3, 5, 8, 13), `estimate_time`, `estimate_lines`, and a short `estimate_rationale`. The first estimate is frozen; a later change is a separate `reestimate_time` and `reestimate_weight` with `reestimate_reason`, never an edit of the first values. A weight of 8 or more splits the task or makes it a plan, and weight is never priority or rank. `sanad-planner` owns how to estimate with the rubric and the anchors; every estimate is a signal, never a cap (D22): the writer continues past it and reports a large deviation.
12. **OS testing flag:** optional `needs_testing_on` (an OS name) requests the full CI run for that OS.
13. **UI screenshot:** a task that affects the UI attaches a screenshot to the tracker card before owner review.
14. **Timing table (D43):** every task file ends with an empty `## Timing` section holding the table `Role | Model | Active min | Waiting min | Wait reason | Note` and one `Estimate vs actual:` line. The coordinator fills it at landing; in tracker mode the same Markdown table goes at the end of the card's description, never a comment, with the same columns, headings in the owner's language, and the rest of the description unchanged; executors never type these values. They come from the supervisor run records and the shared test runner run records (`~/.sanad/dev/test-runner/runs.jsonl`, readable with `--runs-file`) through the timing command in `delegate-task-supervisor` (`scripts/timing-report.mjs`). One row per role that takes a seat (planner, coordinator, study, critic, writer, each review round, tester, merge, browser, issue writer) and, after the role rows and before the total, the card's test runs row (run, wait, count, slowest test) whose time is inside the roles' time and is never added to the total; no test row appears when the card ran no test. Each row has the model, active and waiting minutes, and a wait reason only from the fixed list: provider limit or slowness, seat wait, test-queue wait, owner decision, resources or environment, rework round; an unmapped gap is `unclassified`, never guessed. A role with no seat in the task is stated out of scope, never silently omitted. The line compares estimate and actual for time, lines and weight, and gives the review-round count.

Use this minimal shape:

```markdown
---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 80
estimate_time: 45m
estimate_rationale: "M by files touched and one unknown; weight 3 by tests and one role."
---

## Goal
...

## Gates

### G0 — Discovery
- [ ] ...

### G1 — Implementation
- [ ] ...

## Acceptance Criteria
- [ ] Given ..., when ..., then ...
- [ ] Automated coverage proves ...

## Definition of Done
- [ ] ...
- [ ] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
```

Update the current gate, completed checkboxes, and remaining estimate whenever a gate closes. A gate closes only when its acceptance evidence exists; writing code alone is not completion.

### Performance-first rule

Never slow the product on all devices to support old hardware. A hot-path pull request states:

- before/after measurements on a weak host and a fast host, the percentage of the real ceiling, CPU per unit plus peak RAM;
- one verdict: `GOOD`, `BETTER-EXISTS-DEFERRED`, or `BAD`, with a correctness matrix;
- any infrastructure anomaly excluded by an explicit list.

Never quote an unmeasured number as measured.

## 3. Runtime Control and Diagnostics (`sanad-dev`)

`sanad-dev` is the canonical interface for launching, selecting, observing, and controlling the matched Sanad agent/client runtime.

Discover the current command set:

```bash
sanad-dev -h
```

### Launch and Inspect

```bash
sanad-dev run
sanad-dev run --driver
sanad-dev run --background
sanad-dev run --background --driver --no-cloud
sanad-dev status
```

Local and cloud gateway connections are enabled by default. Use `--no-cloud` only for explicit local-only verification. `--cloud` is an explicit restatement of the default, not a requirement for normal connected development.

Use `--home user` only when a linked worktree intentionally needs the primary user's Sanad Home. Otherwise allow the launcher to choose the worktree-scoped Home. Select a non-primary Home explicitly on `sanad-dev run --home <absolute-path>`; subsequent commands from the same workspace infer the validated active Home automatically. Keep `--home` available as an authoritative explicit override when diagnosing ambiguity. Setting `SANAD_HOME` alone does not select the runtime for `sanad-dev` discovery or ownership.

`run --background` is the sole official detached launch mode. It starts one detached launcher that remains the owner of the Agent, Clients, journals, and complete process trees, then returns success only after a bounded handshake proves the requested components are managed. Never wrap `sanad-dev run` in user-composed `nohup`, `screen`, `script`, or shell-background recipes. A temporary or non-TTY shell must use `--background`; launcher interruption before managed must publish a staged failure and clean every process it spawned.

After any background launch or startup failure, use `sanad-dev status` as the canonical diagnostic. It distinguishes requested Home, resolved Home, startup stage, outcome, exit status, and bounded failure reason from current process/lease ownership. A fresh `starting` attempt is transitional diagnostic state only and never grants mutation authority.

### Logs and Runtime Actions

```bash
sanad-dev logs client -n 50
sanad-dev logs agent -n 50
sanad-dev restart client
sanad-dev reload client
sanad-dev restart agent --timeout 120
sanad-dev restart agent --timeout 120 --force
sanad-dev stop
```

Agent restart accepts `--timeout <seconds>` from 1 through 3600 and defaults to 120. `--force` does not skip the wait; it permits process exit only after the selected timeout expires and the single response is flushed. Use force only when the user explicitly accepts that executing non-idempotent tools may recover with unknown outcomes.

Client restart/reload reuses and validates the matched live Flutter process's launch profile. If it reports a missing profile, worktree mismatch, or gateway mismatch, stop and diagnose discovery; never bypass the guard with the primary VM port or a direct global `flutter attach`.

Always keep agent-issued log commands bounded. Do not add `-f` or `--follow`.

The launcher resolves the caller's Git worktree before selecting an instance. Use `-p <port>` only when an explicit diagnostic override is necessary. With concurrent worktree runtimes, issue `status`, logs, UI, restart, reload, and stop from the owning worktree; never select the newest global process or reuse another worktree's Agent/VM port. Restarting or stopping one proven managed group must leave every sibling worktree runtime unchanged.

### User-Authorized Runtime Source Handoff

`sanad-dev switch --runtime current` changes the source code used by the complete selected agent/client pair and therefore affects every session sharing it. An agent must never infer permission to run it from a request to develop, test, debug, verify, restart, or deploy a change.

Before invoking source handoff:

1. Require a direct user instruction that explicitly requests switching the identified runtime to the identified target worktree.
2. State that all sessions sharing that runtime pair will reconnect against the new source.
3. If another session may be active, the pair is ambiguous, or the target was not explicit, stop and obtain fresh user confirmation.
4. Use requester identity to select and recover the correct pair, but never treat that identity as evidence of consent.
5. From the source worktree, run `sanad-dev status` immediately before the handoff and record the selected runtime source, branch, agent, and clients.
6. From the target worktree, invoke `sanad-dev switch --runtime current`.
7. Treat the original switch tool result as authoritative: it returns `complete`, `rolled_back`, `failed`, or `recovery_failed` after startup recovery. Do not retry a failed or rolled-back switch without another direct user instruction.
8. After the switch tool returns and the session recovers, run `sanad-dev status` from the target worktree. Verify that the runtime source and branch match the target and that the expected agent and clients are running. Status is caller-worktree scoped and is required post-handoff verification, but it must not override or reinterpret the original switch result.

### Live Verification Environments

Run live checks only on designated test environments, from their own worktrees, with an explicit `--home`; never on a task worktree, the primary user home, or a scratch home. Create no new environment without the user's approval. Start an agent/client pair together and never run two builds at once. Prefer the lightest restart that proves the change: reload client < restart client < restart agent < stop/run, and use a full start only when dependencies changed. On delegated writer and planner tasks, never start a runtime, an environment, or a copy of the app with any Home, even a temporary one; list what only a live run can prove in the report for the live test.

### Manual Runtime Overrides

Manual daemon/client commands are a diagnostic fallback only when debugging `sanad-dev` itself or one process in isolation. Preserve the current unified-home model: set one appropriate absolute `SANAD_HOME`, remove inherited `SANAD_STATE_HOME`, and pass ports inline without editing tracked configuration.

## 4. Flagged Lifecycle Tracing

Use this procedure when a disconnect, reconnect, restart, race, or device switch cannot be explained from static inspection or existing tests:

1. Choose one unique temporary flag, such as `Debug1`, for the investigation.
2. Add compact structured logs at each suspected ownership boundary. Log state identity, resource counts, lifecycle phase, and routing identity; never log secrets or full payloads.
3. Run the relevant analyzer, then apply the code with `sanad-dev restart client` or the safe `sanad-dev restart agent` flow.
4. Reproduce the exact user sequence.
5. Read bounded, flag-filtered windows from both processes when relevant:

   ```bash
   sanad-dev logs client -n 500 | grep 'Debug1'
   sanad-dev logs agent -n 500 | grep 'Debug1'
   ```

6. Increase the bounded window only when the transition falls outside it.
7. Find the first ownership boundary where the invariant changes and fix that owner rather than masking a downstream symptom.
8. Repeat the reproduction and confirm the bad transition is absent.
9. Convert the sequence into focused automated regression coverage.
10. Remove temporary logs and rerun analysis and tests.

## 4.1 Local Test Queue (Local Mode)

In local mode, every agent test run goes through the shared runner: focused
tests run as `sanad-dev test [--] <test args...>` from the package directory
(for example `client/` or `agent/`). The runner runs the test in the caller's
worktree through FVM and prints the last five lines plus a summary line with the
log path; it reads the machine-local queue switch (`sanad-dev test --queue on|off
[--limit N]`, unset resolves to queue off) and never changes or overrides the
stored settings. With the switch on, at most the stored limit of runner-managed
test workloads run at once; the whole-branch `test-queue` worker does not
participate in that cap. Machine-local settings change only with owner
authorization and only while the runner is idle.

Full component suites run one at a time through the queue before a branch
advances the target branch (`main` by default).

- Enqueue a branch: `./scripts/sanad-dev test-queue enqueue --branch <ref>`
  (optional `--target-branch <name>` default `main`, `--no-advance`,
  `--lanes auto|<lane,...>`, and optional persistent
  `--backup-remote <name>`). `enqueue` stores the target branch per job and
  starts a detached worker only when no worker holds the run lock. The queue is
  POSIX-only (macOS/Linux).
- `--no-advance` is diagnostic: it runs the full candidate and lanes, records
  the verdict and timings, and never moves the target or pushes a backup.
- Inspect results: `./scripts/sanad-dev test-queue status` (one result line per
  job), `--brief` for one compact watcher line, or `--json` for tools; read a
  job log with `./scripts/sanad-dev test-queue log <id>`.
- An explicit `--lanes` set promotes only when it covers every affected lane;
  uncovered results are `diagnostic`. Missing native runtime prerequisites,
  missing Chrome for any client change, or incomplete reporter runs are
  honest non-promoting outcomes, never silent passes.
- After a green advance, a configured `--backup-remote` is pushed best-effort;
  push failure is a warning in the result and never fails the job.
- The queue merges the target branch and the branch in
  `.agent/worktrees/test-queue` with subject
  `Merge <branch> into <target> (test-queue job N)`. A conflict rejects the job
  with reason `conflict`: merge the target branch into your branch, resolve it,
  and re-enqueue.
- A green job advances the target branch with a compare-and-swap; when the ref
  moved meanwhile the branch is re-queued automatically. `run` drains persisted
  per-job targets and rejects `--target-branch`. New jobs live under
  `sanad-test-queue/v2/jobs/` so legacy workers cannot claim them; pending
  legacy records are blocked without retargeting, and incomplete or unknown
  current records are rejected before candidate work while preserving protocol
  markers. If the target is checked out in a clean worktree (untracked files
  allowed), one guarded promotion (`git merge --ff-only
  --no-overwrite-ignore` under a `reference-transaction` guard) verifies branch
  identity, exact base-to-candidate movement, and a clean index/worktree
  through the mutation; checkout switches, moved ancestors, late edits,
  collisions, locks, and dirty targets refuse with `failed`/`update-error`
  without touching the worktree or falling through to ref-only advance.
- State and logs live under `<git-common-dir>/sanad-test-queue/`, shared by all
  worktrees. Do not run full component suites directly from an agent turn when
  the queue can run them.
- A non-green job comes back to the branch owner: read the failing lane and
  `test-queue log <id>`, fix, and hand the branch to the Coordinator, who
  re-enqueues it after the fix. A `conflict` rejection is resolved by merging
  the target branch into the branch; a `diagnostic` result never advances the
  target.

## 4.2 Test-Writing Rules

- A test exists to protect a named defect or contract that no other test protects.
- Search the existing tests first; extend the owning file or table case instead of adding a test or a file.
- Reject a test that stays green when the production logic it names is deleted, a mock that asserts the value it returned, test-only production exports or hooks or flags, a snapshot as the sole oracle, and tests of deprecated paths.
- Choose the smallest sufficient boundary that can fail for the real defect.
- Deleting or consolidating a test with recorded evidence is a valid outcome.
- A change that touches database schema or a migration under `agent/lib/evolution/db` owes a rehearsal on a real old database (`cd agent && fvm dart run tool/database_upgrade_rehearsal.dart <old-database-path>`); when it did not run, the writer names the rehearsal as owed in the report.

## 5. Pull Request Delivery

`sanad-pull-request-lifecycle` is the single owner of the delivery procedure: commit, push, Draft PR, labels, verification, handoff, the landing sequence, CI following, and the backup push after a merge. Follow it instead of duplicating delivery steps here.

Before delivery, prove the riskiest condition with a test that fails when that condition is broken, and run every test whose subject is a changed file, not only the new ones. Also run `sanad-dev test -- test/guards` from each of `agent/` and `client/` whose code changed, or from both for shared contract changes (CLI grammar, protocol, size limits). For agent CLI grammar or contract fixture changes, also run the Client lane and confirm its job ran. For a change to a native iOS, macOS or Android file (Swift, Objective-C, Kotlin, Java, Gradle, plist, Podfile, CMake, or C++ under `client/<platform>/` or a `client/third_party/*` plugin), compile that platform before the report — iOS `fvm flutter build ios --simulator --debug`, macOS `fvm flutter build macos --debug`, Android `fvm flutter build apk --debug` from `client/` — and put the command and its result in the report; Windows and Linux native files are not covered yet. After editing a skill listed in `agent/bundled_skills.json`, run `fvm dart run tool/generate_bundled_skills.dart` and `fvm dart run tool/generate_bundled_skills.dart --check` from `agent/`, then commit the generated output with the edit.
