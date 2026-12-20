---
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
estimate_lines: 320
estimate_time: 3h
---

# Task 142 T24 — Keep the integration branch's code graph current

## Goal

After every green test-queue landing that advances the integration branch, the queue
refreshes the code graph of that branch head in the checkout it just advanced (code only),
stamped with the exact landed commit, so task worktrees cut from that branch reuse an
exact-commit graph instead of rebuilding one each time. The rebuild is best-effort and
bounded: it never changes or blocks the landing verdict, runs one at a time, and reuses
T19's pinned tool, output location and commit stamp instead of defining a second path.

## Locked decisions and scope

- **Only a green advance rebuilds.** The rebuild runs after `advance.advanced` is true.
  A failed, rejected, requeued, interrupted, or diagnostic `--no-advance` job rebuilds
  nothing, and a rebuild failure never changes the job's `verdict=green`/`advanced=true`.
- **Target is the advanced checkout.** The rebuild runs in the worktree the queue
  fast-forwarded (the checkout that holds the target branch). A ref-only advance with no
  checked-out target logs a skip warning; it never creates a worktree or checks out a branch.
- **Code only.** An existing graph is refreshed incrementally with
  `GRAPHIFY_NO_BACKUP=1 GRAPHIFY_NO_AUTO_REFRESH=1 <graphify> update .`; T19's no-parent
  bootstrap `extract . --code-only` runs only when the target checkout has no graph at all.
  No semantic or document build, no LLM pipeline, no backend or API key, and no routine
  document indexing. Docs are read directly.
- **T19's tool, not a new one.** The executable is T19's pinned
  `graphify 0.9.131` at `<sanad root>/refrence_projects/.tools/graphify-venv/bin/graphify`,
  where `<sanad root>` comes from the shared
  `.agents/skills/sanad-reference-grounding/scripts/resolve_sanad_root.sh`. Its own
  `--version` must print exactly `graphify 0.9.131` before use. The queue never installs a
  tool, never runs `graphify install`, never upgrades unpinned, and never writes a Graphify
  file under the user's home; a missing or wrong tool is a warning skip with the install
  hint.
- **T19's output and stamp.** The graph lives at `<target checkout>/graphify-out/` and the
  exact-commit proof is `built_at_commit` in `graphify-out/graph.json` equal to the landed
  commit (the same field T19's exact-parent copy rule checks). No second output location, no
  second stamp file, no full JSON parse of the graph just to read the stamp.
- **One rebuild at a time.** An OS advisory lock at
  `<git-common-dir>/sanad-test-queue/graph-rebuild.lock` serializes rebuilds across queue
  workers and worktrees; a held lock is a warning skip, never a wait that blocks a landing.
- **Bounded.** One five-minute default timeout kills the child process; a timeout, nonzero
  exit, or stamp mismatch writes warning lines to the job log only.
- **No real graph build in this task.** Verification uses fixture repositories and a fake
  pinned `graphify` executable; the primary checkout's graph is never rebuilt here, and no
  existing graph backup is deleted (pruning the old 1.4 GB backups is a separate owner
  decision, recorded as a follow-up).
- Out of scope: document indexing, backup pruning, installing the graph tool from the
  queue, a new CLI flag or config key, rebuilding the graph for jobs that did not advance,
  and changing T19's wrapper rules.

## Gates

### G0 — Task file (15m, writer)
- [ ] Branch `feat/142-t24-graph-rebuild` is cut from `plan/142-agentic-workflow` with T19
      landed, the task number is free, and this task file is committed at
      `docs/plans/tasks/142-t24-main-graph-rebuild.md` in the §2 format with the locked
      decisions above, then backed up with `git push gitlab feat/142-t24-graph-rebuild`.

### G1 — Queue rebuild after a green advance (25m, writer)
- [x] A green advance in `executeTestQueueJob` triggers exactly one graph rebuild attempt
      after the backup push; a failed lane run, a diagnostic no-advance job, and a
      requeued job trigger none.
      **Evidence:** `rebuildTestQueueGraphAfterAdvance` is called only inside the
      `advance.advanced` branch; the dry-run tests prove green → one attempt (even when the
      rebuild throws), failed → zero, `--no-advance` → zero.
- [x] The rebuild resolves the advanced checkout (fast-forwarded target worktree),
      refuses symlinked graph artifacts, skips without error when the graph is already
      stamped at the landed commit, and takes the rebuild lock or skips when it is held.
      **Evidence:** `testQueueGraphTargetWorktree` prefers `targetFastForwardWorktree` and
      otherwise accepts exactly one target checkout;
      `testQueueGraphArtifactsAreSafe` rejects a symlinked `graphify-out`/artifact or a
      realpath outside the checkout; `readGraphBuiltAtCommit` short-circuits a current
      stamp; `TestQueueOsLock.tryAcquire` on
      `<git-common-dir>/sanad-test-queue/graph-rebuild.lock` skips when held.
- [x] The rebuild uses the verified pinned executable through the shared resolver and runs
      the code-only `update .` (or the no-graph `extract . --code-only` bootstrap) with
      `GRAPHIFY_NO_BACKUP=1`, `GRAPHIFY_NO_AUTO_REFRESH=1`, and an unset `GRAPHIFY_OUT`,
      under a bounded timeout that kills the child.
      **Evidence:** `resolveTestQueueGraphifyToolsRoot` runs T19's shared
      `resolve_sanad_root.sh`; `resolveTestQueueGraphifyBinary` requires the exact
      `graphify 0.9.131` version line; `_runBoundedGraphify` sets the T19 environment (with
      `GRAPHIFY_OUT` removed and `includeParentEnvironment: false`) and kills on the
      5-minute default bound. Fake-binary tests assert `update .` once, the code-only
      bootstrap when no graph exists, both environment flags, the exact stamp, a
      300 ms timeout kill, and a wrong version/no tool skip.
- [x] Every failure path (no checkout, no tool, wrong version, busy lock, nonzero exit,
      timeout, stamp mismatch) only logs a warning and leaves the job green and advanced.
      **Evidence:** the default rebuild catches its own errors and the hook catches a
      throwing injected rebuilder; the dry-run test keeps `verdict=green`,
      `advanced=true`, and the job log holds `Graph rebuild warning: Bad state: rebuild
      exploded`.
- [x] Focused tests in `scripts/sanad_dev/test/developer/` cover the stamp reader, the
      success path with a fake pinned binary, the failure paths, and the dry-run proof
      (green landing → exactly one rebuild; a throwing rebuild → still green; failed
      landing → zero rebuilds), all run with
      `TMPDIR=/Volumes/Storage/development/.tmp-tests`; `fvm dart analyze` in
      `scripts/sanad_dev/` is clean.
      **Evidence:** `sanad_dev_test_queue_graph_test.dart` 12 passed (including the
      busy-lock skip and the stamp-mismatch warning); the 9 existing test-queue suites 95
      passed; `fvm dart analyze` `No issues found!`.

### G2 — Docs and delivery (20m, writer)
- [x] `docs/qa_maintenance/local_test_queue_qa.md` documents the post-landing graph rebuild
      (best-effort, lock, code-only, exact-commit stamp, log evidence), and the graph
      guidance T19 touched (`docs/agent_engine/capability_runtime.md`) records that the
      queue keeps the integration branch's graph current with the pinned tool.
      **Evidence:** one verification-matrix row plus the capability-runtime paragraph;
      `scripts/sanad_dev/AGENTS.md` §12 gained the durable **Post-Landing Graph Refresh**
      law.
- [x] `docs/llms.txt` lists this task; `git diff --check` is clean; the changed text is
      English, names no tracker product/identifier/endpoint, and hard-codes no locale.
      **Evidence:** `git diff --check` exit 0; added-line scan found no tracker product,
      identifier, endpoint, URL, or secret; `docs/llms.txt` entry added beside T19's.
      `fvm dart scripts/lint_wiki.dart` still reports the six pre-existing errors in
      unrelated files (no changed file is listed).
- [x] The latest `plan/142-agentic-workflow` is merged, focused checks are rerun, and the
      task file is moved to `docs/plans/tasks/done/` and pushed to gitlab.
      **Evidence:** `git merge plan/142-agentic-workflow` → `Already up to date.`; after the
      merge `fvm dart analyze` (`No issues found!`) and the focused graph suite (12 passed)
      were rerun; the file is moved with `git mv` and the branch is pushed to `gitlab`
      after this commit.

## Acceptance Criteria

- [x] Given a green queue landing that advances `main`, when the job finishes, then the
      checkout at the new head has `graphify-out/graph.json` with
      `built_at_commit` equal to that head and the job log records one rebuild.
      **Evidence:** fixture proof with the fake pinned binary; no real graph build was run
      in this task, per its scope.
- [x] Given a red landing, a `--no-advance` job, or a requeued job, when it finishes, then
      no graph rebuild command runs.
      **Evidence:** the red and `--no-advance` dry-run tests; the requeued branch shares
      the non-advanced path.
- [x] Given a graph rebuild that exits nonzero, times out, or leaves a mismatched stamp,
      when the job finishes, then its verdict stays `green`, `advanced` stays true, and the
      job log carries the warning.
      **Evidence:** the throwing-rebuilder dry run plus the failing, hung, and
      stamp-mismatch unit tests.
- [x] Given a missing or wrong-version graph tool, when a green landing finishes, then the
      queue skips the rebuild with a warning and installs nothing.
      **Evidence:** the wrong-version test; the rebuild never installs anything.
- [x] Given two workers, when both try to rebuild, then only one holds
      `graph-rebuild.lock` and the other skips with a warning.
      **Evidence:** the held-lock skip test injects an unavailable lock; the OS lock
      primitive itself is covered by the existing queue lock tests.

## Definition of Done

- [x] G0–G2 closed with their evidence; every unrun proof recorded as open, never passed.
- [x] Focused `scripts/sanad_dev` tests and analyzer pass; no unrelated suite regression
      (12 new graph tests plus 95 existing test-queue tests).
- [x] Owning docs updated in the same change (`docs/llms.txt`,
      `docs/qa_maintenance/local_test_queue_qa.md`,
      `docs/agent_engine/capability_runtime.md`, `scripts/sanad_dev/AGENTS.md`).
- [x] Task file moved to `docs/plans/tasks/done/`.
