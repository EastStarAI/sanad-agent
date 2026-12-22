---
id: 616
title: Emit context_compaction.completed once per transition
status: pr_ready
gate: G5 complete — PR #641 ready for review
created: 2026-12-17
updated: 2026-12-17
issue: EastStarAI/sanad-agent#616
delivery: own PR
---

# Task 616 — Emit `context_compaction.completed` once per transition

## Goal

One compaction emits exactly one initial `context_compaction.completed` on successful activation plus at most one same-ID enrichment when `provider_confirmed_request_tokens_after` first becomes available; later identical post-boundary confirmations emit nothing and perform no unnecessary write or coordinator call, while every existing compaction immutability law stays green. Counts are raw daemon publications before client dedup, not client tiles.

## Locked decisions and scope

- Agent-only fix; no client changes, no protocol/schema change, no compaction threshold/logic or notification wording changes. Client transport dedup stays as-is and is not the fix.
- **Three live completion emission sites** (all in `agent/lib/engine/runtime/compaction_coordinator.dart`): initial post-activation completion at :405–417 (after successful activation at :351–356); post-boundary enrichment at :139–152; legacy/provider-usage enrichment at :100–113 (no production `agent/lib` caller for that coordinator method). History row construction in `history_row_placement.dart:169–170` is hydration, not live publication; `CompactionLifecycleRelay`/`CompactionLifecycleBroadcaster` fan out events and do not own the write-once decision.
- Leave the initial post-activation completion unchanged. In both reconciliation methods preserve existing payload guards and bool acceptance (fresh or idempotent, under each method's existing rules); emit only on a fresh confirmation. Preserve payload and deterministic identity `context_compaction:<compactionId>:completed`.
- Repository (`CompactionBoundaryRepository.reconcilePostBoundaryUsage` and `reconcileProviderUsage`) returns a typed nullable result `{record, changed}`: `null` rejects; accepted idempotent repeat is non-null with `changed == false`; fresh write-once confirmation is `changed == true`. Do not infer the transition from having a row or metrics. Both methods write the same guarded confirmed field, so there is at most one enrichment total, not one per method. The legacy coordinator method has no request parameter and the post-boundary repeat accepts a legacy confirmed row with `postStatus == null`; "exact request/tokens" is therefore not a blanket bool contract. G2 prohibits SQL text, predicate, transaction, and schema changes.
- **Successful-call memoization, not an attempt latch or async single-flight.** Keep one successful `(compactionId, stepRequestId)` key per orchestrator/current provider dispatch. Clear it when staging each provider attempt (including same-step retry; streaming staging at `runner_stream_coordinator.dart:517` and non-streaming staging at `agent_runner.dart:1144`) and in `resetRunFlags()` (`runner_compaction_orchestrator.dart:125`) for a new authoritative run. A different model step or boundary is a miss. A fork starts an independent idle child and must not copy/share this cache (`agent/lib/interfaces/platforms/sanad_gateway/AGENTS.md:75`); no fork plumbing or checkpoint field. Do not change the durable reservation/request identity to the wire attempt ID. Check the cache only around the synchronous reconciliation call, after existing baseline/wire-proof work (`runner_compaction_orchestrator.dart:199–230`); set the key only after `true`, never on a miss/rejection, absent/zero usage, or unusable finish. Leave reservation and missing-usage finalization untouched. Scope the one-call acceptance to one successful dispatch; rejection before a first success must not suppress the next eligible chunk. A changed attempt may consult the repository again, but cannot overwrite or re-emit a confirmed value. The repository remains authoritative; the cache is advisory only.
- Ownership / File Size Ratchet: `agent/lib/evolution/db/compaction_boundary_repository.dart` is exactly 1146 lines on baseline and allowlisted at 1146 (`agent/test/guards/file_size_ratchet_guard_test.dart:28`); it may only shrink. The guard rejects overflow but does not itself require a decrease. Repository source must end strictly below 1146 lines and the allowlist entry must be set to its measured post-format line count in the same PR (never raised). Add a small cohesive owner `agent/lib/evolution/models/compaction_usage_reconciliation.dart` owning usage reconciliation's pure domain result/policy: the typed reconciliation result and the verbatim moved `_targetOutcomeFor` policy (`compaction_boundary_repository.dart:275–291`, used at :347 and :556; target interpretation unchanged). New owner at most 1000 lines with no allowlist entry. Keep SQL with the repository (`agent/lib/evolution/AGENTS.md`); no new SQL owner.
- Out of scope: removing the production-unused `reconcileProviderUsage` path, changing client dedup, parity for the missing `updatedRows == 1` check in `reconcilePostBoundaryUsage` (closed follow-up only), any design/UX change (design/UX = owner decision), timing benchmarks, broad refactors.

## Gates

### G0 — Commit the task file and open the Draft PR
- [x] Commit this file at `docs/plans/tasks/616-compaction-completed-once.md` on branch `fix/616-compaction-completed-once` with a plan-referenced message (no attribution lines).
- [x] Push the branch and open a Draft PR (`Closes #616`) with the mandatory `type/bug` and `comp/agent` labels and focused summary/verification notes. Draft PR: #641.
- [x] Set current status/gate in this file and record remaining-work estimate.

### G1 — Red-first behavior regressions against the existing API
- [x] Commit runnable regressions against the existing API; record assertion failures for extra events and extra reconciliation calls, not compile errors. Keep already-passing invariants as guards. Repository typed `changed` assertions are deferred to G2 because `changed` does not compile against the current return type.
- [x] Coordinator (`agent/test/engine/runtime/compaction_coordinator_test.dart`): cover a real activation producing exactly one completion, then a fresh confirmation producing exactly one additional completion with the same ID and newly populated confirmed metric; repeat 100 times and assert no further emission (currently red: repeat emits) and `true` for accepted repeats. For the legacy method, assert a fresh emission, accepted repeat silence, and rejection silence too (repeat/rejection silence red where applicable). Include one mixed-method repeat (post-boundary fresh, legacy same-token repeat) proving the at-most-one limit is shared. Existing immutability assertions remain guards for later request, different tokens, and route rejection.
- [x] Streaming (`agent/test/engine/runtime/compaction_streaming_usage_reconciliation_test.dart`): reuse the coordinator registration at :562; start with a genuinely reserved, unconfirmed boundary; use an unusable/no-input prefix then 100 eligible usage chunks; assert the first confirmation is persisted, exactly one enrichment reaches the real broadcaster's collecting sink, and a counting coordinator sees one reconciliation for the eligible burst (currently red: per-chunk calls/emissions). Avoid a separate socket/client harness. Existing trailing-usage (:675–735) and same-route retry (:917–954) scenarios remain guards.
- [x] Run the changed test files one at a time (one file per process), record the red assertion failures, and commit the red tests.

Red evidence (2026-12-17): coordinator file — 16 passed, 2 new tests failed on extra completed event length 3 vs expected 2; streaming file — 23 passed, new test failed with 101 completed events vs expected 2 (and per-chunk coordinator calls).

### G2 — Repository transition result, coordinator call-site migrations, and ratchet
- [x] Add `agent/lib/evolution/models/compaction_usage_reconciliation.dart` with the typed result (`record`, `changed`, constructors for confirmed/unchanged) and the verbatim moved post-boundary target-outcome helper.
- [x] Update `reconcilePostBoundaryUsage` and `reconcileProviderUsage` to return the typed result, preserving every existing immutability/route/reserved/legacy rule and null rejection; no SQL text, predicate, transaction, or schema change.
- [x] Migrate both coordinator call sites and their `changed` emission gates in the same commit: `reconcilePostBoundaryUsage` and `reconcileProviderUsage` read `result.record` and emit only on `result.changed`; preserve payload guards, existing bool acceptance (fresh or idempotent under each method's existing rules), and deterministic identity. Leave the initial post-activation completion unchanged.
- [x] Update existing repository test call sites mechanically to the typed result. Add typed repository assertions: fresh `changed == true` / accepted repeat non-null `changed == false` for both methods; persisted values unchanged on repeat (compare values, not decoded object identity). If using `SELECT total_changes()`, sample on the same SQLite connection and check the unchanged delta across the repeat only.
- [x] Run repository test, coordinator test, and ratchet test one file per process. The repository source must be strictly below 1146 lines; set the allowlist entry to its measured post-format line count (never raised); verify the new owner has no allowlist entry and is <=1000 lines. Commit.

G2 evidence (2026-12-17): repository source measured 1136 lines (allowlist 1136); repository file 40 passed; coordinator file 18 passed; ratchet file 4 passed.

### G3 — Orchestrator memoization cache and streaming/call-count green gate
- [x] Add one successful `(compactionId, stepRequestId)` key per orchestrator/current provider dispatch in `RunnerCompactionOrchestrator`; clear it when staging each provider attempt (streaming at `runner_stream_coordinator.dart:517`, non-streaming at `agent_runner.dart:1144`, including same-step retry) and in `resetRunFlags()` for a new authoritative run; set it only after a confirmed `true`; check it only around the synchronous reconciliation call after baseline/wire-proof work; leave reservation and missing-usage finalization untouched. No fork plumbing or checkpoint field.
- [x] Add small counting cases: same key `false` then `true` (the later eligible chunk still tries; rejection before first success does not suppress it), changed step and changed boundary (miss), and a new attempt with the same key after a hit (one new consultation, no new enrichment or overwrite); assert run reset clears a hit when tested through the same fixture; fork isolation is shown by separate orchestrator instances, not an end-to-end fork test. Do not force every guard test red before the fix.
- [x] Make G1 coordinator/streaming tests green; counting coordinator sees one reconciliation per eligible burst; one enrichment reaches the broadcaster sink; no extra emission on retries.
- [x] Run coordinator and streaming test files one file per process and commit.

G3 evidence (2026-12-17): new `runner_compaction_orchestrator_cache_test.dart` — 4 passed; streaming file — 24 passed; coordinator file — 18 passed.

### G4 — Documentation and graph
- [x] Update `docs/technical/context_compaction.md` §8.4 (:525–532): one initial completion on successful activation plus at most one same-ID enrichment when the confirmed field first becomes available; no subsequent repeat emission or write; repeat confirmation is a no-op.
- [x] Update `docs/technical/communication_protocols.md` (:1435–1441) to state the same daemon-side guarantee for repeated identical confirmations.
- [x] Add one concise invariant to the nearest owning compaction section in `agent/lib/engine/AGENTS.md` (:66–85) for transition-only completed emission and no repeat emission/write; leave `agent/AGENTS.md` and evolution's existing write-once law alone.
- [x] Use the streaming test's broadcaster sink as the delivery assertion (no new client/device test). Keep the event/coordinator call count comparison as before/after performance evidence; no timing benchmark.
- [x] Run `graphify update .` and commit docs + graph updates.

G4 evidence (2026-12-17): `docs/technical/context_compaction.md` §8.4, `docs/technical/communication_protocols.md`, and `agent/lib/engine/AGENTS.md` compaction invariant updated; `graphify update .` rebuilt the graph.

### G5 — Verification and delivery
- [x] Run `fvm dart analyze` in `agent/` and each focused test file one at a time (one file per process; never a whole directory). Report exact results.
- [x] Record red->green evidence and analyzer/test results in this task file.
- [x] Merge latest `origin/main` into the branch (never rebase), resolve conflicts fail-closed; rerun the changed test files one at a time, the ratchet test, and `fvm dart analyze`.
- [x] Push and mark the PR ready; update task status to done/PR ready and remaining-work estimate.

G5 evidence (2026-12-17): `git fetch origin && git merge origin/main --no-edit` -> Already up to date (origin/main `d6ffe1ac`). Final `fvm dart analyze` -> No issues found. Focused files one per process: `compaction_boundary_repository_test.dart` 40 passed; `compaction_coordinator_test.dart` 18 passed; `compaction_streaming_usage_reconciliation_test.dart` 24 passed; `runner_compaction_orchestrator_cache_test.dart` 4 passed; `file_size_ratchet_guard_test.dart` 4 passed. PR #641 marked ready for review; task status PR ready.

## Acceptance Criteria

- [-] Given a successful activation, when compaction completes, then exactly one initial `context_compaction.completed` is published.
- [-] Given the first fresh post-boundary confirmation, when it is accepted, then exactly one same-ID enrichment is published with the newly populated confirmed metric and reaches the real broadcaster collecting sink; body/identity unchanged.
- [-] Given 100 identical accepted reconciliations after that, when they run, then no additional completed event is published and each accepted repeat returns `true`.
- [-] Given the legacy/provider-usage method, when a fresh confirmation, accepted repeat, or rejection occurs, then it emits once on fresh only, silence on repeat/rejection; a mixed-method repeat (post-boundary fresh, legacy same-token repeat) emits no second enrichment, proving the at-most-one limit is shared.
- [-] Given one compaction with a 100-chunk eligible usage burst after an unusable/no-input prefix, when the stream completes, then the first confirmation is persisted, exactly one enrichment is published, and the counting coordinator sees one reconciliation for that burst.
- [-] Given a later request, different tokens, or route mismatch, when reconciliation is attempted, then existing immutability rules hold (no overwrite, no new completed emission).
- [-] Given a repeat confirmation of an already confirmed boundary, when reconciliation runs, then the repository reports `changed == false` with unchanged persisted values and no UPDATE (`SELECT total_changes()` delta unchanged across the repeat on the same connection).
- [-] Given the orchestrator cache, when a same-key confirmation succeeds, then later chunks skip the coordinator; when a call is rejected before first success, the next eligible chunk still tries; a changed step or boundary is a miss; a new attempt with the same key after a hit consults once without new enrichment/overwrite; run reset clears a hit; separate orchestrator instances do not share the cache.
- [-] Given the change, when the size guard runs, then the repository source is strictly below 1146 lines with the allowlist set to its measured post-format count, and the new owner is <=1000 lines with no allowlist entry.
- [-] Given the change, when analyzer and the focused test files run one per process, then they pass.

## Definition of Done

- [-] `cd agent && fvm dart analyze` passes.
- [-] Focused tests pass, one file per process:
  - `cd agent && fvm dart test test/evolution/compaction_boundary_repository_test.dart`
  - `cd agent && fvm dart test test/engine/runtime/compaction_coordinator_test.dart`
  - `cd agent && fvm dart test test/engine/runtime/compaction_streaming_usage_reconciliation_test.dart`
  - `cd agent && fvm dart test test/guards/file_size_ratchet_guard_test.dart`
  - `cd agent && fvm dart test test/interfaces/compaction_lifecycle_broadcaster_test.dart`
  - `cd agent && fvm dart test test/interfaces/compaction_history_parity_test.dart`
- [-] Documentation and contracts updated in the same change; graph updated.
- [-] No client/protocol/schema/SQL predicate changes; ownership boundaries and size ratchet intact.
- [-] Final gate completed: latest `origin/main` merged (never rebased), changed test files rerun one at a time + ratchet + analyzer, branch pushed, PR marked ready.

## Current Status

- Gate: G5 complete — PR #641 ready for review.
- Remaining: 0% (G0–G5 complete; waiting for review).

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
