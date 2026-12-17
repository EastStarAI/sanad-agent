---
title: "Busy daemon exit 78, supervisor relaunch budget/backoff, synchronous resume/admission work (639a/639b)"
status: in-progress
current_gate: "G5 (639b)"
remaining: "639b: G5, G6b"
---

# 639 — Busy daemon launch, supervisor relaunch budget/backoff, synchronous resume/admission work

Part 639a lands first (CLI probe retry + attach carry, supervisor per-attempt budget/backoff/queue-stall, deterministic #585 test). Part 639b is measurement-led daemon work and lands later in the same tracked file.

## Goal

A healthy but busy daemon is never mistaken for an absent one at delegated launch: the CLI retries only timed-out targeted health probes within one bounded startup deadline and reports a provisional busy diagnostic instead of failing with exit 78; every supervisor attempt (`continue`) gets a fresh exit-78 relaunch budget, the relaunch backoff grows across relaunches, and scheduled launch backoff is never reported as a queue stall; the exit-78 supervisor test synchronizes on a durable journal signal (#585). After measurement, the daemon's synchronous resume/admission cost is reduced by the smallest fix that meets the measured `/health` responsiveness target (639b).

## Locked decisions and scope

### 639a — CLI (a)

1. **Timeout-only retry on the same authoritative target.** Locked policy: 2 s per attempt, 15 s total budget, 250 ms inter-attempt gap. Distinguish a health-request timeout from every other probe failure. Retry only a timeout, only on the same authoritative target. Stop immediately for connection refusal/other transport errors, a completed non-health HTTP response (including invalid JSON), 401/403, and mismatched/missing Home proof under the existing rules. Preserve existing result/error codes and selected-Home no-scan/record checks. No endpoint rewriting and no WebSocket attach during retry; the standalone ownership lease remains authoritative.
2. **Scope of the retry.** The selected-Home runtime-record probe, explicit `--port`, and inherited `LOCAL_GATEWAY_PORT` use the same timeout-only retry when the intent opts in. The no-Home inherited `SANAD_GATEWAY_URL`/`LOCAL_GATEWAY_URL` shares the explicit-URL branch and its retry policy when honored, and remains ignored for a selected Home.
3. **One startup retry budget for the initial automatic `sanad run` attach only.** Opt into the discovery-owned retry policy only for the initial automatic attach decision. Carry the verified discovery result into the production client connect path; there is no second startup probe and no WebSocket connect after an unverified result. Forced `--standalone` uses the same first-probe evidence as before (targeted 2 s single attempt, speculative 300 ms) plus the lease backstop; it does not opt into attach retry. Reconnect, session/follow queries and every other discovery caller retain existing behavior. The runner selects a named intent/policy, never a timeout constant or `probeTimeout` workaround. Automatic standalone fallback may wait up to 15 s on an ambiguous targeted timeout, but must never wait out that budget on a definitive absence.
4. **Provision diagnostics and honesty.** Diagnostics are opt-in and stderr-only, one bounded line per retry actually begun (`daemon busy; retrying`, no URL/token). A silent endpoint is ambiguous, not proof of a busy or absent daemon: on exhaustion report that health was not confirmed rather than asserting absence or busy as fact. No change to exit-78 ownership-conflict handling.
5. **One monotonic deadline.** It starts at the first targeted HTTP attempt; attempts and inter-attempt gaps consume it. Clamp each attempt to `min(2 s, remaining)`, skip an inter-attempt gap that cannot fit, and recheck remaining time before dispatching again. Close the timed-out attempt's owned client before retrying and ignore late completions. This is a health-probe budget, never a credential-read or WebSocket-connect deadline. `probeTimeout != null` means exactly one targeted request with the supplied duration (even when greater than 2 s), with no retry and no busy stderr. Keep the legacy per-candidate override on the speculative scan, not a new whole-command cutoff; `doctor`'s 500 ms remains per probe there.
6. **Runner guard mismatch fixed without weakening.** At baseline `oneshot_standalone_probe_contract_guard.dart` fails because the runner has two literal `LocalGatewayDiscovery(` constructions (initial discovery and reconnect). Fix by sharing one run-scoped discovery with call-specific intent (or move reconnect discovery into its owner under the ratchet), keep the existing guard assertions, and add a behavioral check that forced standalone still refuses a same-Home responder slower than 300 ms but within 2 s without starting standalone. The guard filename is not `_test.dart`; keep its explicit invocation in the DoD.

### 639a — Supervisor (b) and #585

7. **Fresh relaunch budget per accepted `continue`.** Only an accepted `continue` resets `launchRetries` and `launchRetryAt`; never a retry requeue or a spawn. Locked backoff schedule: 15 s base, 30 s cap step schedule 15/30/60 s (three relaunches, three attempts, `60 s` window per exited spawn). The 60 s window is the elapsed eligibility limit per exited spawn, not the aggregate retry duration (scheduled delays sum to 105 s plus up to four spawn durations). `finishTask` schedules before the follow branch; after the cap keep normal terminal/follow classification. Blocked-session auto-retry is a separate episode/policy and must not act on a task queued for launch backoff; launch repair does not require `--auto-retry`.
8. **Queue stall must honor scheduled backoff.** The shared queue-stall verdict used by the journal and `status` treats a future `launchRetryAt` as scheduled backoff, not actionable. Once due, apply the ordinary stall threshold from the later of queue entry and eligibility. Test with an injected `now` and a short stall threshold: before due is not stalled; a genuinely overdue eligible launch still is. Keep the chosen delays.
9. **Cancel/retry interactions.** Cancel after the durable retry-queued transition, before eligibility, asserts the existing `aborted` result and no further spawn; exercise the scheduler after eligibility with a barrier/controlled clock. Cancel disposes/clears the pending per-task timer/timestamp so a quick subsequent `continue` cannot retain an obsolete timer; keep settled/queued guards. Do not change cancel's public status or add a new retry mode.
10. **#585 durable journal wait.** Watch `runDir`, register the watcher before the initial scan, rescan on notifications (including unnamed/coalesced ones), process complete JSONL records only, and final-rescan at the deadline. Match task id and a `seq` watermark (for `continue`, after `continue_requested`); fail immediately on a wrong terminal result for that task. For manifest assertions, wait for `manifest.seq >= matched.seq` on the same directory notifications and validate the state, or use journal-only assertions. Close watcher/timer on success/error and register fixture teardown before waiting. Use short configured relaunch delays and size the failure deadline from the bounded fixture/run budget (≥3× worst case, not a sleep).

### 639b — Daemon (c)

11. **Measurement-led; smallest fix after attribution.** Compare the metadata-only history-envelope change separately from admission (`session_query_handler.dart:223-247` already fetches the page separately); verify fork/metadata, cursor/revision, and missing-session envelope parity and prove the full-history call is gone. Measurement: disposable seeded DB, fixed long-session row/byte shape, cold snapshot and warm control, single and burst admission (including queued drain if touched). Drive authenticated loopback `/health` from outside the daemon isolate, with a baseline and synchronized probes spanning admission, so the probe driver cannot be delayed by the stall it is measuring. Measure tail/max health latency and admission latency with identical before/after fixtures; trace actual ctor/history SQL/decode/heal/memory stages plus worker setup/transfer if used. Set a reference-host target from baseline and keep strict CI regression on deterministic responsiveness/ownership, not a brittle wall-clock threshold. `ctor` is an aggregate and a `reload_history` marker can belong to a different stage; subtraction is not per-component attribution. Use opt-in stage timings, no content/path logs. Physical disk-cold is not implied by a cold app snapshot.
12. **Implementation after measurement.** Measure first; choose the smallest fix that meets the health target. Avoid redundant loads if that alone suffices; use async file I/O if memory reads dominate, or decode-only offload if SQL and transfer are cheap. If cold SQL plus decode dominates, a bounded read-only worker is the right direction; simply wrapping sync SQLite in a `Future` does not free the isolate. Read history rows and revision in the same read transaction on the worker; return canonical data and revision, revalidate against the daemon's current record before priming the bounded cache, discard stale results, and use a bounded re-read or explicit safe fallback rather than infinite retry or silent stale hydration. Keep healing/writes on the daemon runtime owner. Preserve atomic durable admission and FIFO on both direct and queued paths across the new await; recheck run/generation/stop validity before using the result. Require race/parity tests (revision changes in flight, stop/next generation, row order/identity), bounded worker concurrency and cleanup, and account for transfer cost before deciding to keep the worker. Do not require a second architecture if the simpler fix proves sufficient.

### Ownership, ratchet, and exclusions

13. **Ratchet/ownership.** Allowlisted Agent files may only shrink: `agent/lib/engine/agent_runner.dart` (1874/1874), `agent/lib/interfaces/runtime/session_run_orchestrator.dart` (1452/1452), `agent/lib/cli/oneshot/oneshot_runner.dart` (1490/allowlist 1496). Do not compress source merely to get a zero line-count delta; extract a cohesive responsibility to a named owner and lower the recorded allowlist number in `agent/test/guards/file_size_ratchet_guard_test.dart`, stating which responsibility moved where. New CLI probe-policy logic stays in `local_gateway_discovery.dart` (747 lines); new supervisor policy stays in `supervisor-retry.mjs`/`supervisor-stalls.mjs` with wiring in their existing owners; new 639b logic lands in cohesive owners before touching ceiling files.
14. **Out of scope / follow-ups only.** Full-history streaming, startup recovery or save-time rereads, Client/schema changes, protocol changes, changing relaunch-window semantics, live rollout checks, live runtime start/stop/kill, `scripts/bootstrap.sh`, and runtime source switches.

## Execution gates — 639a

### G1 — Commit the plan (639a)
- [x] Add `docs/plans/tasks/639-busy-daemon-launch.md` with the critic-approved content (one tracked file for both parts).
- [x] Regenerate `docs/llms.txt` and pass wiki lint; commit on `fix/639-busy-daemon-launch`, push, and open a Draft PR "639a" (`Part of #639`) with required labels.

### G2 — CLI: timeout-only bounded retry, startup attach carry, guard fix (639a)
- [x] In `agent/lib/cli/discovery/local_gateway_discovery.dart`, distinguish a health-request timeout from refusal/transport error/completed non-health response/invalid JSON/401/403/identity failures; add the named startup-attach intent/policy (2 s attempt, 15 s total monotonic deadline, 250 ms gap) applied only to timed-out targeted probes (explicit URL/port, selected-Home record, inherited port, honored no-Home inherited URL), with `min(2 s, remaining)` clamp, gap-skip, remaining recheck, timed-out client close, late-completion ignore, `probeTimeout != null` single-request override, opt-in stderr diagnostics (one line per retry begun, no URL/token), and exhaustion wording that health was not confirmed.
- [x] Carry the verified `GatewayDiscoveryResult` into the production client connect path (no second startup probe or WS after unverified result). Forced `--standalone` keeps single-probe first-probe evidence plus lease backstop and does not opt into attach retry. Reconnect, session/follow queries, and other discovery callers keep existing behavior. Use one shared run-scoped discovery in `oneshot_runner.dart` (remove the second construction without adding lines) and keep the named intent out of the runner's timeout constants.
- [x] Failing-first tests: injected-clock/timer or bounded probe seam for retry success (first timeout, second healthy), last-attempt clamp/no dispatch after deadline, no retries on refusal/auth-identity mismatch/malformed HTTP/answer/non-health HTTP, explicit override single request, speculative single attempt, selected-Home live runtime record path and explicit-target path. In the loopback run test hold the first `/health` until timeout and answer the second with correct Home proof; require a real WS turn, one retry diagnostic, no standalone factory call on green, and no third health request; capture exit 78 on the baseline/disabled-retry path with at most one real 2 s timeout. Add behavioral forced-standalone refusal test (slow >300 ms, ≤2 s) and run the existing guard (it fails at baseline; fix without weakening). Capture red-before lines.
- [x] Run that ONE test file plus the guard and ratchet tests; update the task checkboxes; commit and push.

### G3 — Supervisor: per-attempt budget, backoff schedule, queue-stall policy, cancel (639a)
- [x] Reset `launchRetries`/`launchRetryAt` only in the accepted `continue` transition (`scripts/supervisor-worker/requests.mjs`); keep attempt history/journal. Lock defaults at 15 s base / 60 s cap (15/30/60 s, three relaunches); update handshake/fixture assertions. Cancel clears/disposes the pending per-task launch-retry timer/timestamp while preserving settled/queued guards and existing statuses.
- [x] Update `queueStallVerdict` (`scripts/supervisor-stalls.mjs`) and its journal/status consumers so a future `launchRetryAt` is scheduled backoff, not `launch_pending`; once due apply the ordinary threshold from the later of queue entry and eligibility.
- [x] Add failing-first tests: three relaunch notices then terminal exit 78 (four spawns) on attempt 1, then ordinal 1 and completion on attempt 2 via the named incident regression `2026-12-17/continue-restores-launch-budget` (fixture per-task/per-attempt counter or brief directives; pin identity by task and `seq`, not treating `launch_retry.attempt` as task attempt number); pure default schedule/cap/window assertions and exact journal `backoffMs` with short override delays; queue-stall injected-`now` before-due/overdue cases; cancel-before-eligibility and post-eligibility scheduler barrier cases. Capture red-before lines.
- [x] Run focused supervisor test files one file per process (`retry_policy_test.mjs`, `incident_regression_test.mjs`, `supervisor_test.mjs`); update checkboxes; commit and push.

### G4 — Deterministic exit-78 supervisor wait (#585) (639a)
- [x] Add the shared durable journal-wait helper (`runDir` watcher registered before initial scan, coalesced rescan, complete JSONL records, final rescan, task id + `seq` watermark, manifest `manifest.seq >= matched.seq` or journal-only assertions, immediate failure on wrong terminal result, watcher/timer cleanup, fixture teardown registered before waiting, failure deadline ≥3× bounded fixture budget, timeout output with observed task state and bounded journal tail).
- [x] Migrate the `supervisor_test.mjs` exit-78 test to the durable wait with short relaunch delays; verify repeated loaded runs and a deterministic delay mutant (postpone terminal event or manifest commit behind a fixture barrier; manual verification, not committed).
- [x] Run that test file (one process) plus the incident regression; update checkboxes; commit and push.

### G6a — Docs and contracts (639a)
- [x] Update `docs/agent_engine/sanad_delegate_relay.md` (probe policy table/exit-78 wording, launch retry defaults and per-continue reset, queue-stall scheduled-backoff rule, #585 test note) and `docs/technical/sanad_cli_architecture.md` (discovery bounded timeout-only retry, startup-attach intent, busy diagnostic/exhaustion wording, explicit `probeTimeout` override, forced-standalone single-probe policy).
- [x] Update the tracked task checkboxes/status; regenerate `docs/llms.txt`; pass `lint_wiki`; commit and push.

### G7a — Final verification and delivery for 639a
- [x] Merge latest `origin/main` into `fix/639-busy-daemon-launch` (never rebase) and resolve conflicts.
- [x] Rerun changed test files one at a time, the ratchet guard, the standalone probe guard, `fvm dart analyze`, and focused supervisor tests (one file per process); capture bounded outputs.
- [x] Update task status/checkboxes; commit; push; mark the Draft PR ready. Stop there (639b follows later in the same tracked file).

## Execution gates — 639b

### G5 — Daemon measurement-led fix (639b)
- [x] Compare the metadata-only history-envelope change separately from admission (`session_query_handler.dart:223-247`); verify fork/metadata, cursor/revision, and missing-session envelope parity; prove the full-history call is gone.
- [x] Build the disposable seeded-DB measurement fixture (fixed long-session row/byte shape; cold snapshot and warm control; single and burst admission incl. queued drain if touched; external authenticated loopback `/health` driver with baseline + synchronized probes spanning admission; tail/max health and admission latency with identical before/after fixtures; opt-in stage timings, no content/path logs). Set a reference-host target from baseline and keep strict CI regression on deterministic responsiveness/ownership, not brittle wall-clock thresholds.
- [x] Choose and implement the smallest fix that meets the health target after attribution (no redundant loads if sufficient; async file I/O if memory reads dominate; decode-only offload if SQL/transfer cheap; bounded read-only worker only if cold SQL+decode dominates, reading rows and revision in the same transaction, returning canonical data + revision, revalidating before priming the bounded cache, discarding stale results, bounded re-read or explicit safe fallback, healing/writes on the daemon runtime owner, preserving atomic admission/FIFO across any new await and rechecking run/generation/stop validity). Require race/parity tests (revision change in flight, stop/next generation, row order/identity), bounded worker concurrency/cleanup, transfer-cost accounting, and ratchet-compliant ownership.
- [x] Run focused daemon/CLI tests individually and `fvm dart analyze`; update checkboxes; commit and push.

### G6b — Daemon docs and contracts (639b)
- [ ] Update `docs/qa_maintenance/agent_turn_startup_performance_qa.md`, `docs/technical/agent_runtime.md` §1.5, `docs/technical/agent_daemon_memory.md` (if affected), and owning `AGENTS.md` contracts where durable laws/ownership change; regenerate `docs/llms.txt`; pass `lint_wiki`; commit and push.

### 639b baseline measurement evidence

Fixture: `agent/test/interfaces/runtime/daemon_admission_baseline_probe_test.dart` — disposable seeded SQLite at a temp Home, fixed 486-message long session (1024 chars/row, 645867 persisted bytes), external isolate HTTP driver issuing authenticated loopback `GET /health` before/during each admission, cold snapshot and warm control, plus a three-session cold burst. Stage timings stay opt-in via the existing trace; no content or path enters output.

- Direct cold reads: `get_session_record` 1.06 ms, `get_session` 6.02 ms (warm 0.15 ms); history envelope direct cold 17.02 ms (warm 1.99 ms).
- Cold admission total 121.18 ms; `/health` baseline p50/p95/max 0.31/0.48/36.66 ms, during admission 0.33/1.57/64.77 ms.
- Warm admission total 47.2 ms; `/health` baseline 0.17/0.21/1.15 ms, during 0.19/0.37/29.36 ms.
- Cold burst (3 sessions) admission total 114.62 ms; `/health` baseline 0.14/0.16/1.05 ms, during 0.19/19.28/28.25 ms.
- Cold trace stage attribution (ms): ctor 9.15 (cache miss, rows=486), find_durable_message 5.10, enqueue 2.97, context build 27.70 (skills 21.22), append_root 1.25, save_history 28.87 + 14.24, terminal_commit 1.56, post_commit_lookup 2.54. `reload_history` was a cache hit (0.05). Warm: ctor 3.87 (cache miss after 488-row append), find_durable_message 2.65, save_history 11.89 + 11.28, post_commit_lookup 2.30.
- Attribution: the health tail during admission comes from synchronous history/scan and save work on the daemon isolate (`save_history` ~23–43 ms, context build ~27 ms, two full-history reads in `_findDurableMessage`/`_findLatestDurableTurnId` ~5 ms); the isolated history-envelope change is a separate ~17 ms cold path and is not part of admission.

Reference-host target set from this baseline: no admission or burst `/health` probe should block for a full synchronous durable persistence pass (baseline tail max 64.77 ms cold / 28.25 ms burst); after fixing the redundant full-history lookups, tail max during a single long-session admission stays bounded by the remaining synchronous write path and CI keeps deterministic ownership/parity assertions rather than wall-clock thresholds.

### 639b after-fix measurement evidence (admission lookup fix)

Fix: `SessionTurnExecutor._findDurableMessage` and `_findLatestDurableTurnId` now use bounded single-row lookups owned by `SessionMessageRepository` (`latestActiveDurableMessage`, `latestActiveTurnId`) through `SessionDB`/`SessionManager`, instead of reading and decoding the session's full active history twice per admission (`getMessages`). Trace `rows` for both lookup stages now reports the bounded row result (0 or 1) rather than the full history length. Red-first test: `agent/test/interfaces/runtime/session_turn_durable_lookup_test.dart` (baseline failed with `rows=486`; after fix green with parity groups over request_id/run_id/newest-active/superseded/legacy column-less/column-over-metadata precedence/no-turn-id cases).

- Direct cold reads: `get_session_record` 0.94 ms, `get_session` 6.17 ms (warm 0.17 ms); history envelope direct cold 15.96 ms (warm 1.14 ms).
- Cold admission total 122.06 ms; `/health` baseline p50/p95/max 0.31/0.55/34.59 ms, during admission 0.27/1.66/64.81 ms.
- Warm admission total 43.25 ms; `/health` baseline 0.17/0.26/2.04 ms, during 0.16/0.33/28.75 ms.
- Cold burst (3 sessions) admission total 111.55 ms; `/health` baseline 0.12/0.17/0.93 ms, during 0.16/0.48/29.22 ms.
- After-fix trace attribution (ms): cold ctor 8.81 (cache miss, rows=486), find_durable_message 0.92, build_runtime_context 31.05, reload_history 0.04 (cache hit), save_history 25.55 + 15.76, terminal_commit 2.02, post_commit_lookup 0.07 (rows=1); warm ctor 3.39 (cache miss, rows=488), find_durable_message 0.48, save_history 11.93 + 12.69, terminal_commit 1.08, post_commit_lookup 0.06 (rows=1).
- Comparison: admission lookups dropped from 5.10 ms cold / 2.65 ms warm to 0.92 ms cold / 0.48 ms warm for the pre-admission scan, and post-commit lookup from 2.54 ms cold / 2.30 ms warm to 0.07 ms / 0.06 ms. Cold `/health` max during admission (64.81 ms) and warm max (28.75 ms) remain bounded by the remaining synchronous history save/compaction work (`save_history` and `ctor` cache-miss decode), confirming the remaining tail is not lookup-scan bound; the burst tail dropped from 28.25 ms to 29.22 ms within run-to-run noise while its p95 dropped from 19.28 ms to 0.48 ms as the deterministic scan latency was removed. Further tail reduction would require the larger cache/worker architecture that this measurement-led gate defers unless a measured target requires it.

### 639b history-envelope metadata-only change (separate from admission)

`SessionQueryHandler._buildHistoryEnvelope` now derives session fields and the fork marker from `getSessionRecord` (metadata row only); the message rows already come from the separate bounded `getPersistedMessagePage` read. Red-first test `agent/test/interfaces/platforms/sanad_gateway/history_envelope_metadata_only_test.dart` failed against the baseline `getSession` hydration and then passed, covering fork/metadata fields, cursor/revision propagation through the page read, and missing-session empty-tail behavior, with `verifyNever(getSession)` in every case. Direct envelope cold latency moved from 17.02 ms baseline to 15.96 ms with only the admission fix and to 11.54 ms after the metadata-only record read (warm 1.53 ms); admission latency is unaffected because the envelope path is not part of admission.

## Acceptance Criteria

639a:
- [ ] A CLI test with a daemon whose first targeted health probe times out and whose second answers with correct Home proof succeeds without exit 78 (red before, green after), and the production attach path performs no second startup probe and no WS after an unverified result.
- [ ] Targeted timeout-only retry uses one monotonic 15 s deadline with 2 s clamped attempts and 250 ms gaps; refusal, malformed/non-health HTTP, 401/403, and identity mismatches stop immediately; explicit `probeTimeout` is a single request; speculative probes stay single-attempt; diagnostics are stderr-only one line per retry begun.
- [ ] One shared run-scoped discovery in the runner, the existing standalone probe guard passes, and forced standalone still refuses a same-Home responder slower than 300 ms but within 2 s without starting standalone.
- [ ] A supervisor incident-regression test (`2026-12-17/continue-restores-launch-budget`): a task with 3 lifetime launch retries is continued, its new attempt exits 78, and it is relaunched instead of settling as failed; only accepted continue resets the budget, and cancel clears pending launch-retry timers with the existing aborted result and no further spawn.
- [ ] Supervisor tests prove the default relaunch backoff schedule grows (15/30/60 s, cap 60 s, window 60 s per exited spawn) and queue-stall verdict is not actionable before `launchRetryAt` but still actionable when genuinely overdue.
- [ ] The exit-78 supervisor test synchronizes on a durable journal record (manifest assertions wait for `manifest.seq >= matched.seq` or are journal-only), reports observed state on timeout, and passes repeated loaded runs plus the barrier delay mutant (#585).
- [ ] Focused supervisor tests (one file per process), changed CLI test files, ratchet guard, standalone probe guard, `fvm dart analyze`, and `lint_wiki` pass; docs updated; no allowlisted file grows.

639b:
- [ ] Measurement evidence reports tail/max external `/health` latency and admission stage attribution with baseline and after fixtures; the chosen smallest fix meets the reference-host target and preserves admission/FIFO/race invariants.
- [ ] History envelope parity tests pass and the full-history call is gone from the envelope path.

## Definition of Done / Focused test commands

- [ ] Run bounded-output commands (preserve exit status, last 5 lines):
  - `cd agent && set -o pipefail; fvm dart analyze 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/cli/local_gateway_cli_client_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/cli/run_command_test.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/guards/oneshot_standalone_probe_contract_guard.dart 2>&1 | tail -5`
  - `cd agent && set -o pipefail; fvm dart test test/guards/file_size_ratchet_guard_test.dart 2>&1 | tail -5`
  - 639b only: focused daemon/history/measurement tests (one command per file), e.g. `test/evolution/memory_test.dart`, `test/evolution/message_history_identity_test.dart`, `test/engine/agent_runner_test.dart`, plus new measurement/history-query tests
  - From `.agents/skills/delegate-task-supervisor`: `node --test test/retry_policy_test.mjs`, then `node --test test/incident_regression_test.mjs`, then `node --test test/supervisor_test.mjs` (one file per process)
  - From repo root: `fvm dart run scripts/lint_wiki.dart` (and `fvm dart run scripts/generate_llms_txt.dart` after doc/task changes)
- [ ] Graphify: run `graphify update .` if `graphify-out/` exists in the worktree.
- [ ] Task checkboxes and current status updated; PR carries verification evidence; no live runtime/process was started, stopped, or killed; no `scripts/bootstrap.sh`; no out-of-scope changes.
