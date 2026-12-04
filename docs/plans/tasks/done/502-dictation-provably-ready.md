---
title: "Task 502 — Provable dictation readiness and observable preparation failures"
issue: "https://github.com/EastStarAI/sanad-agent/issues/502"
status: delivered (draft pull request open)
---

## Goal

A dictation runtime is reported `ready` only when every library its loader needs
is on disk for the running ABI, a missing shim export is the typed
`engine_load_failed`, and a preparation attempt the user started can never end in
the state it began — the Client learns the typed outcome and keeps a working
retry.

## Locked Scope

- `agent/lib/infrastructure/stt/stt_native_platform.dart` owns the per-target
  library set, the log's name and terminal keys, and the new readiness reason;
  `stt_preparation_log.dart` owns the projection of that log (the file grew past
  the size ratchet with the projection inline, so it was split by responsibility
  instead of allowlisted).
- `agent/lib/infrastructure/stt/whispercpp_bindings.dart` owns what "available"
  means and what a failed load reports.
- `agent/lib/infrastructure/stt/dictation_service.dart` owns the readiness
  precedence, the log roots it probes, and the single log line per fact.
- `client/lib/features/dictation/` owns every sentence and the retry/refresh
  behavior; the daemon still ships codes only.
- Out of scope: a durable identity for a *complete but stale* shim (the stamp and
  ABI version of #464). This task never claims a runtime is the newest one; it
  stops claiming a runtime is loadable when it provably is not.

## Locked Decisions

- **"Available" means the whole set.** `requiredLibraries` (already the single
  owner of the per-target list, shared with `tool/ensure_native_stt.dart`) must
  all exist beside a shim that matches the process architecture. A shim without
  its siblings is not a runtime: nothing can load it, so calling it ready only
  moves the failure into the first session.
- **Readiness stays a description of disk state.** A *complete* runtime that the
  loader refuses still reports ready, exactly as
  `docs/technical/local_dictation.md` documents: the next press retries the load
  instead of hiding the button. Recording an install failure there would send the
  user through a download that cannot converge.
- **A missing export is a load failure, not a decode failure.** The four
  `lookupFunction` calls move inside the typed boundary, so
  `sanad_whisper_audio_ctx` missing from a shim reports `engine_load_failed`
  (the code the Client can name) instead of `decode_failed` (a generic start
  failure).
- **The durable log is the attempt's only surviving artifact, so it is read, not
  watched.** `status` projects the newest terminal keys with one bounded tail
  read — no new state file, no watcher, no timer in the daemon. The contract test
  asserts that the daemon reads exactly the keys the tool writes.
- **Only the checkout that ships the tool contributes a log.** A released Agent
  keeps its attempt log in its own runtime root; a source run executes a Dart VM
  from the SDK, so its log lands in `<checkout>/native` instead. The checkout is
  probed only when it actually holds `tool/ensure_native_stt.dart`, and the root
  is injectable so a test never depends on the process-wide working directory.
- **Precedence is fixed:** preparing > packaged install failure > preparation
  failure > missing. Each step answers a different remedy, and the more specific
  cause wins.
- **One reason, one sentence, one retry.** `native_runtime_prepare_failed` keeps
  the existing "Set up now" action, so the retry is never unreachable, and names
  the preparation log instead of a developer command.
- **The sheet refreshes itself while preparing.** A detached attempt has no event
  to push, so the surface that started it polls its own status on a bounded
  cadence and stops when the reason changes or the sheet closes.

## Gates

### G0 — Discovery
- [x] Confirm both reported symptoms against v1.0.27 and `main`, and record that
  no dictation change landed after the release (issue #502).
- [x] Establish which layer owns each fact: library set (`stt_native_platform`),
  load typing (`whispercpp_bindings`), readiness precedence (`dictation_service`),
  copy and retry (Client).

### G1 — Agent
- [x] Require the complete library set for `isAvailable`, and name the missing
  files once in the log.
- [x] Wrap the export lookups so a missing symbol is `engine_load_failed`.
- [x] Project the preparation log's newest terminal keys into
  `native_runtime_prepare_failed`, with a once-per-fact log line.

### G2 — Client
- [x] Add the two sentences (en + ar) and map the new reason and code.
- [x] Keep the retry reachable for the new reason and bound the refresh while an
  attempt runs.

### G3 — Verification and delivery
- [x] Focused agent tests: complete set, typed export failure, outcome parsing.
- [x] Client widget tests: new reason sentence + retry, typed load sentence.
- [x] Analyzers clean in `agent/`, `client/`; owning docs updated.
- [x] Local end-to-end proof on the reporting host.
- [x] Draft pull request with the mandatory labels.

## Acceptance Criteria

- [x] Given a runtime directory holding only the shim, when readiness is asked,
  then it reports `native_runtime_missing` and the log names the missing
  libraries — never `ready`.
- [x] Given a shim that lacks a required export, when a session starts, then the
  channel receives `dictation_error.code == engine_load_failed` and the Client
  shows its own sentence.
- [x] Given a durable preparation log whose last attempt failed, when status is
  asked, then readiness reports `native_runtime_prepare_failed` and the sheet
  offers the retry with the failure sentence.
- [x] Given the same log whose last attempt recorded `ready`, then readiness falls
  back to the disk fact (`native_runtime_missing`) instead of the failure.
- [x] Given an in-flight attempt, then `native_runtime_preparing` still wins over
  any recorded outcome.
- [x] Automated coverage proves each case on the owning boundary.

## Definition of Done

- [x] `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/` clean.
- [x] Focused `dart test` / `flutter test` runs covering the changed behavior.
- [x] `docs/technical/local_dictation.md` and
  `docs/technical/dictation_transport_protocol.md` state the new reason, the
  complete-set rule, and the log projection.
- [x] `agent/AGENTS.md` carries the new invariants.
- [x] Plan file moved to `docs/plans/tasks/done/` in the delivering commit.
- [ ] Independent review and merge (authorization boundary; not claimed here).

## Verification Evidence

Every agent suite below was run on its own file. Suites that change the
process-wide `Directory.current` already conflict when several run in one
process: the same multi-file run fails, differently each time, on unmodified
`main` (observed twice during this task), so the per-file run is the
deterministic boundary.

| Command | Result |
|---|---|
| `fvm dart analyze` in `agent/` | `No issues found!` |
| `fvm dart test test/stt/dictation_service_test.dart` | 18 passed, 1 skipped |
| `fvm dart test test/stt/native_runtime_readiness_test.dart` | 17 passed |
| `fvm dart test test/stt/stt_native_platform_test.dart` | 36 passed |
| `fvm dart test test/stt/stt_preparation_log_test.dart` | 7 passed |
| `fvm dart test test/stt/whispercpp_bindings_test.dart` | 3 passed |
| `fvm dart test test/stt/dictation_model_readiness_test.dart` | 9 passed |
| `fvm dart test test/stt/engine_availability_test.dart` | 11 passed |
| `fvm dart test test/tool/native_runtime_package_contract_test.dart` | 19 passed |
| `fvm flutter analyze` in `client/` | `No issues found!` |
| `fvm flutter test test/widget/dictation_model_sheet_test.dart test/widget/dictation/dictation_mic_button_test.dart` | 34 passed |
| Live, this host: `DictationService` constructed as `di.dart` does, `agent/` as cwd, after a real failed attempt | `reason=native_runtime_prepare_failed`, `outcome(stage=acquire, result=failed, failure=prerequisite_missing)` |
| Same probe on unmodified `main` | `reason=native_runtime_missing` — the silent state the report described |

## Follow-ups

- #464 owns the durable identity that would refuse a *complete but stale* shim
  before it is used. This change only makes the refusal that already happens
  legible and points the retry at it.
- The shared-process test harness defect above is pre-existing (recorded in task
  438's follow-ups) and is not introduced or widened here beyond the explicit
  `checkoutRoot` injection.
