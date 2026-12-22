---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 30
estimate_time: "30m"
estimate_rationale: "S by one helper file, one call site, one test file, and one skill sentence; weight 2 by macOS process-tree matching."
---

# 713 — Bring the right Client window forward in `sanad-dev ui`

## Goal

On macOS, `sanad-dev ui` brings the exact application window of the selected
Client forward by its app process id — even when several Sanad windows with the
same bundle id are open — and prints one stderr line when it cannot.

## Locked Decisions

- `selectedClient.pid` is the `flutter run` process; the app executable is its
  descendant under `<clientDirectory>/build/macos/.../*.app/Contents/MacOS/`.
  Never activate the owner PID itself.
- Activate by pid with AppKit (`osascript -l JavaScript` +
  `NSRunningApplication.runningApplicationWithProcessIdentifier(pid).activateWithOptions(3)`),
  replacing `open -a <bundle>`.
- On macOS, when no window could be brought forward, print one line on stderr
  and still run the UI action. Kill a subprocess that exceeds its three-second
  deadline so it cannot activate a window after dispatch.
- Update `.agents/skills/sanad-tester/references/interactive-ui-testing.md`
  with the covered-window note (`app.lifecycle state=hidden`).

## Gates

### G0 — Confirm live process layout
- [x] Verify on this Mac with read-only `ps -ww -axo pid=,ppid=,comm=` that the
  three running `Sanad.app` processes are children of their `flutter run` pids
  (e.g., `18991` under `15575`).

### G1 — Implementation
- [x] Replace bundle-based `open -a` activation in
  `scripts/sanad_dev/lib/src/developer/developer_ui_driver_activation.dart`
  with descendant app-pid lookup and `osascript` AppKit activation.
- [x] Pass `clientDir.path` from `developer_ui_driver.dart` and emit one stderr
  line on macOS when activation returns `false`.
- [x] Add the covered-window sentence to
  `.agents/skills/sanad-tester/references/interactive-ui-testing.md`.

### G2 — Verification
- [x] Update and run `scripts/sanad_dev/test/developer/sanad_dev_ui_driver_lifecycle_test.dart`.
- [x] Run `fvm dart analyze` in `scripts/sanad_dev/` and landing checks.
- [x] Local commit only; no push; no runtime started or window activated.

## Acceptance Criteria

- [x] With multiple Sanad bundles open, only the app pid belonging to the
  selected Client's `flutter run` tree and `clientDirectory` is activated.
- [x] Activation calls `osascript -l JavaScript` with `activateWithOptions(3)`
  and returns `false` (no throw) when the app is gone or fails to activate.
- [x] On macOS failure, one line is written to stderr and the UI action still runs.
- [x] Net production change is at most 30 lines (+17 net after review).

## Definition of Done

- [x] Focused tests and analyzer pass with recorded durations.
- [x] Skill reference updated (`sanad-tester` is not listed in `agent/bundled_skills.json`, so no regeneration needed).
- [x] Task plan stays in `docs/plans/tasks/` for coordinator landing/move.

## Evidence

- `fvm dart analyze` in `scripts/sanad_dev/`: no issues found (2s).
- `sanad-dev test -- test/developer/sanad_dev_ui_driver_lifecycle_test.dart`: 12 passed (duration 1535ms, wait 74ms; first run 4334ms before dart format).
- `sanad-dev test -- test/developer/sanad_dev_ui_driver_test.dart test/developer/sanad_dev_ui_driver_target_cache_test.dart`: 42 passed (duration 1335ms, wait 85ms).
- `sanad-dev test -- test/cli/sanad_dev_size_guard_test.dart`: 5 passed (duration 999ms, wait 82ms).
- Review: the owner-PID regression failed before repair. All four affected files then passed together (61 tests, 4678ms, wait 77ms); analyzer clean (2.13s).
- One `osascript` call with a verified nonexistent PID returned `false` in 143.5ms; this measures the activation call only, not process discovery or gesture dispatch. Live three-window acceptance was not exercised in review.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 3.5 | 0.3 | seat wait | route terminal-only |
| reviewer r1 [review-292-window-front] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 5.5 | 0.0 | - | route terminal-only |

Estimate vs actual: time 30m vs 9.8m wall; lines 30 vs 555; weight 2 vs -; review rounds 1
