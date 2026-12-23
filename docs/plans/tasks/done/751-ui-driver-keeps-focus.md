---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 300
estimate_time: "2h"
estimate_rationale: "M by four source files across two packages plus one engine question; weight 3 by the driver-build and focus-restore behavior whose live proof is a separate task."
---

# 751 — The UI driver keeps the owner's focus

## Goal

While an agent drives a Test Home, `sanad-dev ui` and the driver Client never
take the owner's keyboard or front window: UI actions run without activating
any window, the driver keeps drawing while its window is covered, and a
background driver run gives the front back to the application macOS reports
directly behind the Client at restore time (nothing when unknown).

## Locked Decisions and Scope

- `sanad-dev ui` never activates or raises a window by default. The per-action
  activation is removed; `--activate` stays as the only explicit opt-in flag.
- Only `client/lib/driver_main.dart` changes the driver build's frame behavior,
  never `main.dart`. The driver keeps drawing and answering while its window is
  covered, on another Space, or behind other apps, while the app still sees the
  lifecycle state macOS reports (presence and notifications depend on it).
- At the start of a `sanad-dev run --background --driver` run, after Flutter
  opened the app, the application macOS reports directly behind the Client at
  restore time gets the front back once, only if the Client took it: one read at
  restore time, nothing when unknown, no loop, no Accessibility or Automation
  prompt, AppKit pid activation only.
- A hot restart must not raise the window; when it does, its cause is named.
- Tester and sanad-dev documentation stop telling testers to uncover the
  window.
- Out of scope: the live proof on a Test Home (a separate task), starting any
  environment or app here, push, and PR.

## Gates

### G0 — Discovery
- [x] Record how the pinned engine and framework react to occlusion: macOS
  sends `hidden` (`FlutterEngine.mm:1688-1700`), `SchedulerBinding` disables
  frames (`binding.dart:414-426`), `scheduleFrame` refuses (`binding.dart:947`),
  and `endOfFrame` never completes (`binding.dart:847`, awaited by
  `interaction_extensions.dart:227`); the vsync waiter has no visibility gate.
- [x] Confirm the two raise causes (Flutter tools' `open` on attach,
  `macos_device.dart:92`, and the Client bootstrap's show/focus,
  `window_manager_service.dart:284-285`) and check the hot-restart path: `R`
  re-runs startup, so the bootstrap raises the window.

### G1 — Activation is opt-in
- [x] Default `planUiDriverRun` to no activation, keep `--activate` as the only
  opt-in flag, and update the stderr warning.
- [x] Extend `scripts/sanad_dev/test/developer` tests: a tap runs no activation
  command by default; `--activate` restores activation for UI-changing actions
  only.

### G2 — Driver keeps drawing while covered
- [x] Keep the driver drawing while covered with exactly one binding (round 2:
  the first attempt created a second binding and the driver died before any
  extension registered): `enableFlutterDriverExtension` owns the binding and
  `DriverHiddenFrameKeeper` pumps a forced frame on a 250 ms timer while the
  reported lifecycle is `hidden`, so the app still observes the real state.
- [x] Extend the client driver tests that guard `driver_main.dart` wiring, and
  run the real start sequence in debug with assertions on.

### G3 — Background driver run restores the front once
- [x] Add AppKit-pid helpers (read frontmost, activate one pid) to
  `developer_ui_driver_activation.dart`.
- [x] In `handleRun`, for `--background --driver`, give the front back once
  after managed readiness to the application macOS reports directly behind the
  Client (read at restore time, not before the build), only when the Client is
  frontmost; bounded wait, no prompt, nothing when the order is unknown.
- [x] Unit-test the helpers and the restore decision with injected commands.

### G4 — Hot restart keeps the window in place
- [x] Suppress the Client's startup show/focus in driver builds on macOS so a
  hot restart cannot raise the window.
- [x] Test the decision function.

### G5 — Documentation
- [x] Update `.agents/skills/sanad-tester/references/interactive-ui-testing.md`,
  `docs/technical/flutter_vm_driver_cli.md`, and
  `docs/qa_maintenance/flutter_vm_driver_cli_qa.md`; add this plan to
  `docs/llms.txt`.
- [x] Regenerate bundled skills only if `agent/bundled_skills.json` lists a
  changed skill (it does not list `sanad-tester`).

### G6 — Verification
- [x] `sanad-dev test` focused suites for `scripts/sanad_dev` and `client`;
  analyzers of both changed packages.
- [x] Landing checks: `test/guards` of every changed package, and from the root
  with `LC_ALL=en_US.UTF-8`: `ruby scripts/ci/check_plan_numbers.rb` and
  `ruby scripts/ci/check_done_gates.rb main`.

### G7 — Delivery
- [x] Merge the latest local `main`, rerun the focused tests, leave a clean
  worktree.
- [x] Archive this plan under `docs/plans/tasks/done/`, update `docs/llms.txt`,
  and write the delivery report.

## Acceptance Criteria

- [x] A `sanad-dev ui tap` without `--activate` runs no activation command.
- [x] The driver build keeps pumping frames after macOS reports `hidden`,
  while `WidgetsBinding.instance.lifecycleState` still reports `hidden`, so
  presence and notification behavior see the real state (round 2: the start
  sequence installs exactly one binding).
- [x] `sanad-dev run --background --driver` activates the application read
  directly behind the Client at restore time at most once, only when the Client
  is frontmost, and nothing when the order is unknown.
- [x] A hot restart of a driver Client issues no window show/focus on macOS.
- [x] No new package; `main.dart` unchanged; focused tests and analyzers pass.

## Evidence

- `sanad-dev test -- test/developer/sanad_dev_ui_driver_test.dart
  test/developer/sanad_dev_ui_driver_lifecycle_test.dart`: 55 passed
  (duration 4635 ms, wait 86 ms).
- `sanad-dev test -- test/unit/scripts/flutter_driver_cli_test.dart
  test/tool/desktop_window_contract_test.dart
  test/guards/driver_only_absent_from_release_guard_test.dart`: 153 passed
  (duration 40158 ms, wait 303592 ms).
- `sanad-dev test -- test/guards` in `client/`: 32 passed (duration
  13458 ms, wait 110114 ms).
- `fvm dart analyze` in `scripts/sanad_dev/`: no issues (2.7 s);
  `fvm flutter analyze` in `client/`: no issues (13.1 s).
- `ruby scripts/ci/check_plan_numbers.rb`: exit 0;
  `ruby scripts/ci/check_done_gates.rb main`: exit 0.
- Round 2 red: `sanad-dev test -- test/unit/driver/driver_start_sequence_test.dart`
  failed with `Binding is already initialized to DriverWidgetsBinding`
  (`foundation/binding.dart:165`).
- Round 2 green: the driver start sequence and hidden-frame keeper tests plus
  `flutter_driver_cli_test.dart` and the driver-only guard: 129 passed
  (duration 50808 ms, wait 21830 ms); `fvm flutter analyze` in `client/`: no
  issues (8.0 s).
- Round 3 live defect: the restore used a pid read before the build, so it
  activated the app that was in front 30 s earlier. The restore now reads the
  layer-0 front-to-back window order once at restore time and activates the
  app directly behind the Client, or nothing when unknown.
- Round 3 tests: `sanad-dev test --
  test/developer/sanad_dev_ui_driver_lifecycle_test.dart`: 21 passed
  (duration 4642 ms, wait 72 ms).

## Definition of Done

- [x] Focused tests and analyzers pass with recorded durations.
- [x] The plan is archived and `docs/llms.txt` points to its final path.
- [x] The delivery report ends with the exact live-proof steps for a Test Home.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 73.1 | 69.7 | provider limit or slowness, rework round, unclassified | 3 attempts; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; route terminal-only; route terminal-only; provider limit or slowness 3.3m; rework round 63.8m; unclassified 2.5m |
| reviewer r1 [review-751-window-focus] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 10.2 | 0.3 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0m |
| reviewer r1 [review-751-window-focus-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 13.0 | 0.3 | provider limit or slowness, unclassified | cause retrying; route terminal-only; provider limit or slowness 0.3m; unclassified 0.1m |
| reviewer r1 [review-751-window-focus-r3] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 3.9 | 0.0 | - | route terminal-only |

Estimate vs actual: time 120m vs 148m wall; lines 300 vs 1074; weight 3 vs -; review rounds 3
