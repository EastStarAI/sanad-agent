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
- [x] Branch `feat/142-t24-graph-rebuild` is cut from `plan/142-agentic-workflow` with T19
      landed, the task number is free, and this task file is committed at
      `docs/plans/tasks/142-t24-main-graph-rebuild.md` in the §2 format with the locked
      decisions above, then backed up with `git push gitlab feat/142-t24-graph-rebuild`.
      **Evidence:** `fb82689c` committed the file and the branch was pushed to `gitlab`.

### G1 — Queue rebuild after a green advance (25m, writer)
- [x] A green advance in `executeTestQueueJob` triggers exactly one graph rebuild attempt
      after the backup push; a failed lane run, a diagnostic no-advance job, and a
      requeued job trigger none.
      **Reopened (review R1 finding 1):** the green result must be persisted before and
      independently of the refresh; the current ordering persists it after the rebuild.
      **Evidence (round 2):** `executeTestQueueJob` calls `_finalizeJob` and returns the
      finalized job before `rebuildTestQueueGraphAfterAdvance`, which is still called only
      inside the `advance.advanced` branch. Tests prove green → one attempt (even when the
      rebuild throws), failed → zero, `--no-advance` → zero, requeued (moved target) →
      zero, and durable-result-before-refresh ordering with a 1 s slow fake that reads the
      persisted green job while the refresh is still running.
- [x] The rebuild resolves the advanced checkout (fast-forwarded target worktree),
      refuses symlinked graph artifacts, skips without error when the graph is already
      stamped at the landed commit, and takes the rebuild lock or skips when it is held.
      **Reopened (review R1 findings 2–3):** path discovery after a ref-only advance, missing
      checkout revalidation, and incomplete output-tree checks must be corrected.
      **Evidence (round 2):** only `job.targetFastForwardWorktree` is used; a ref-only
      advance logs `advance was ref-only` and never discovers a checkout afterwards.
      `revalidateTestQueueGraphCheckout` runs under the lock and checks toplevel,
      `git-common-dir == context.commonDir`, the target branch, and `HEAD == landed SHA`.
      `inspectTestQueueGraphOutputTree` walks the whole tree without following links and
      refuses symlinked directories/artifacts, a redirected `.graphify_root` or nested
      cache entry, non-regular files, a partial bootstrap destination, a missing
      `manifest.json`, and metadata resolving outside the checkout.
      `readGraphBuiltAtCommit` short-circuits a current stamp; `TestQueueOsLock.tryAcquire`
      on `<git-common-dir>/sanad-test-queue/graph-rebuild.lock` skips when held, and a real
      cross-process holder (`test/support/test_queue_lock_probe.dart`) blocks it until exit.
- [x] The rebuild uses the verified pinned executable through the shared resolver and runs
      the code-only `update .` (or the no-graph `extract . --code-only` bootstrap) with
      `GRAPHIFY_NO_BACKUP=1`, `GRAPHIFY_NO_AUTO_REFRESH=1`, and an unset `GRAPHIFY_OUT`,
      under a bounded timeout that kills the child.
      **Reopened (review R1 findings 1, 4):** every child phase needs the shared deadline,
      its own process group with kill+reap, and a minimal environment allowlist.
      **Evidence (round 2):** `resolveTestQueueGraphifyToolsRoot` runs T19's shared
      `resolve_sanad_root.sh`; `resolveTestQueueGraphifyBinary` requires the exact
      `graphify 0.9.131` version line. One `_GraphRefreshDeadline` bounds the resolver, the
      version probe, and the rebuild. Each child runs through
      `developer_test_queue_graph_process.dart` in its own process group (`bash set -m`),
      is killed and reaped before the lock is released, and gets a minimal allowlist
      (locale/TZ/SystemRoot, fixed `PATH`, private `HOME`/`TMPDIR`/`XDG_CACHE_HOME`, `PWD`,
      `PYTHONNOUSERSITE=1`, `GRAPHIFY_NO_BACKUP=1`, `GRAPHIFY_NO_AUTO_REFRESH=1`; no
      `SANAD_HOME`, no `GRAPHIFY_OUT`, no secrets). Its pgid is recorded at
      `graphRebuildPgidFile` and `cleanupAbandonedTestQueueGraphGroup` sweeps it at worker
      start. Tests assert `update .` once from the checkout root, the code-only bootstrap,
      both flags, the exact stamp, a timeout that leaves a grandchild dead, sentinel
      environment exclusion, and a wrong version/no tool skip.
- [x] Every failure path (no checkout, no tool, wrong version, busy lock, nonzero exit,
      timeout, stamp mismatch) only logs a warning and leaves the job green and advanced.
      **Reopened (review R1 findings 4–5):** diagnostics must stay bounded/safe, and the
      unchanged-code parent-stamp case must be handled after verification.
      **Evidence (round 2, corrected in round 3):** the default rebuild catches
      its own errors and the hook catches any error it raises; a job-level
      fixture now runs a failing (`exit 1`), a hung (killed at 2 s), and a
      locked rebuild and asserts each keeps `verdict=green` and
      `advanced=true` with its bounded warning. `testQueueGraphSafeDiagnostic`
      collapses control characters and bounds each warning to ~300 characters.
      `_certifyUnchangedCodeGraph` accepts a graph still stamped at the landed
      commit's first parent only when every changed path is non-code and
      tracked state is clean, patching only the 40 hash bytes in `graph.json`
      on bytes (a multibyte graph stays valid JSON); a non-parent stamp or a
      pending tracked code edit refuses and warns.
- [x] Focused tests in `scripts/sanad_dev/test/developer/` cover the stamp reader, the
      success path with a fake pinned binary, the failure paths, and the dry-run proof
      (green landing → exactly one rebuild; a throwing rebuild → still green; failed
      landing → zero rebuilds), all run with
      `TMPDIR=/Volumes/Storage/development/.tmp-tests`; `fvm dart analyze` in
      `scripts/sanad_dev/` is clean.
      **Reopened (review R1 findings 2–6):** tests must cover linked/ref-only checkouts,
      redirected marker/cache, sentinel environments, cross-process lock contention and
      crash reacquisition, descendant death on timeout, durable result ordering, exact
      checkout, and requeue.
      **Evidence (round 2, extended in round 3):** `sanad_dev_test_queue_graph_test.dart`
      30 passed (exact linked checkout distinct from primary and candidate, ref-only skip,
      redirected marker/cache with no external write, partial bootstrap and non-regular
      refusal, sentinel environment, cross-process lock contention, crash cleanup and
      worker-start sweep of a real group leader, descendant death on timeout, timeout
      during the child with no live process or record, reuse of a recorded group,
      durable ordering, requeue, unchanged-code certification and its refusals for code
      change, non-parent stamp, and tracked edit, a multibyte stamp patch, a branch moved
      during the version probe, and the job-level failing/hung/locked matrix); the 9
      existing test-queue suites 95 passed; `fvm dart analyze` `No issues found!`.

### G2 — Docs and delivery (20m, writer)
- [x] `docs/qa_maintenance/local_test_queue_qa.md` documents the post-landing graph rebuild
      (best-effort, lock, code-only, exact-commit stamp, log evidence), and the graph
      guidance T19 touched (`docs/agent_engine/capability_runtime.md`) records that the
      queue keeps the integration branch's graph current with the pinned tool.
      **Reopened (review R1 finding 6):** the QA row must match the new fixture coverage and
      `scripts/sanad_dev/AGENTS.md` §12 must say the command runs from the target checkout
      root and writes into `graphify-out/`.
      **Evidence (round 2):** the QA matrix row now names the round-2 coverage (persisted
      result, exact checkout, revalidation, link-free tree validation, env isolation,
      shared deadline, kill/reap, cross-process lock, worker sweep, certification), and
      AGENTS.md §12 states the command runs from the target checkout root and writes into
      `graphify-out/`.
- [x] `docs/llms.txt` lists this task; `git diff --check` is clean; the changed text is
      English, names no tracker product/identifier/endpoint, and hard-codes no locale.
      **Evidence:** `git diff --check` exit 0; added-line scan found no tracker product,
      identifier, endpoint, URL, or secret; `docs/llms.txt` entry added beside T19's.
      `fvm dart scripts/lint_wiki.dart` still reports the six pre-existing errors in
      unrelated files (no changed file is listed).
- [x] The latest `plan/142-agentic-workflow` is merged, focused checks are rerun, and the
      task file is moved to `docs/plans/tasks/done/` and pushed to gitlab.
      **Evidence:** `git merge plan/142-agentic-workflow` merged to `b89b99b8`; after the
      merge `fvm dart analyze` (`No issues found!`) and the focused graph and runner suites
      (28 passed) were rerun; the file was moved with `git mv` in round 1 and the branch is
      pushed to `gitlab` after this commit.

### G3 — Review round 2 fixes (30m, writer)
- [x] Persist the green job result before and independently of the refresh; one shared
      deadline over all child phases; each child runs in its own process group killed and
      reaped before lock release; crash cleanup for a recorded group.
      **Evidence:** `_finalizeJob` precedes the refresh in `executeTestQueueJob`;
      `_GraphRefreshDeadline` bounds resolver, version probe, and rebuild; the
      `bash set -m` process-group runner kills and reaps before lock release and records
      the pgid; `cleanupAbandonedTestQueueGraphGroup` sweeps it at worker start. Tests
      cover durable ordering, descendant death on timeout, crash cleanup, and the worker
      sweep of a real group leader.
- [x] Rebuild only the checkout recorded by the successful fast-forward; skip a ref-only
      advance; under the lock and right before invoking, revalidate repository identity,
      target branch and `HEAD == landed SHA`.
      **Evidence:** only `job.targetFastForwardWorktree` is read; the ref-only test logs
      `advance was ref-only`; `revalidateTestQueueGraphCheckout` checks toplevel,
      common dir, branch, and HEAD under the lock, and the exact-checkout test proves the
      linked target runs instead of primary or candidate.
- [x] Validate the complete `graphify-out/` tree without following links under the lock
      before invoking (including `.graphify_root` and nested cache entries), refuse partial
      bootstrap destinations and non-regular artifacts.
      **Evidence:** `inspectTestQueueGraphOutputTree` plus the redirected marker/cache
      (no external write), partial bootstrap, non-regular artifact, and missing manifest
      tests.
- [x] Give every child phase a minimal environment allowlist and an isolated writable
      Home/cache; keep job-log diagnostics bounded and safe.
      **Evidence:** `testQueueGraphChildEnvironment` in
      `developer_test_queue_graph_process.dart`; the run dir is
      `<stateDir>/graph-run/{home,tmp,cache}`; the sentinel-environment test proves parent
      values do not leak; `testQueueGraphSafeDiagnostic` collapses control characters and
      bounds length.
- [x] Certify a parent-stamped graph at the landed HEAD only when the code-only diff
      between parent and HEAD is empty, updating T19's single `built_at_commit` field.
      **Evidence:** `_certifyUnchangedCodeGraph` (first-parent check, mirrored 0.9.131
      code extensions/manifests, docs/assets allowlist, clean tracked state) patches only
      the 40-char hash in place; tests cover acceptance and refusal for a non-parent stamp
      and for tracked edits.
- [x] Tests: linked target distinct from primary and candidate; ref-only advance followed
      by a checkout; redirected marker/cache paths with no external write; partial
      bootstrap and non-regular artifact refusal; synthetic sentinel environment;
      cross-process lock contention and crash reacquisition; timeout asserting child and
      descendant death; durable result before refresh and exact checkout assertion;
      requeued job rebuilds nothing; unchanged-code certification and its refusal.
      **Evidence:** all covered in `sanad_dev_test_queue_graph_test.dart` (30 passed),
      with the cross-process lock holder in `test/support/test_queue_lock_probe.dart`.

### G4 — Review round 3 fixes (25m, writer)
- [x] Patch `built_at_commit` on bytes, verify the value and the following JSON bytes,
      and write the result through a temp file renamed over the graph; a multibyte graph
      stays valid JSON and only the 40 hash bytes change.
      **Evidence:** `updateGraphBuiltAtCommit` searches the byte tail for the ASCII field,
      parses the value bytes, checks the closing quote and the next structural byte, and
      renames `graph.json.patching` over the original; the non-ASCII test asserts the exact
      expected bytes and a successful `jsonDecode`.
- [x] Repeat the checkout revalidation (and the output-tree inspection) after the version
      probe and immediately before invoking Graphify.
      **Evidence:** the late checks sit after `resolveTestQueueGraphifyBinary`; the fixture
      switches the target branch during `--version` and proves the rebuild is refused with
      no `update` invocation.
- [x] Make the recorded group id known before the child can be orphaned; keep the record
      when the group survives the reap bound; terminate an existing recorded group before
      its record is reused.
      **Evidence:** the wrapper becomes session/group leader (`perl -MPOSIX` setsid, with
      the bash job-control fallback) and records its own pid before exec, so the timeout
      path can terminate `process.pid` directly; `leftBehindGroup` keeps the file;
      `cleanupAbandonedTestQueueGraphGroup` runs before the run directory is reused and
      keeps both on failure. Fixtures cover a timeout during the child and reuse of a live
      recorded group.
- [x] Correct the QA matrix and task evidence to the fixtures that exist, and add the
      missing job-level and certification fixtures.
      **Evidence:** the QA row and G1/G3 text now name the real fixtures; the graph suite
      adds a failing, hung, and locked job-level rebuild (each `verdict=green`,
      `advanced=true`), a non-parent-stamp refusal, and a tracked-edit refusal.
- [x] Bound the checkout/certification git children by the shared deadline.
      **Evidence:** `_runGraphGit` starts git and kills it when the deadline expires;
      `revalidateTestQueueGraphCheckout` and `_certifyUnchangedCodeGraph` receive
      `deadline.remaining`.

## Acceptance Criteria

- [x] Given a green queue landing that advances `main`, when the job finishes, then the
      checkout at the new head has `graphify-out/graph.json` with
      `built_at_commit` equal to that head and the job log records one rebuild.
      **Evidence:** fixture proof with the fake pinned binary; no real graph build was run
      in this task, per its scope.
- [x] Given a red landing, a `--no-advance` job, or a requeued job, when it finishes, then
      no graph rebuild command runs.
      **Evidence:** the red and `--no-advance` dry-run tests plus a requeued-job test that
      moves the target branch mid-run (`verdict=requeued`, `reason=target-moved`, zero
      rebuild calls).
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
      **Evidence:** a real cross-process holder (`test/support/test_queue_lock_probe.dart`)
      keeps the lock until it exits and the rebuild then runs; the held-lock skip test also
      injects an unavailable lock, and the OS lock primitive is covered by the existing
      queue lock tests.

## Definition of Done

- [x] G0–G4 closed with their evidence; every unrun proof recorded as open, never passed.
- [x] Focused `scripts/sanad_dev` tests and analyzer pass; no unrelated suite regression
      (30 graph tests plus 95 existing test-queue tests).
- [x] Owning docs updated in the same change (`docs/llms.txt`,
      `docs/qa_maintenance/local_test_queue_qa.md`,
      `docs/agent_engine/capability_runtime.md`, `scripts/sanad_dev/AGENTS.md`).
- [x] Task file moved to `docs/plans/tasks/done/`.
