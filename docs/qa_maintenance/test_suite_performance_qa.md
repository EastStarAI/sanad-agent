---
title: "Test Suite Performance and Ownership QA"
description: "Package boundaries, deterministic timer/event testing, hotspot thresholds, and subprocess/port integration classification for Agent, Client, and `sanad-dev` suites."
---

# Test Suite Performance and Ownership QA

## Purpose

This matrix prevents fast Agent and Client tests from silently accumulating
production timers, request timeouts, external resources, or tests owned by a
different package.

## Package ownership

| Surface | Owned coverage | Excluded coverage |
|---|---|---|
| Agent | daemon policy, persistence, capabilities, transports, and runtime behavior | Flutter widgets and developer-tool implementation |
| Client | Flutter state, widgets, repositories, and transport projections | Pure-Dart `sanad-dev` implementation |
| `sanad-dev` | CLI parsing, bootstrap, process discovery, ownership, journals, and runtime control | Client widget behavior |
| Shared endpoints | canonical non-secret environment-to-service mapping | Client or CLI orchestration |

The `sanad-dev` package must load, analyze, and run without Flutter dependencies.
Its platform wrappers and historical compatibility entry must both reach the
same package-owned CLI. A worktree smoke verifies help, stopped-runtime status,
and dry-run discovery without starting a runtime or changing source ownership.

## Deterministic timing matrix

- Request-failure tests explicitly fail or replace their fake transport; they do
  not wait for the production request timeout.
- Retry-policy tests bypass production backoff through a deterministic test
  service while dedicated recovery tests retain timer/cancellation coverage.
- Device-code tests inject the poll waiter; production keeps its minimum poll
  interval unchanged.
- Local reconnect tests inject only the delay policy and still observe the real
  `connecting` then `error` lifecycle transition.
- Scheduler tests separate registration from timer delivery. Registration is
  asserted from scheduled state; delivery awaits the exact event rather than a
  padded sleep.
- Asynchronous routing tests yield to the event queue only as required; fixed
  settling sleeps are prohibited.
- Wrapper, subprocess, filesystem-permission, and loopback-port tests remain
  narrow integration coverage. They are not converted into mocks when the OS
  boundary itself is the contract. A loopback harness cannot keep its
  reservation once the probe socket closes, so it binds each attempt on a
  freshly reserved ephemeral port and re-reserves on an address-in-use
  collision (`agent/test/support/ephemeral_loopback_port.dart`); a released
  probe port is never treated as owned, and a fixed port is never acceptable.

## Slow-runner timing contracts

Release-workflow runners (macOS Intel, `windows-2025`) are much slower than a
developer machine, so OS-boundary tests declare explicit budgets instead of
relying on the default 30-second test timeout:

- A guard that must spawn the real CLI entrypoint compiles the Agent once per
  file (`dart compile kernel` into a temporary directory) and runs that artifact
  for every case, so one file pays one compilation instead of one per test.
  Compilation is awaited inside the first case because `setUpAll` inherits the
  default test timeout and cannot declare a generous one; each case declares a
  test timeout above the compile plus invocation budget.
- Waits on a process the test does not own are deadline-based, exit as soon as
  the observable contract appears, and set the surrounding test timeout above
  the deadline. Sampling that boundary on an interval is not a settling sleep
  and never retries the producer: the Windows detached PowerShell replacement
  handshake observes its result file for up to 60 seconds, and the daemon-backed
  readiness case observes `Daemon is running` for up to 120 seconds.
- A larger budget changes no assertion: exceeding a deadline still fails the
  case on its original expectations.

### Native dictation lane additions

`Native dictation` also runs `test/stt/stt_digest_test.dart` and
`test/stt/stt_download_pipeline_test.dart`, because those two files own the
operating-system half of the download path: the digest selects a per-OS SHA-256
(CommonCrypto on macOS, OpenSSL EVP on Linux, BCrypt on Windows) and the write
pipeline opens a second file handle for writeback. Running them on one Linux
shard proves neither.

Measured on macOS arm64 (M-series), warm, `SANAD_STT_REQUIRE_NATIVE=1`, one file
per `dart test` process and then the two together with `--concurrency 1`:

| Invocation | Wall time | Reported case time |
| --- | --- | --- |
| `test/stt/stt_digest_test.dart` | 1.0 s | < 1 s |
| `test/stt/stt_download_pipeline_test.dart` | 2.5–2.6 s | ~1 s |
| both, `--concurrency 1` | 3.6–3.9 s | ~1 s |
| `test/stt/stt_digest_cost_test.dart` | 6.4 s | 3.0 s |
| `test/stt/stt_pipeline_cost_test.dart` | 1.3 s | ~0.3 s |

The digest file lost 0.8–0.9 s when its ratio case moved out: that case hashed
64 MiB three times inside the suite, and the cost gate below does the same work
once, alone.

The wall time is `dart test` bootstrap plus compilation; the correctness cases\nthemselves are about a second. Estimated per lane for the two correctness files,\nusing the measured 2.4–3.0× per-unit factor of `macos-15-intel` against arm64 and\nallowing for JIT/process overhead on Windows:

| Lane | Estimated added wall |
| --- | --- |
| `ubuntu-24.04`, `ubuntu-24.04-arm` | 4–5 s |
| `macos-26` | 4 s (measured) |
| `macos-15-intel` | 9–11 s |
| `windows-2025` | 6–8 s |

About 27–32 seconds of runner time across the five lanes, in exchange for proving
the shipped OS crypto backend and the real write pipeline on every operating
system the Agent is published for.

**Each ratio owns a process.** Two cost gates run beside those suites, and neither
may share a process with anything else: `test/stt/stt_digest_cost_test.dart`
(native SHA-256 against pure Dart, median at 2.5×) and
`test/stt/stt_pipeline_cost_test.dart` (the isolate hop against the same sink
in-process, median at 0.5, so the isolate may cost up to twice the in-process
sink). Both warm both arms, run five alternating paired trials, assert the same
output on every trial, and judge the median. Run beside another suite — or always
in the same order — one arm is charged for the other's contention: the pipeline
ratio measured 2.18× and failed once in four attempts on an idle machine, and the
digest ratio measured 2.14 on `macos-15-intel` while the native backend was
selected and correct. The correctness pair still passes `--concurrency 1`, which
no longer protects an assertion there. A failure in either gate is a real cost
regression, and neither bound is lowered, skipped, or retried to meet a lane.

## Performance regression gates

For a changed hotspot, compare like-for-like warm runs. It passes when median
execution improves by at least 30 percent or falls below 250 milliseconds while
retaining its assertions. Full-suite comparisons distinguish package load and
compilation from case execution. E2E or tests sharing exclusive ports may run
sequentially; ordinary unit and widget suites retain default parallelism.

A regression fails this matrix when a fast test introduces a fixed wait of 100
milliseconds or more without a documented timing contract, relies on an
external network/provider, leaves a process or port active, or moves
package-owned coverage back under another product's test tree.

## Windows Fast-Suite Isolation and Root-Cause Remediation

To ensure the Agent fast suite runs reliably in parallel on Windows without resorting to global `--concurrency=1` or masking legitimate failures, all tests and platform infrastructure must adhere to the following isolation rules:

1. **Mandatory Byte-Range Locks (`OS Error: errno = 33 / 32`):**
   - On Windows, `RandomAccessFile.lock(FileLock.exclusive)` enforces strict mandatory locking. Concurrent calls to `readAsBytesSync()` on locked credential or state files fail with `errno = 33` (`ERROR_LOCK_VIOLATION`). The runtime avoids reading lock file bytes concurrently while holding an exclusive handle, and retries transient lock collisions.
   - Teardown operations deleting temporary directories must guard against transient locks held by pending async file close operations, SQLite checkpointing, or background Windows indexing (`errno = 32`).

2. **Cross-Platform Path Separators & Normalization:**
   - Tests asserting path prefixes, directory listings, or JSON outputs must never hardcode POSIX `/` separators when evaluating filesystem paths on Windows. Use `p.join` or normalize paths before string matching.

3. **Line Ending Elasticity (CRLF vs LF):**
   - String indexing and regular expression matches on source files or release manifests must be CRLF-aware (`\r?\n`), preventing git checkout line-ending transformations from failing index lookups.

4. **Fixture & Mock Completeness:**
   - Interface additions (such as `SessionManager.getSessionRecord`) must be explicitly stubbed on mocks in test suites consuming those interfaces to avoid `MissingStubError` breaking turn orchestration.

5. **Windows Subprocess Startup & Signal Boundaries:**
   - Standalone CLI child processes on Windows experience JIT startup and PowerShell security bootstrap overhead. Fast-pathing bundled skills state via `.sanad-managed.json` eliminates repetitive PowerShell ACL calls.
   - Because Dart on Windows maps `Process.kill` to `TerminateProcess` (yielding `-1`) rather than delivering catchable POSIX `SIGINT`/`SIGTERM` traps, tests asserting POSIX signal exit codes (130/143) must guard real OS signal execution to non-Windows platforms while preserving stream-based signal unit tests on all platforms.

6. **Platform-Neutral Path and Wrapper Parity:**
   - Synthetic CLI test fixtures use platform-neutral path helpers rather than assuming hardcoded POSIX `/` or `/users/...` paths. Runtime identity comparisons use `equivalentPaths`, which performs a filesystem-free lexical check first, honors host case/separator semantics, strips real Windows `\\?\` and `\\?\UNC\` prefixes, rejects distinct roots without probing them, and resolves symlinks only as a fallback.
   - Platform bootstrap wrappers (`sanad-dev` and `sanad-dev.ps1`) maintain parity across package setup, lockfile integrity verification, checkout collision rejection, foreign checkout shim preservation, and content-addressed executable reuse. Windows locked-artifact coverage must hold a real exclusive handle and release it in `finally`; an unlocked stale-file deletion is not equivalent evidence.
   - Wrapper fixtures must not persist test directories into the host user PATH. Tests may suppress the PATH-persistence call only in their copied wrapper while continuing to verify the tracked wrapper contains the real user-scoped installation behavior. Recursive fixture teardown is strict: lock/process leakage fails the test rather than being swallowed.

## Test Suite Speed Baseline (task test-speed-and-pruning)

Reporter timings are elapsed intervals, not CPU accounting: per-file load and
body intervals overlap across shards and inflate under host load. Report per
file `load_ms` (the `loading <path>` pseudo-test elapsed) and visible-case
`body_ms` (sum of non-hidden `testDone` durations) separately, summed by package
and by moved cohort, with file/case counts, max/top cases, invocation counts,
and explicit vs implicit pub counts. Process-tree CPU is measured separately in
matched focused runs when a CPU claim is made; reporter sums are never labelled
CPU. Compile/setup moved out of body, SDK/bootstrap, pub, `gen-l10n` and Chrome
overhead are recorded separately from case work. Baseline and final job/SHA,
SDK/cache state, shard/lane concurrency, and admission/load conditions are
recorded with each result.

Provenance limits (explicitly not claimed): the historical baseline jobs 4 and
7 have no recorded commit SHA, SDK/cache state, shard/lane overlap or
concurrency, admission/load snapshot, or explicit-vs-implicit pub counts in the
available queue JSON artifacts; those fields are not claimed. Focused runs
recorded host OS (macOS arm64), external `TMPDIR`, and one-file-per-process
invocation, but not SDK/cache version, pub/bootstrap/`gen-l10n`/Chrome phase
breakdown, or process-tree CPU; those are not claimed here. D1 pack rows are
single-run sums (no repeated spread) and are move/discovery evidence only, not
claimed speed savings. Focused Agent gates used `fvm dart test --reporter json`;
focused Client packs used `fvm flutter test --reporter json`; baseline jobs used
the queue runner's JSON reporter streams.

Historical reference jobs 4 and 7 are **not interchangeable controls**: job 7
ran under host contention (load average ~6 on 10 cores) and its load sums are
about five times job 4's while body sums stay flat; agent file counts also
differ (456 in job 4 vs 450 in job 7). Both were computed from the queue's JSON
reporter streams `<git-common-dir>/sanad-test-queue/tmp/{job}-{lane}-*.json`.

### Package totals (job 4 / job 7)

| Package | Files (4 / 7) | Shard invocations (4 / 7) | Load sum s (4 / 7) | Body sum s (4 / 7) | Load share (4 / 7) | Cases (4 / 7) | Load median / p90 / max s (4 / 7) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Agent | 456 / 450 | 5 / 5 | 275.7 / 1,245.5 | 439.4 / 515.1 | 38.5 % / 70.7 % | 5,488 / 5,450 | 0.39 / 1.34 / 3.82 · 2.21 / 5.62 / 10.74 |
| Client | 342 / 342 | 4 / 4 | 1,501.8 / 7,626.1 | 204.4 / 202.6 | 88.0 % / 97.4 % | 3,457 / 3,457 | 3.18 / 9.14 / 12.89 · 18.75 / 41.68 / 72.24 |

### Slowest Agent files (job 4 by body)

| File | Load s | Body s | Max case s | Cases | Cause class |
| --- | --- | --- | --- | --- | --- |
| `test/cli/standalone_cli_process_test.dart` | 0.3 | 28.5 | 13.0 | 3 | Real subprocess: compiled-CLI spawns, 1 s timeout, signal cases, 50 ms poll loop |
| `test/cli/cli_home_selection_isolation_test.dart` | 0.7 | 25.0 | 7.2 | 6 | Six compiled-CLI spawns plus default-Home tree snapshot per case |
| `test/guards/installer_runtime_rollback_test.dart` | 1.1 | 17.3 | 2.5 | 14 | Real `scripts/install.sh` spawn plus tar/chmod per case |
| `test/core/setup/installer_transaction_test.dart` | 0.3 | 17.0 | 2.2 | 17 | `sh`/installer spawn per case |
| `test/capabilities/mcp_stdio_environment_test.dart` | 0.8 | 13.3 | 13.3 | 1 | `dart run` compiles the probe inside the single case (C3b) |
| `test/guards/cli_help_contract_test.dart` | 1.2 | 12.6 | 4.7 | 3 | Three spawns after one-time kernel compile |
| `test/evolution/session_db_workspace_test.dart` | 2.1 | 10.3 | 9.3 | 13 | 1,200 sessions + 1,200 messages inserted row-by-row without a transaction (C3a) |
| `test/interfaces/interfaces_test.dart` | 3.5 | 9.2 | 1.5 | 83 | Fixed 100 ms `Future.delayed` waits instead of event predicates (C3c) |
| `test/engine/compaction_replay_aware_tail_test.dart` | 0.8 | 8.7 | 1.3 | 10 | Heavy engine fixture |
| `test/evolution/agent_state_maintenance_test.dart` | 0.8 | 8.4 | 7.2 | 30 | Daemon-backed case compiles/spawns `bin/daemon.dart` and waits for readiness |

Job 7 Agent top body differs under contention: `session_db_workspace_test.dart`
28.0 s body (max case 21.9 s), `agent_state_maintenance_test.dart` 16.0 s,
`schedule_query_handler_test.dart` 10.8 s, `sanad_bridge_test.dart` 10.7 s,
`setup_status_json_test.dart` 9.4 s.

### Slowest Client files (job 4 by body)

| File | Load s | Body s | Max case s | Cases | Cause class |
| --- | --- | --- | --- | --- | --- |
| `test/unit/scripts/flutter_driver_cli_test.dart` | 8.9 | 30.4 | 2.6 | 98 | Real `Timer`/900 ms/1200 ms waits in the fake VM service (C3d) |
| `test/widget/conversation_navigation_back_forward_test.dart` | 4.5 | 8.2 | 1.2 | 20 | 26 `pumpAndSettle` calls in 20 cases |
| `test/widget/brain_activity_view_scroll_test.dart` | 3.0 | 7.1 | 1.1 | 39 | Fixed 500/220/140/139 ms `pump` calls + `pumpAndSettle` |
| `test/widget/brain_activity_inline_edit_test.dart` | 9.2 | 4.8 | 1.1 | 23 | Widget pumps |
| `test/widget/device_workspace_sidebar_structure_test.dart` | 10.6 | 4.3 | 0.7 | 25 | Widget pumps |
| `test/widget/dictation/dictation_composer_row_test.dart` | 8.0 | 4.1 | 0.8 | 13 | Widget pumps |
| `test/widget/conversation_keyboard_inset_test.dart` | 12.5 | 3.8 | 1.0 | 8 | Fixed 320 ms `pump` |
| `test/widget/image_lightbox_test.dart` | 7.0 | 3.8 | 1.4 | 15 | Widget pumps |
| `test/widget/composer_tap_outside_focus_test.dart` | 1.0 | 3.7 | 1.0 | 24 | Heavy `pumpAndSettle` |
| `test/widget/schedules/schedule_editor_sheet_test.dart` | 10.9 | 3.2 | 1.3 | 12 | Widget pumps |

Client compile/load dominates the lane: median per-file load is 3.18 s in job 4
and 18.75 s in job 7 against a median body of 0.17 s; load correlation with file
LOC is 0.01. Job 7's worst loader is `brain_activity_view_scroll_test.dart` at
72.2 s load alone. The one final diagnostic run after the gates is compared
against this baseline under the measurement contract above; per-gate matched
focused before/after runs are recorded there as well.

## Gate Measurements (task test-speed-and-pruning)

All focused runs below are one file per process on macOS arm64 with
`TMPDIR=/Volumes/Storage/development/.tmp-tests`. Agent speed gates and Agent
reruns used `fvm dart test --reporter json`; Client packs and restored Client
sources used `fvm flutter test --reporter json` (both reporters emit Mocha JSON
`testStart`/`testDone`/`done`). Reporter load and body are elapsed intervals,
not CPU; compile/setup remains in `load_ms` and is reported separately from
visible-case `body_ms`. Spread is shown where two runs were recorded; single
runs or unmeasured fields are labeled as such and not claimed. SDK/cache
version, pub/bootstrap/`gen-l10n`/Chrome phase timings, and process-tree CPU
were not recorded for these focused runs and are not claimed.

### G4 — C3a `session_db_workspace_test.dart` seed transaction

Only the fixture inserts at `:636` were wrapped in `BEGIN`/`COMMIT` (commit
before `SessionDB` reopens the file); all 1,200 sessions and 1,200 messages and
the tail-row assertions are unchanged; 13 cases both sides.

| Run | Load ms | Body ms | Max case ms | Cases |
| --- | --- | --- | --- | --- |
| Before 1 | 1,400 | 2,820 | 1,696 | 13 |
| Before 2 | 760 | 2,529 | 1,715 | 13 |
| After 1 | 1,475 | 1,143 | 295 | 13 |
| After 2 | 810 | 922 | 150 | 13 |

Body elapsed fell from 2.53–2.82 s to 0.92–1.14 s; the largest case fell from
1.70–1.72 s to 0.15–0.30 s. The transaction is the savings; compile/load is
unchanged within noise.

### G5 — C3b `mcp_stdio_environment_test.dart` kernel once

Review fix (G20 finding 3): the probe compile was moved back inside the single
case so the original two-minute `Timeout` governs both compilation and
execution (the earlier `setUpAll` placement used the shorter default setup
budget). Cleanup is an `addTearDown` registered before compile, and no timeout
was raised. The case still runs the compiled kernel artifact rather than
`dart run`, preserving one compile per case; same assertions and Windows skip.

| Run | Load ms | Case body ms (compile + run) | Total ms | Cases |
| --- | --- | --- | --- | --- |
| Before 1 (original `dart run`) | 764 | 5,130 | 5,894 | 1 |
| Before 2 (original `dart run`) | 246 | 5,091 | 5,337 | 1 |
| After review fix 1 | 2,068 | 3,985 | 6,053 | 1 |
| After review fix 2 | 426 | 3,839 | 4,265 | 1 |

The after-review runs keep the original two-minute case budget and one compile
per case; body 3.84–3.99 s vs original 5.09–5.13 s in two single runs (elapsed
intervals, spread reported; one file per process).

### G6 — C3c `interfaces_test.dart` event-predicate waits

The C3c implementation replaced fixed 100 ms `Future.delayed` waits in
`agent/test/interfaces/interfaces_test.dart` with the file's `_awaitUntil`
event-predicate helper (bounded 200 × 1 ms); after review fix G20-2, 19 sites
keep event predicates and 2 boundary-less delivery/count sites use their
original 100 ms waits. No test name, assertion, timeout budget, or
ordering/payload check changed; 83 cases both sides. A local
`_captureResponses` helper records the emitted `GatewayResponse`s where tests
assert call counts at predicate sites.

| Run | Load ms | Body ms | Cases |
| --- | --- | --- | --- |
| Before 1 | 3,012 | 5,901 | 83 |
| Before 2 | 810 | 5,621 | 83 |
| After review fix 1 | 6,487 | 4,769 | 83 |
| After review fix 2 | 1,595 | 4,979 | 83 |

Before rows are the original pre-C3c implementation; after rows are the
post-review implementation with the two original waits restored. Max-case
elapsed was not captured for these two runs and is not claimed. Body elapsed
fell from 5.62–5.90 s to 4.77–4.98 s; the higher load in after run 1 is host
compile noise, not a claimed speed change.

Review fix (G20 finding 2): the late-steer terminal check and the
platform-family mirror count/absence check had no test-visible delivery-drain
boundary (`GatewayManager` starts handler futures unawaited and clears delivery
tails without awaiting them), so those two sites were restored to their
original 100 ms waits while the other 19 sites keep event predicates. Same
coverage as before; 83 cases pass.

| Site | Awaited boundary |
| --- | --- |
| Restart checkpoint (`:522`) | `providerStream.hasListener && repo.findActiveWorkItem('restart-owner-session') != null` — owned work item ready with the provider request in flight |
| Route events to AgentRunner (`:615`) | captured responses contain assistant complete `Hello world` — full turn drained before counts/absence |
| Late steer (`:753`) | original 100 ms wait restored by G20-2 (no test-visible delivery-drain boundary) |
| Authoritative user echoes (`:867`) | captured responses contain assistant complete `Done` — turn drained before call counts |
| Persist runtime-rich metadata (`:946`) | captured responses contain assistant complete `Hello` — turn progressed past metadata save |
| Internet disconnection (`:1153`) | captured responses contain assistant complete error response — error terminator |
| Platform-family routing (`:1224`) | original 100 ms wait restored by G20-2 (no test-visible delivery-drain boundary for count/absence check) |
| Recover after error (`:1307`) | captured responses contain assistant complete `Recovered` — second turn drained before both verifies |
| session_created new session (`:1392`) | `session_created` response plus assistant complete `Hello` — creation and turn drained before count |
| create_session requested title (`:1442`) | `session_created` response with the requested title — projector saves before emitting |
| Placeholder title (`:1516`) | `session_created` response for `placeholder-thread` — save precedes emit, pending status asserted |
| Workspace execution root (`:1564`) | `session_created` response for `workspace-thread` — then captured-response assertions |
| Delayed title (`:1752`) | captured responses contain assistant complete `A complete answer.` before completing the title completer |
| Stale title (`:1859`) | captured responses contain assistant complete `Original answer` before completing the stale title completer |
| Restored waiting auto-resume retry (`:5275`) | `work-c2-fail` completed and no suspended event |
| FIFO restored item (`:5720`) | `work-old` completed |
| Blocked retry (`:6110`) | `work-blocked-retry` completed |
| Blocked change provider (`:6318`) | `work-blocked-change` completed |
| Crash running re-queue (`:6569`) | `work-crash-run` completed |
| Crashed shell resume (`:6676`) | `work-crashed-shell` completed before state assertions and `verifyNever(streamMessage)` |
| Controlled restart resume (`:6778`) | `work-controlled-restart` completed before state, verify, and `verifyNever(streamMessage)` |

### G7 — C3d `flutter_driver_cli_test.dart` fake-time boundary — BLOCKED

The gate is reported blocked rather than substituting the helper-only test at
`client/test/unit/scripts/flutter_driver_cli_test.dart:2039` or adding a
production test hook. Evidence:

- The fake VM service is a real loopback HTTP/WebSocket server:
  `_FakeDriverVm.start` binds `HttpServer.bind(InternetAddress.loopbackIPv4, 0)`
  at `client/test/unit/scripts/flutter_driver_cli_test.dart:2748` (second fake
  server at `:3029`) and replies through a real `Timer(Duration(milliseconds:
  delayMs))` at `:2971`; `inspectDelayMs: 1200` drives `:2016`.
- The CLI clock and deadlines are real monotonic `Stopwatch`s and real future
  timeouts, not Zone timers: `waitFor` starts `Stopwatch()` at
  `scripts/flutter_driver_cli/flutter_vm_controller.dart:1570` and reports
  `waited_ms` from `stopwatch.elapsedMilliseconds` (`:1603`), the RPC transport
  uses `completer.future.timeout(rpcTimeout)` (`:288`), and the batch recipe
  wires `rpcTimeout: batchRpcTimeout(...)`
  (`scripts/flutter_driver_cli/cli_runner.dart:830`). `fake_async` virtualizes
  Zone timers and `clock`, not `Stopwatch` or loopback socket I/O.
- The cases under scrutiny assert real elapsed behaviour: `waited >= 900` and
  `waited < 5000` at `flutter_driver_cli_test.dart:2000-2001`, the outer
  `DateTime.now()` elapsed check under 6 s in the same case, and the 1200 ms
  inspect response that must land strictly after the 1 s batch default. Faking
  only the server's `Timer` would make the CLI deadline and transport ordering
  meaningless; preserving the same boundary would require replacing real
  loopback I/O and the production `Stopwatch` timeline (an incompatible rewrite
  or a new production test hook, both forbidden by the gate). The file was left
  unchanged.

### G1 — R1 three empty Client stubs removed

Deleted `client/test/unit/services/device_command_handler_test.dart`,
`client/test/unit/services/local_tool_runtime_service_test.dart`, and
`client/test/unit/services/local_tool_runtime_service_web_fetch_test.dart`.
Each file contained only `() {}` at line 4, with no behavior or assertion to
keep; `fvm flutter analyze` in `client/` was clean after `fvm flutter gen-l10n`.
No live reference remains (only historical plan references under
`docs/plans/done/`).

### G2 — R2 duplicate Ollama resolver tests removed

Deleted two duplicate cases from
`agent/test/engine/adapters/ollama_reviewer_boundary_test.dart:16,34`; keeper
`agent/test/engine/adapters/ollama_image_adapter_test.dart:906,923` carries the
same malformed-capability inputs (`[42]`, `[null]`, `['vision', 42]`, `[' ']`)
and assertions (`isNull`, and `isTrue` for `capabilities: ['tools']` with
`input_modalities: ['text','image']`). The edited file keeps its two sync/stream
cases (2 passed), the keeper passed 20 cases, and `fvm dart analyze` in
`agent/` was clean.

### G3 — D2 legacy runtime-state duplicate removed after break proof

Baseline both files green: `agent/test/evolution/runtime_state_repositories_test.dart`
(+22) and keeper `agent/test/evolution/persisted_runtime_state_repository_test.dart`
(+28). Temporary, uncommitted defect in the shared
`agent/lib/evolution/db/runtime/legacy_runtime_state_migrator.dart:218-230`
(binding `providerInstanceId` instead of `modelId`) made both files fail on the
same assertion: legacy `:467:7` and keeper `:120:7`
(`rewritePendingRoute updates all entries`). The defect was restored green and
the duplicate case at legacy `:447` was deleted; the file now runs 21 cases and
the keeper remains +28.

### G8/D1 — Move-only tiny Client test packs (P1–P9)

Each pack merges its source files into one executable test without changing
test names, assertions, groups, skips, tags, platforms, timeout budgets,
setup/teardown, or fixture behavior. Before discovery was captured per source
file and after discovery from the pack(s)/restored files, with names/counts
equal; packs passed `--test-randomize-ordering-seed 12345` (P5 pack also seed
9821), restored sources passed in their own processes, and `fvm flutter analyze`
in `client/` was clean after each change. Original file paths referenced by
contracts/QA docs were updated where paths moved. Post-review, P2 restored the
Linux workflow selector file and P5 restored its three fixture-hook sources at
original paths (`REVIEW.md` findings 1 and 4); after files/cases below reflect
that final state.

| Pack | Destination(s) | Files before → after | Cases before → after | Runner load ms before → after | Runner body ms before → after |
| --- | --- | --- | --- | --- | --- |
| P1 | `client/test/tool/tool_contract_pack_test.dart` | 5 → 1 | 6 → 6 | 8,565 → 1,533 | 93 → 27 |
| P2 | `client/test/release/release_contract_pack_test.dart` + `client/test/tool/linux_release_compatibility_contract_test.dart` (restored) | 2 → 2 | 4 → 4 | 6,619 → 2,377 | 51 → 39 |
| P3 | `client/test/core/core_shared_pack_test.dart` | 7 → 1 | 19 → 19 | 13,156 → 3,184 | 624 → 361 |
| P4 | `client/test/unit/auth/auth_pack_test.dart` | 2 → 1 | 3 → 3 | 4,304 → 1,740 | 304 → 170 |
| P5 | `client/test/widget/home_platform_pack_test.dart` + restored `sidebar_preferences_test.dart`, `device_preferences_repository_impl_test.dart`, `secure_sanad_home_writer_test.dart` | 6 → 4 | 11 → 11 | 17,665 → 15,200 | 873 → 576 |
| P6 | `client/test/unit/dictation/dictation_pack_test.dart` | 2 → 1 | 6 → 6 | 5,738 → 3,235 | 64 → 48 |
| P7 | `client/test/unit/client_cli/client_cli_pack_test.dart` | 2 → 1 | 5 → 5 | 4,261 → 4,691 | 66 → 44 |
| P8 | `client/test/widget/settings/settings_pack_test.dart` | 3 → 1 | 5 → 5 | 15,422 → 4,060 | 2,751 → 803 |
| P9 | `client/test/unit/models/models_pack_test.dart` | 2 → 1 | 4 → 4 | 7,626 → 1,914 | 36 → 164 |

Totals: 31 → 13 files (9 packs + 4 restored originals), 63 → 63 cases, zero
skips on both sides. Sequential focused runner sums were 83,356 → 37,934 ms
load and 4,862 → 2,232 ms body (88,218 → 40,166 ms total) in single runs per
state (no repeated spread; not claimed as a timing gate). These are sums of
separate focused invocations, not shard wall time: the load variance above (for
example P7 cold load, P9 warm body, C3c after review load) shows load noise,
so this table is discovery/move evidence, not a timing claim.

Deferred D1b (conversation-owned, 11 files, not moved in this branch):
`client/test/unit/utils/skill_composer_runtime_command_test.dart`,
`client/test/widget/turn_replay_confirmation_dialog_test.dart`,
`client/test/unit/bloc/conversation_bloc_imports_test.dart`,
`client/test/widget/session_route_event_tile_test.dart`,
`client/test/unit/presentation/file_reference_link_test.dart`,
`client/test/widget/sidebar_relative_time_test.dart`,
`client/test/widget/stop_tool_result_envelope_test.dart`,
`client/test/widget/context_usage_indicator_test.dart`,
`client/test/unit/conversations/mobile_attachment_picker_test.dart`,
`client/test/unit/mappers/refusal_event_mapping_test.dart`,
`client/test/unit/utils/provider_route_label_test.dart`.

### G18 — C2 `--no-pub` follow-up after 660c — NOT EXECUTED

`scripts/sanad_dev` and the Client test commands in this branch are untouched,
and no CI workflow was changed. C2 (`--no-pub` on Client test commands only,
after 660c lands) remains an explicit follow-up gate.

### G19 — Final verification and remaining causes

- Final analyzers: `fvm dart analyze` in `agent/` — No issues found;
  `fvm flutter analyze` in `client/` — No issues found.
- Graph update: `graphify-out/` is absent in this worktree, so no graph update
  was run.
- Final full-suite diagnostic job: **NOT RUN — pending coordinator**. This
  writer operates in LOCAL MODE and cannot enqueue a queue job; no full suite or
  lane was run. Consequently no package-level saved load/body seconds, final
  load share, or final slowest-file ranking is claimed from 660c's queue
  artifact, and the G0 baseline (jobs 4 and 7) remains the last full-suite
  reference. The focused gate measurements above (C3a–C3c and the D1 cohort)
  are the only measured results; baseline SHA/SDK/cache, shard overlap,
  explicit-vs-implicit pub counts, and separate bootstrap/pub/l10n/Chrome
  timings were not recorded and are marked not claimed.
- Remaining top cause against the historical G0 baseline (not a post-gate
  measurement): the historical job 4 shows Client compile/load dominated that
  lane (1,501.8 s load, 88.0 % load share, median 3.18 s/file). D1 reduced the
  moved cohort from 31 source files to 13 executable files (9 packs + 4
  restored originals), but the post-change full-suite load share was not
  measured and no final share is claimed. Historical job 4 values for the largest focusable
  bodies — Client `test/unit/scripts/flutter_driver_cli_test.dart` (~30.4 s,
  C3d blocked at its loopback/Stopwatch boundary) and Agent real-subprocess
  files `test/cli/standalone_cli_process_test.dart` (~28.5 s) and
  `test/cli/cli_home_selection_isolation_test.dart` (~25.0 s) — are baseline
  references, not final measurements.
