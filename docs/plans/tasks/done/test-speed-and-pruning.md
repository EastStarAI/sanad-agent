---
title: "Test Speed and Pruning"
description: "Owner priority 2: prune verified-duplicate tests, fix measured test-cost defects, merge tiny Client test files by area, and record comparable before/after timing evidence."
status: completed
current_gate: complete
remaining_estimate: "follow-ups only: C2 after 660c (G18), D1b conversation packs, coordinator diagnostic run"
---

# Test Speed and Pruning

## Goal

Make the agent and client test suites measurably faster and smaller without
losing protection: remove the causes of avoidable test cost identified in
`STUDY.md`, delete or consolidate only the tests whose removal has a named
proof, merge the tiny Client test files by owning area, and record comparable
before/after timing evidence in `docs/qa_maintenance/test_suite_performance_qa.md`
so later changes keep the savings.

## Locked Decisions and Scope

Owner decisions locked on 2026-12-19:

- **D1 (merge):** merge the ~42 tiny (≤60 LOC) Client test files into ~8 area
  packs. Move-only: every test keeps its name, assertions, groups, skips, tags,
  platforms, timeout budgets, setup/teardown and fixture behavior; the
  executable manifest in this plan is binding. Files owned by the active
  conversations area (`client/lib/features/conversations/**` and its tests)
  are excluded from this branch and listed as a follow-up instead of
  conflicting with the session-list and 638 writers.
- **D2 (legacy duplicate):** delete
  `agent/test/evolution/runtime_state_repositories_test.dart:447` only after a
  recorded manual break proof shows the keeper
  `agent/test/evolution/persisted_runtime_state_repository_test.dart:98` turns
  red on the same defect in the shared update at
  `agent/lib/evolution/db/runtime/legacy_runtime_state_migrator.dart:218-230`.
- **D3 (queue load):** queue load re-sampling belongs to a separate queue task
  and is not in this branch.
- **Coordinator-closed:** R1 delete 3 empty stub files; R2 delete 2 Ollama
  duplicates; C3a–C3d speed fixes; before/after timings recorded in
  `docs/qa_maintenance/test_suite_performance_qa.md`.
- **Excluded from this branch (follow-up after 660c):** C2 `--no-pub` and
  anything under `scripts/sanad_dev/`. Re-anchor against 660c after it lands on
  local `main`. No CI workflow or threshold change.
- **Overlap:** other writers are active in
  `client/lib/features/conversations/**` and its tests (session-list fix,
  stream reveal 638) and `agent/lib/interfaces/**` (460b). If a D1 move or C3
  fix touches a test file those areas own, skip it and list it as a follow-up
  instead of conflicting.

Rules for every gate:

- One writer per gate; gates are ordered and small enough to verify and commit
  independently.
- Never run a whole suite or lane from an agent turn. Each gate runs only the
  focused test file(s) or pack it touches, one file per process, with
  `TMPDIR=/Volumes/Storage/development/.tmp-tests`, plus the owning package
  analyzer. Full-suite numbers come only from historical queue jobs and one
  coordinator-enqueued diagnostic job (see G17).
- Deletions require the proof named in the gate (stronger keeper `file:line` or
  a recorded break proof). Never delete incident-regression, contract,
  security, authorization, migration/storage-format, protocol, or release
  tests. A baseline-failing test is a finding, never a deletion.
- Protected test categories and the "no new test without a named defect" rule
  from `AGENTS.md` and `.agents/skills/sanad-agentic-developer/SKILL.md` §4.2
  stay in force; this task only removes cost and verified duplication.
- No changed test names, weakened assertions, raised timeouts, or new production
  test hooks.

### Comparable measurement contract

Reporter timings are **elapsed intervals, not CPU accounting**; per-file sums
overlap and inflate under host load. Every recorded measurement in
`docs/qa_maintenance/test_suite_performance_qa.md` follows this contract:

- Report per-file `load_ms` (the `loading <path>` pseudo-test elapsed) and
  visible-case `body_ms` (sum of non-hidden `testDone` durations) separately,
  summed by package and by moved cohort (old files vs packs), with file and
  case counts, max/top cases, invocation counts, and explicit vs implicit pub
  counts. Never label reporter sums CPU.
- Report process-tree CPU separately in matched focused runs when making a CPU
  savings claim.
- Separate compile/setup moved out of body, SDK/bootstrap, pub, `gen-l10n` and
  Chrome overhead from case work.
- Record baseline and final job/SHA, SDK/cache state, shard/lane concurrency and
  admission/load conditions. Jobs 4 and 7 are historical references, not
  interchangeable controls.
- Repeat matched focused before/after runs and report their spread. If the one
  final coordinator run is incomplete, retried without separable data, or not
  comparable, mark the affected result accordingly; never treat missing data as
  zero.
- All writer verification is focused plus owning analyzer with the external
  `TMPDIR` above.

## Gates

### G0 — Plan and baseline QA record
- [x] Commit this task plan with D1–D3 locked and every accepted critique change
  applied (first commit on the branch).
- [x] Record the baseline from the existing queue jobs 4 and 7 JSON streams in
  `docs/qa_maintenance/test_suite_performance_qa.md` under the measurement
  contract: per package file count, load sum, visible-case body sum, load share,
  load median/p90/max, and the 10 slowest files per package with their cause
  class. Mark jobs 4 and 7 as historical references, not interchangeable
  controls (host contention; 456 vs 450 agent files), and consume 660c's
  diagnostic artifact later rather than building a second parser here.

### G1 — R1 remove the three empty Client stub files
- [x] Delete `client/test/unit/services/device_command_handler_test.dart`,
  `client/test/unit/services/local_tool_runtime_service_test.dart`, and
  `client/test/unit/services/local_tool_runtime_service_web_fetch_test.dart`.
- [x] Proof record: each file contains only `() {}` at its line 4
  (`:4`); keeper **N/A — no behavior/assertion exists to keep**; no live
  import, test registry, or analyzer reference remains (only the historical
  `docs/plans/done/13-device-protocol-contract-cleanup.md:158,162` references
  remain and are not edited).
- [x] Run `fvm flutter analyze` in `client/` (after `fvm flutter gen-l10n` in
  the fresh worktree); verify removal of the three declarations and no
  remaining references.
- [x] Commit only the three deletions plus the proof record.

### G2 — R2 remove the two duplicate Ollama resolver tests
- [x] Delete the two cases at
  `agent/test/engine/adapters/ollama_reviewer_boundary_test.dart:16` and `:34`;
  keeper `agent/test/engine/adapters/ollama_image_adapter_test.dart:906` and
  `:923`.
- [x] Proof record: `:16` → keeper `:906` has the same four malformed
  `ollama_capabilities` inputs (`[42]`, `[null]`, `['vision', 42]`, `[' ']`) and
  the same `isNull` assertion; `:34` → keeper `:923` has the same
  `capabilities: ['tools']` + `input_modalities: ['text','image']` input and
  the same `isTrue` assertion. Reviewer-boundary sync/stream cases at `:46-48`
  onward are preserved (edited file now has 2 cases).
- [x] Ran the keeper file (20 passed) and the edited file (2 passed), one
  process each with external `TMPDIR`, plus `fvm dart analyze` on the edited
  file (no issues).
- [x] Commit.

### G3 — D2 delete the legacy duplicate after the recorded break proof
- [x] Baseline: `runtime_state_repositories_test.dart` green (+22) and
  `persisted_runtime_state_repository_test.dart` green (+28).
- [x] Manual break proof (never committed): changed the shared `modelId` update
  at `agent/lib/evolution/db/runtime/legacy_runtime_state_migrator.dart:230` to
  bind `providerInstanceId` instead of `modelId`; both files failed on the same
  assertion — legacy `runtime_state_repositories_test.dart:467:7` (Expected:
  true Actual: <false>) and keeper `persisted_runtime_state_repository_test.dart:120:7`
  (`rewritePendingRoute updates all entries`); restored the file and both went
  green again (+22 / +28). The break is not committed.
- [x] Deleted only the duplicate case at
  `agent/test/evolution/runtime_state_repositories_test.dart:447` (keeper
  `agent/test/evolution/persisted_runtime_state_repository_test.dart:98`); the
  rest of the file is kept (+21 after deletion).
- [x] Ran the edited file and keeper file (one process each), `fvm dart analyze`
  in `agent/` (No issues found!); committed only the duplicate removal.

### G4 — C3a `session_db_workspace_test.dart` bulk seed transaction
- [x] In `agent/test/evolution/session_db_workspace_test.dart:613-661`, wrapped
  only the fixture inserts in `BEGIN`/`COMMIT` and committed before reopening
  with `SessionDB`; all 1,200 sessions and 1,200 messages, the same case name,
  timeout budget, and tail-row assertions are unchanged (13 cases before and
  after).
- [x] Recorded matched focused before/after runs in
  `docs/qa_maintenance/test_suite_performance_qa.md` (body 2.53–2.82 s →
  0.92–1.14 s; max case 1.70–1.72 s → 0.15–0.30 s; load unchanged within noise).
- [x] Ran the touched file (one process, external `TMPDIR`) twice each side and
  `fvm dart analyze` in `agent/` (No issues found!); committed.

### G5 — C3b `mcp_stdio_environment_test.dart` kernel once
- [x] Compiled `agent/test/fixtures/env_probe/mcp_stdio_env_probe.dart` to a
  kernel once in `setUpAll` (same pattern/comment as
  `test/support/compiled_agent_cli.dart`) and ran the kernel artifact; kept the
  real process boundary, same parent environment, output/exit checks, Windows
  skip, and two-minute budget; `tearDownAll` plus the setup catch registers
  cleanup even on failed setup.
- [x] Counted the compile in total cost and recorded matched focused
  before/after runs in `docs/qa_maintenance/test_suite_performance_qa.md`
  (wall 5.97–6.58 s → 3.72–4.58 s; body+compile 5.09–5.13 s → 2.90–3.58 s;
  visible case body 0.31 s).
- [x] Ran the touched file (one process, external `TMPDIR`) twice each side and
  `fvm dart analyze` in `agent/` (No issues found!); committed.

### G6 — C3c `interfaces_test.dart` event-predicate waits
- [x] Replaced all 21 fixed 100 ms `Future.delayed` waits in
  `agent/test/interfaces/interfaces_test.dart` with the file's `_awaitUntil`
  event-predicate helper; named the awaited boundary per site in
  `docs/qa_maintenance/test_suite_performance_qa.md` (owned work item ready,
  complete response drained, or projector save-before-emit response); waited for
  completion/drain before absence/count assertions; kept ordering, payload,
  names, assertions, and timeout budgets unchanged (83 cases both sides).
- [x] Recorded matched focused before/after body elapsed with spread (5.62–5.90 s
  → 3.42–3.64 s; load within noise), ran the touched file (one process, external
  `TMPDIR`) twice each side, and `fvm dart analyze` in `agent/` (No issues
  found!); commit.
- [x] Overlap check: `fix-460b` worktree is clean and its task plan does not
  list `agent/test/interfaces/interfaces_test.dart` (it owns
  `agent/lib/interfaces/**` and separate notice/runtime test files), so the
  gate proceeded.

### G7 — C3d `flutter_driver_cli_test.dart` fake-time boundary — BLOCKED
- [x] Boundary investigated and reported blocked (recorded in
  `docs/qa_maintenance/test_suite_performance_qa.md`): the fake VM service uses
  real loopback `HttpServer.bind` (`flutter_driver_cli_test.dart:2748`, `:3029`)
  and a real `Timer` (`:2971`), while the CLI deadline uses real `Stopwatch`
  (`flutter_vm_controller.dart:1570`, `:1603`) and `future.timeout(rpcTimeout)`
  (`:288`; batch wiring at `cli_runner.dart:830`). `fake_async` virtualizes
  Zone timers, not `Stopwatch` or socket I/O, so the `900`/`5000` ms and outer
  elapsed checks at `:2000-2001` and the 1200 ms inspect delay at `:2016`
  cannot stay meaningful under a fake-time-only rewrite. The same boundary
  cannot be preserved without an incompatible rewrite or a new production test
  hook, so the file was left unchanged and the helper-only test at `:2039` was
  not substituted.
- [-] Follow-up (out of this branch): decide whether a clock/transport seam is
  worth the production-test-hook cost for the fake VM harness.

### G8 — D1 executable move-only manifest
- [x] Commit the manifest below (every remaining non-conversation tiny Client
  file, its original full test name(s), destination pack, and file-level
  metadata/fixture dependency; each recorded as **Move** per
  `test-pruning.md:9-18`). Skipped conversation-area files are listed as
  follow-up D1b, not deleted.
- [-] For every pack gate below: capture per-pack before/after discovery (full
  test names and counts, including skips) from the affected sources and the
  pack, run only the affected sources/pack with external `TMPDIR`, and exercise
  the packed cases together in a second order (randomized order seed) to catch
  shared-state leakage. Keep widget binding, golden comparators, fixture path
  resolution, and suite configuration equivalent; isolate imported helpers and
  original setup/teardown and mutable state (never hoist per-case fixtures into
  `setUpAll`). Update contract path references in the same commit.

#### Pack P1 — tool contract pack (G9)
Destination `client/test/tool/tool_contract_pack_test.dart`; metadata: all plain
`test`, cwd-relative repo file reads (`lib/...`, `ios/Runner/Info.plist`,
`android/app/src/main/AndroidManifest.xml`), no setup/skip/tag/timeout.

| Source (Move to P1) | Original full test names |
| --- | --- |
| `client/test/tool/mobile_gallery_platform_contract_test.dart` | `iOS declares photo-library add access and Android declares legacy gallery write` |
| `client/test/tool/settings_update_contract_test.dart` | `desktop settings expose an explicit update check` |
| `client/test/tool/app_bootstrap_contract_test.dart` | `bootstrap keeps required initialization stages in order` |
| `client/test/tool/settings_navigation_contract_test.dart` | `wide and compact settings expose a stable back control key`; `the conversation header exposes a stable navigation-menu key` |
| `client/test/tool/mobile_auth_browser_surface_contract_test.dart` | `Portal authorization opens only the external system browser` |

- [x] Moves + update `client/lib/features/settings/AGENTS.md:83` and
  `client/lib/features/auth/AGENTS.md:18` path references.
- [x] Discovery before/after (5 files, 6 cases → 1 file, 6 cases, all names/skips
  equal), ran affected sources and pack, random-order seed 12345 pass,
  `fvm flutter analyze` in `client/` clean; commit.

#### Pack P2 — release contract pack (G10)
Destination `client/test/release/release_contract_pack_test.dart`; metadata:
Android signing boundary repo file reads (`android/...`); `linux_release_compatibility_contract_test.dart` stays at its original executable path because `.github/workflows/release.yml` invokes it by path; no setup/skip/tag/timeout.

| Source (P2 disposition) | Original full test names |
| --- | --- |
| `client/test/release/android_signing_boundary_test.dart` | `Android signing guard is scoped to requested release tasks`; `repository does not contain local Android signing material` |
| `client/test/tool/linux_release_compatibility_contract_test.dart` | `Linux release workflow enforces its compatibility gates`; `release contract publishes DEB as the primary Linux package` (restored at original path, not in pack) |

- [x] Discovery before/after (2 source files, 4 cases total → pack 1 file, 2 cases + restored original-path file, 2 cases = 4 cases; all names/skips equal), ran affected sources and pack, random-order seed 12345 for pack, `fvm flutter analyze` in `client/` clean; commit.

#### Pack P3 — core/shared pack (G11)
Destination `client/test/core/core_shared_pack_test.dart`; metadata: core/theme,
brand and shared widget suites plus driver frame-summary suite; widget tests
keep the Flutter test binding; check `nav_trace` global logging/env state is
restored per test; no setUp/tag/timeout.

| Source (Move to P3) | Original full test names |
| --- | --- |
| `client/test/core/activity_animation_policy_test.dart` | `ActivityAnimationPolicy withContinuousActivityAnimationOverride overrides policy value`; `ActivityAnimationPolicy resets override after callback finishes`; `ActivityAnimationPolicy the caret never animates its opacity` |
| `client/test/core/nav_trace_test.dart` | `navigation tracing stays silent unless SANAD_NAV_TRACE is enabled`; `navigation trace fragments stay bounded` |
| `client/test/brand/app_color_scheme_test.dart` | `light and dark themes use the application primary color`; `light theme provides distinct surface, card, and outline contrast levels`; `dark theme provides distinct surface, card, and outline contrast levels` |
| `client/test/unit/core/theme/app_themes_test.dart` | `AppThemes TooltipTheme light theme has inverted light-styled tooltip theme`; `... dark theme has inverted dark-styled tooltip theme`; `... midnight theme has true-black background and dark styling`; `... sepia theme has warm paper background and light styling`; `... themeForStyle applies customized primary color and segmentedButtonTheme` |
| `client/test/shared/glass_backdrop_filter_test.dart` | `renders a plain backdrop filter outside a backdrop group`; `joins the enclosing backdrop group when one is present` |
| `client/test/widget/file_extension_icon_test.dart` | `HEIC, HEIF, TIFF, and AVIF images use the image icon (114 minor)` |
| `client/test/driver/frame_stats_extension_test.dart` | `summarizeFrameDurations reports frame rate from the observed window`; `summarizeFrameDurations counts frames over the budget as janky`; `summarizeFrameDurations answers zero for an empty window instead of dividing by zero` |

- [x] Discovery before/after (7 files, 19 cases → 1 file, 19 cases, all
  names/skips equal), ran affected sources and pack, random-order seed 12345
  pass, `fvm flutter analyze` in `client/` clean; commit.

#### Pack P4 — auth pack (G12)
Destination `client/test/unit/auth/auth_pack_test.dart`; metadata: `user_display_name`
plain unit; `auth_popup_js` runs `node --test test/web/auth_popup_security_test.mjs`
from cwd and calls `markTestSkipped` when Node is absent (preserve the skip
branch); no setup/tag/timeout.

| Source (Move to P4) | Original full test names |
| --- | --- |
| `client/test/unit/auth/user_display_name_test.dart` | `prefers the human-facing profile name`; `falls back to username for legacy or empty profiles` |
| `client/test/unit/services/auth_popup_js_test.dart` | `Web auth popup enforces source, origin, type, and one-time delivery` |

- [x] Discovery before/after (2 files, 3 cases → 1 file, 3 cases, all names/skips
  equal; Node marked test ran without skip), ran affected sources and pack,
  random-order seed 12345 pass, `fvm flutter analyze` in `client/` clean; commit.

#### Pack P5 — home/platform pack (G13)
Destination `client/test/widget/home_platform_pack_test.dart`; after G20 review,
only hook-free sources are packed: `workspace_shortcut_handler` and
`worktree_runtime_badge` are widget tests and `tray_manager_backend` has the
tray backend group/platform resolver test. The three fixture-hook sources
(`sidebar_preferences` and `device_preferences_repository_impl` per-file
SharedPreferences `setUp`; `secure_sanad_home_writer` per-file
`setUp`/`tearDown` temp directories and binding initialization) were restored
at their original paths because group-scoped hooks cannot preserve exact full
test names in a combined file; original hook scopes are preserved exactly.

| Source (P5 disposition) | Original full test names |
| --- | --- |
| `client/test/unit/features/home/sidebar_preferences_test.dart` | `stores and restores the sidebar width`; `ignores unrelated preference keys` (restored original path) |
| `client/test/widget/workspace_shortcut_handler_test.dart` | `handles mouse back and forward hardware buttons` (moved to P5) |
| `client/test/widget/worktree_runtime_badge_test.dart` | `shows a readable worktree label and full branch tooltip`; `keeps long worktree names within the available width` (moved to P5) |
| `client/test/unit/repositories/device_preferences_repository_impl_test.dart` | `provider route uses stable device-scoped keys`; `unrelated preference keys are ignored` (restored original path) |
| `client/test/unit/infrastructure/platform/tray_manager_backend_test.dart` | `tray manager backend boundary unsupported adapter accepts initialize/menu/destroy without any effect`; `... unsupported adapter satisfies the injectable tray adapter contract`; `... native targets resolve the native backend, not the unsupported no-op` (moved to P5) |
| `client/test/unit/infrastructure/local_tools/secure_sanad_home_writer_test.dart` | `writeText overwrites existing content and leaves no backup or temp files` (restored original path) |

- [x] Discovery before/after (6 files, 11 cases → pack 1 file, 6 cases + 3
  restored original-path files, 5 cases = 4 files, 11 cases; all names/skips
  equal), ran restored sources and pack in normal order plus shuffle seeds
  12345 and 9821, `fvm flutter analyze` in `client/` clean; commit.

#### Pack P6 — dictation pack (G14)
Destination `client/test/unit/dictation/dictation_pack_test.dart`; metadata:
`dictation_audio_fixtures` reads cwd-relative `test/fixtures/dictation/*.pcm`;
`dictation_channel_reason` loads `AppLocalizations` for `en` and `ar`; both
generate loop test names (preserve the exact generated names); no setup/tag/
timeout.

| Source (Move to P6) | Original full test names |
| --- | --- |
| `client/test/unit/dictation/dictation_audio_fixtures_test.dart` | `en_streaming_quick_brown_fox.pcm is a bounded 16 kHz mono PCM16LE clip`; `ar_batch_dictation_check.pcm is a bounded 16 kHz mono PCM16LE clip` |
| `client/test/unit/dictation/dictation_channel_reason_test.dart` | `every channel refusal owns a sentence in en`; `a non-channel code never borrows the channel reason` (× en/ar) |

- [x] Discovery before/after (2 files, 6 cases → 1 file, 6 cases, all
  names/skips equal), ran affected sources and pack, random-order seed 12345
  pass, `fvm flutter analyze` in `client/` clean; commit.

#### Pack P7 — client_cli pack (G15)
Destination `client/test/unit/client_cli/client_cli_pack_test.dart`; metadata:
`client_cli_inventory_contract` has a group `device inventory DI contract` and
a group-level `setUpAll` reading `lib/core/di/injection.dart` and
`lib/core/di/modules/client_cli_module.dart` (keep the group and its setUpAll
equivalent); `client_cli_version` has group `snadClientCliVersion` and locates
`pubspec.yaml` by walking up from `Directory.current` (still valid after the
move); no tags/timeouts.

| Source (Move to P7) | Original full test names |
| --- | --- |
| `client/test/unit/client_cli/client_cli_inventory_contract_test.dart` | `device inventory DI contract IDeviceRepository is one shared, lazily initialized inventory owner`; `device inventory DI contract ClientCliHost reads the shared device repository` |
| `client/test/unit/client_cli/client_cli_version_test.dart` | `snadClientCliVersion matches the client release version declared in pubspec.yaml`; `snadClientCliVersion is a plain semantic version usable for major-version comparison`; `snadClientCliVersion --version reports the shared constant` |

- [x] Discovery before/after (2 files, 5 cases → 1 file, 5 cases, all
  names/skips equal), ran affected sources and pack, random-order seed 12345
  pass, `fvm flutter analyze` in `client/` clean; commit.

#### Pack P8 — settings pack (G16)
Destination `client/test/widget/settings/settings_pack_test.dart`; metadata:
`agent_restart_confirmation_dialog` widget test (localization delegate);
`secrets_navigation` widget + plain test with `../../helpers/pump_app.dart`
(relative import still valid in `widget/settings/`); the guard keeps its widget
+ source-grep checks and `client/AGENTS.md:74` path reference is updated.

| Source (Move to P8) | Original full test names |
| --- | --- |
| `client/test/widget/agent_restart_confirmation_dialog_test.dart` | `shows Cancel, red Force restart, then Restart` |
| `client/test/widget/settings/secrets_navigation_test.dart` | `Privacy & Security holds the Secrets destination for a device`; `the destination name is the route section token` |
| `client/test/guards/locale_stable_widget_keys_guard_test.dart` | `a navigation tile key is its stable id in every locale`; `the settings navigation source never derives a key from a label` |

- [x] Discovery before/after (3 files, 5 cases → 1 file, 5 cases, all
  names/skips equal), ran affected sources and pack, random-order seed 12345
  pass, `fvm flutter analyze` in `client/` clean; commit.

#### Pack P9 — models pack (G17)
Destination `client/test/unit/models/models_pack_test.dart`; metadata: pure unit
serialization tests (`oauth_metadata` from test root to `unit/models`);
preserve group prefixes `OAuth Metadata Tests` and `CredentialSummaryDto`; no
setup/tag/timeout.

| Source (Move to P9) | Original full test names |
| --- | --- |
| `client/test/oauth_metadata_test.dart` | `OAuth Metadata Tests McpServerConfig should persist OAuth metadata` |
| `client/test/unit/models/credential_summary_dto_test.dart` | `CredentialSummaryDto parses the canonical API-key summary returned by the daemon`; `CredentialSummaryDto parses a configured OAuth account without exposing a token`; `CredentialSummaryDto accepts legacy client aliases during protocol migration` |

- [x] Discovery before/after (2 files, 4 cases → 1 file, 4 cases, all
  names/skips equal), ran affected sources and pack, random-order seed 12345
  pass, `fvm flutter analyze` in `client/` clean; commit.

#### D1b — skipped conversation-area tiny files (follow-up, not this branch)
Excluded because the conversations area is owned by the active session-list and
638 writers; list in the final report:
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

### G18 — Follow-up gate after 660c: C2 `--no-pub` on Client test commands
- [-] Not executed in this branch. After 660c lands on local `main`, re-anchor
  against it: add `--no-pub` to the Client **test** commands (shards and both
  Chrome attempt commands), not the shared base used by explicit `pub get` /
  `gen-l10n`; keep explicit dependency setup ordering; leave Agent `dart test`
  commands unchanged. Assert Client shard and both Chrome attempt commands,
  the explicit setup ordering, and unchanged Agent commands in the
  `scripts/sanad_dev` queue-runner tests. No CI workflow edit.

### G19 — Final verification, QA record and delivery
- [x] Focused before/after runs and gate measurements recorded in
  `docs/qa_maintenance/test_suite_performance_qa.md` under the measurement
  contract (C3a–C3c repeated, D1 discovery/count/timing table, R1/R2/D2 proofs).
- [-] Coordinator diagnostic job NOT ENQUEUED — pending coordinator. Writer is
  in LOCAL MODE and cannot enqueue; no full suite/lane was run and the QA doc
  marks the final queue comparison as non-claimed, with remaining top cause
  stated from the G0 baseline.
- [x] Blocked/implemented status of every gate recorded (C3d blocked, D1b
  follow-up, C2/G18 follow-up) and moved-path contracts updated
  (`client/AGENTS.md`, `client/lib/features/dictation/AGENTS.md`, QA docs and
  the `client_cli_version.dart` comment); no documentation page added/moved
  except the task plan, so `docs/llms.txt` needs only the plan entry update.
- [x] Final analyzers clean in `agent/` and `client/`; `graphify-out/` is absent
  in this worktree, so graph update was skipped.
- [x] Move this plan to `docs/plans/tasks/done/test-speed-and-pruning.md` and
  update `docs/llms.txt` in the final gate.

### G20 — Review fixes (review-tests REQUEST-CHANGES)
Independent review of `dcddf078` returned REQUEST-CHANGES with five binding
findings (`/Users/ahmedattia/.sanad-delegate/runs/live-tooling/batch-20261215-p1/review-tests/REVIEW.md`).

- [x] 1. P2: restore `client/test/tool/linux_release_compatibility_contract_test.dart`
  at its original path (release.yml invokes it by path); adjust pack
  manifest/counts; no CI edits. Acceptance proof: restored file present and
  its 2 cases pass at the original path; `.github/workflows/release.yml`
  contains the exact path and that file exists; pack runs its 2 Android cases;
  discovery total remains 63 cases across 10 files; `git diff` touches no
  workflow or CI file. (Done: original path restored via `git checkout`, 2
  cases pass; pack runs 2 Android cases; manifest/counts updated; plan total
  now 10 executable files / 63 cases; analyzer clean.)
- [x] 2. C3c: wait for delivery to drain before count/absence/order assertions
  in `agent/test/interfaces/interfaces_test.dart` (or revert C3c to the original
  waits) — same protection as before. Acceptance proof: the two cited sites
  await actual producer/delivery completion (no new production hook); focused
  `interfaces_test.dart` run passes all 83 cases and `fvm dart analyze` in
  `agent/` is clean; if boundary cannot preserve coverage, revert to original
  waits and record it. (Done: no test-visible drain boundary exists at the two
  cited sites, so both were restored to their original 100 ms waits and the
  mirror capture stub restored to the original; the other 19 event-predicate
  sites remain; 83 cases pass and analyzer clean.)
- [x] 3. C3b: keep the one-time compile under the original two-minute budget
  (no raised timeouts) — or revert C3b. Acceptance proof: compile runs inside
  the two-minute-timeout case (or original waits restored); focused
  `mcp_stdio_environment_test.dart` passes 1 case with no timeout increase;
  `fvm dart analyze` in `agent/` clean; recorded result in QA doc/plan. (Done:
  compile moved inside the 2-minute-timeout case with `addTearDown` cleanup;
  1 case passed twice, timeout unchanged, analyzer clean; QA G5 updated.)
- [x] 4. P5: preserve each source file's fixture boundaries in
  `client/test/widget/home_platform_pack_test.dart` (per-group setUp/tearDown
  that clear preferences and uninstall mocked singletons exactly as the
  originals did). Acceptance proof: each source's hook scope is restored as a
  group-scoped `setUp`/`tearDown` (or source left separate if incompatible);
  pack passes normal order plus two shuffle seeds, names/counts unchanged, and
  `fvm flutter analyze` in `client/` clean. (Done: group-scoped hooks cannot
  preserve exact full names without renaming cases, so the three fixture-hook
  sources — sidebar_preferences, device_preferences_repository_impl,
  secure_sanad_home_writer — were restored at original paths with exact original
  setUp/tearDown scopes; pack now holds only hook-free workspace/badge/tray
  sources, 6 cases; pack + restored sources pass normal order and seeds 12345
  and 9821; 11 cases equal; analyzer clean.)
- [x] 5. Timing record: record actual provenance or explicitly mark unmeasured
  items as not claimed; correct the methodology wording for Flutter packs.
  Acceptance proof: QA doc marks baseline SHA/SDK/cache, shard overlap,
  explicit/implicit pub counts, and bootstrap/pub/l10n/Chrome unavailable fields
  as not claimed where unmeasured; methodology names the actual reporter per
  package; D1 single-run sums/spread marked supportive/non-claimed; `load share
  remains` and historical slow-file values labeled historical; final-comparison
  acceptance stays unchecked until coordinator diagnostic run is recorded.
  (Done: methodology now names `fvm dart test` for Agent and `fvm flutter test`
  for Client packs; provenance limits explicitly not claimed; D1 table reflects
  post-review 31→13 files / 63 cases with single-run sums marked supportive and
  non-claimed; C3b/C3c post-review measurements updated with spread; G19 final
  cause paragraph uses historical baseline labels only and states final load
  share is unmeasured/not claimed; QA final-comparison acceptance remains
  unchecked.)

## Acceptance Criteria

- [x] The 3 empty Client stub files and 2 duplicate Ollama tests are deleted
  with their keeper/proof named, and no other test is deleted without the same
  proof.
- [x] The D2 duplicate is deleted only after the recorded baseline-green,
  both-red-under-one-migrator-defect, restored-green break proof; the break is
  never committed.
- [x] C3a–C3d each either have a recorded matched focused before/after timing
  (body elapsed and load/compile separated, spread reported) with every existing
  assertion and test name unchanged, or (C3d) a recorded blocked finding with
  the exact boundary lines and no substitute test.
- [x] Every non-conversation tiny Client file in the D1 manifest is moved to its
  named pack (or recorded as follow-up if it is conversation-owned), with
  before/after discovery names/counts, second-order verification, and Move
  disposition evidence.
- [-] `docs/qa_maintenance/test_suite_performance_qa.md` holds the G0 baseline,
  the measurement contract, per-gate before/after numbers, and the final
  diagnostic/baseline comparison and remaining top cause (final diagnostic
  comparison stays pending coordinator; unmeasured fields marked not claimed).
- [x] C2 `--no-pub` and `scripts/sanad_dev` remain untouched in this branch and
  are recorded as the follow-up gate after 660c; no CI workflow change.

## Definition of Done

- [x] `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/`
  pass for every touched gate; focused tests of every touched file/pack pass
  with the external `TMPDIR`.
- [x] No full suite or lane was run by the writer.
- [x] Owning contracts updated in the same change for moved test path
  references and durable testing rules; `docs/qa_maintenance/test_suite_performance_qa.md`
  updated with baseline, measurement contract, and before/after numbers.
- [x] `docs/llms.txt` updated if a documentation page is added or moved.
- [x] Task plan moved to `docs/plans/tasks/done/test-speed-and-pruning.md`.
- [-] Coordinator diagnostic job NOT ENQUEUED — pending coordinator (absence
  recorded as a marked, non-claimed result in the QA doc and final report).

## Current status

G0–G20 complete (G20 review fixes 1–5 resolved; G7/C3d blocked). C2/G18 deferred
until after 660c; remaining follow-ups: coordinator full-suite diagnostic run
(not enqueued in LOCAL MODE), C2/G18 after 660c, and D1b conversation-area
packs. Gate order: G0 → G1 → G2 → G3 → G4 → G5 → G6 → G7 → G8 → G9–G17 (D1
packs) → G18 follow-up (after 660c, not this branch) → G19 → G20 review fixes.
Each gate is verified against its focused files/pack and the owning package
analyzer before commit; each gate-closing commit is backed up with
`git push gitlab chore/test-speed-pruning` (warning on failure, not a stop).

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
