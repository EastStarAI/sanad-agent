---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 60
estimate_time: "1h"
estimate_rationale: "S by three red test groups; weight 2 because each repair needs a judgement about which side is stale."
---

# 729 — Red tests of the 1223 batch (PR 667, cards 237 and 248)

## Goal

The red tests left by the retry ladder (694), the Arabic error card (706) and
the handshake classifier (715) are green again without weakening what they
protect, and nothing else that touches those tasks' product code is red.

## Locked decisions and scope

1. `SessionRunOrchestrator.resumeSuspended` may ask the runner for
   `recoveryCoordinator`: a real `AgentRunner` always owns one. The interfaces
   mock is stale, so the repair is in the test.
2. The runtime notice card suppresses its countdown when the payload has no
   `provider_message` (706's old-payload rule), so the two composer notices
   are stale. 706 also replaced the unlocalized `_formatDuration` with
   localized units: a long countdown reads `29h 10m`, not `1d 5h`.
3. The fixed 50 ms waits in `run_command_test.dart` only wait for a message on
   the mock socket; they become an event-driven wait with a failure bound.
4. Out of scope: retry ladder policy, notice wire fields, any product change.

## Gates

### G0 — Task file
- [x] Write this task file.

### G1 — Interfaces mocks
- [x] Stub the runner's recovery coordinator in the shared setUp and prove the
      swallowed `MissingStubError` cause of the auto-resume test.
- [x] `test/interfaces/interfaces_test.dart` Gate E group green.

Evidence: before the stub the file failed on 9 Gate E tests (8 with
`MissingStubError`, the ninth left `resuming` instead of `completed`); after it,
84 passed, 6.4 s, repeated green. The ninth error is swallowed by
`SessionRecoveryRestorer._scheduleAtomicResume`'s catch, which logs
"Failed to auto-resume restored session" and leaves the item `resuming`.

### G2 — Composer notice tests
- [x] Give the two notices a current payload and keep the countdown coverage.
- [x] `conversation_input_composer_toggle_test.dart` green.

Evidence: 706's task file and the old-payload case in
`runtime_notice_card_test.dart` state the no-second-sentence rule; the composer
notices now carry `provider_message` and the long one asserts the localized
`29h 10m`. 34 passed, 12.8 s.

### G3 — CLI waits
- [x] Replace every fixed 50 ms wait in `run_command_test.dart` with a bounded
      wait for the sent message.
- [x] `run_command_test.dart` green and repeated.

Evidence: `MockWebSocket.waitForSentMessages` reads no message and fails after
5 s; 20 waits replaced, the pinned session waits for message 2 and the refusal
helper for one more. 36 passed, 7.9 s, repeated green.

### G4 — Landing checks
- [x] Every test file touching 694/706/715 product code, both packages, with
      durations.
- [x] `test/guards` per changed package; plan-number and done-gate scripts.
- [x] Both analyzers clean.

Evidence: agent 76 files 1156 passed (72.1 s); client 9 files 390 passed
(37.1 s); agent guards 43 passed (17.5 s); client guards 27 passed (14.5 s);
`check_plan_numbers.rb` and `check_done_gates.rb main` exit 0;
`fvm dart analyze` 9.8 s and `fvm flutter analyze` 10.8 s, no issues.

## Acceptance Criteria

- [x] No red test remains in the files that touch the changed classes of 694,
      706 and 715.
- [x] No product behavior is changed to satisfy a stale test.
- [x] The waits fail on a missing message with a named bound, never on speed.

## Definition of Done

- [x] Focused tests and both analyzers with durations.
- [x] REPORT.md at the brief's path.
- [x] Local commits only; no push, no runtime.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | unknown | 0.0 | 1.8 | seat wait | route unknown |

Estimate vs actual: time 60m vs - wall; lines 60 vs 202; weight 2 vs -; review rounds 0
