---
title: "849: The answer message the model reads"
description: "One text owner words every permission, question and secret outcome for the model, names the request instead of its value, and is shared by the immediate, background and restart-answer paths."
status: done
current_gate: G7
remaining_estimate: "0"
base_branch: plan/252-background-tools
merge_into: plan/252-background-tools
size_class: M
weight: 3
estimate_time: "3-5 h"
estimate_rationale: "One new Agent owner plus five small wirings and one table-driven test. Size M: a new owner and a shared text contract, no protocol schema change (skip is additive on existing fields), no Client change. Weight 3: the wording is model-facing but the risky boundary - authorization - is only read, never changed, and the restricted files change by one expression each."
estimate_lines: 450
---

# 849 - The answer message the model reads

## Goal

The message the model reads states exactly what the user did with a permission,
question or secret request: the request itself (the command or the question
text, the secret field names), never a secret value, and the same text whether
the user answered immediately, from the background, or after an Agent restart.
Card 440 owns the requirement; this task owns the Agent side. The Client look of
the cards stays with card 443.

## Root causes (file:line)

1. **The permission answer is worded twice.** The live path threw
   `ToolPermissionDeniedException('User denied permission for tool <name>.')`
   (`agent/lib/capabilities/permissions/permission_manager.dart:231-237`), and
   the restart-answer path rebuilt the same sentence by hand, including the
   coordinator's wrapper (`agent/lib/interfaces/runtime/suspended_resume_service.dart:302-311`).
   Two copies drift, and neither names the command.
2. **A question answer was forwarded verbatim, and a skip was only prose.**
   `agent/lib/capabilities/runtime/tool_builders/ask_user_tool.dart:96-102`
   returned `decision['answer']` untouched, and the restart path did the same
   (`suspended_resume_service.dart:304`). A Client skip is the literal text
   `user skipped this question` (`client/lib/features/conversations/presentation/widgets/conversation_input/clarifying_question_card.dart:159,325,381`)
   or `user skipped this questions` for dismiss-all (`:426-437`), so a skip, an
   answer and a timeout were not distinguishable and the question text was lost.
3. **A secret result never named what was asked.** `SecretAcquisition.resultFor`
   (`agent/lib/capabilities/secrets/secret_acquisition.dart:310-357`) mapped the
   outcome to a status JSON without the requested field names, and the restart
   path used it as the whole message (`suspended_resume_service.dart:299-301`).
4. **Cancellation wording was split.** `InteractiveUserInput.cancelledMessage`
   (`agent/lib/capabilities/runtime/interactive_user_input.dart:50-52`) was the
   only explicit cancellation text; it was thrown with `timedOut` from the
   cancellation scope (`:120-125`) while the bridge cancels the wait (`:113`).
   The restart path had no timeout signal and worded a cancelled permission as
   a denial.
5. **The Agent refused a permission skip.** `PermissionDecisionValidator`
   accepted only `allow`/`deny`
   (`agent/lib/interfaces/runtime/permission_decision_validation.dart:73-79`),
   so a Client that adds a skip button could not answer.

## Locked scope and ownership

- Agent only. No Client UI change: card 443 owns the cards. No wording of a
  user cancel: card 495 owns it; the owner keeps a ready `cancelled` branch that
  returns today's legacy text.
- One owner: `agent/lib/capabilities/runtime/interactive_request_answer.dart`.
  It owns the tool-name constants, kind detection, the outcome names, the
  model-facing text and the result text. Every path asks it; no path rebuilds
  a sentence.
- `permission_manager.dart` and `suspended_resume_service.dart` change only the
  wording expression (one throw, one forced output). Authorization, validation
  order, checkpoint writes and error codes stay exactly as they are: the
  `docs/843-close-plan-252` branch is changing authorization and is not merged.
- Skip is additive on existing fields (`decision: 'skip'` or `skipped: true`).
  An old Client that sends only `allowed: false` keeps its current deny text.
- The canonical answer codec moved from `agent/lib/cli/models/` to
  `agent/lib/core/models/clarification_answer_payload.dart` so the runtime
  owner reads the same shape without depending on the CLI layer.

## Gates

### G0 - Root cause

- [x] Task file names each root cause as file:line (above).

### G1 - One text owner

- [x] `InteractiveRequestAnswer.forDecision({toolName, arguments, decision})` returns kind, outcome, text, isError, reachesModel and resultText for permission, question and secret decisions.
- [x] Tool-name constants and kind detection live in the owner; callers pass a tool name, never a pre-worded string.
- [x] Outcomes are `allowed`, `denied`, `skipped`, `answered`, `timedOut`, `cancelled`.
- [x] A red unit test proves the owner's text for every kind and outcome before any wiring changes: the new suite failed to load before the owner existed (12.7s); after it, 42 tests passed (2.4s).

### G2 - The same text on every path

- [x] A table-driven test covers kind x outcome x path: the owner table (21 rows), the live permission path (5 rows), the live question/secret path (3 rows), and the restart-answer path through a real `SuspendedResumeService` (5 rows). Immediate and background share the same live call; the moved-card background endings are covered by `interactive_user_input_test`, `answer_survives_crash_test` and `background_card_answer_restart_test`, all green.
- [x] Permission deny and skip are distinct messages and the command never runs in either: both throw from `ensureAuthorized` before the coordinator can execute the tool.
- [x] Question skip, answer and timeout are distinct; secret skip, stored and timeout are distinct.
- [x] The live permission throw and the restart forced output are the same final text (the wrapper prefix included): the restart table compares `forcedOutput` with the owner's `resultText`.

### G3 - Permission skip is additive

- [x] `PermissionDecisionValidator` accepts `decision: 'skip'`; `allowed: false` alone stays a deny.
- [x] An old Client that never sends skip keeps working: `permission_manager_test` 20 passed (2.2s), `platform_runtime_bridge_validation_test` 6 passed (1.5s).
- [x] The report states what the Client still needs to send a skip.

### G4 - Names the request, never a value

- [x] The text names the command, the question text, or the secret field names.
- [x] No secret value (or submitted value) can appear in any text; a sentinel value is asserted absent from the stored and skipped texts.

### G5 - Cancel is ready, not reworded

- [x] A cancelled wait maps to the owner's `cancelled` branch, which returns the existing legacy text (`InteractiveRequestAnswer.cancelledText`, aliased by `InteractiveUserInput.cancelledMessage`).
- [x] `timedOut` is stamped from the cancellation scope reason on the live path and from the decision marker (`outcome: timed_out`/`timeout`, `timed_out: true`) on the restart path.

### G6 - Restricted files stay minimal

- [x] `permission_manager.dart` (10+/10-) and `suspended_resume_service.dart` (8+/18-) change only the wording expression; no authorization line is touched. `git diff` shows the allowed gate, the deny comment handling and the claim/validation code unchanged.
- [x] Every changed file stays under the 1000-line ratchet (largest `lib/` file: the owner at 408 lines).

### G7 - Verification and delivery

- [x] Analyzer of every changed package passes: `fvm dart analyze` in `agent/` -> No issues found.
- [x] Each affected suite passes with its duration, one command at a time, `TMPDIR=/Volumes/Storage/development/.tmp-tests` (recorded below).
- [x] `agent/test/guards` 43 passed (12.1s), `ruby scripts/ci/check_plan_numbers.rb` exit 0, `ruby scripts/ci/check_done_gates.rb main` exit 0 (rerun after archiving).
- [x] Only the documentation that became wrong is updated: the codec path in `docs/technical/clarification_answer_payload.md` and the secret result statuses in `docs/technical/execution_trust_and_permission_authority.md`.
- [x] The task file is archived under `done/` with `docs/llms.txt` updated and committed locally (no push).
- [x] `REPORT.md` names the loaded skills and what the Client still needs.

### Recorded verification

| Suite | Result | Duration |
|---|---|---|
| `test/capabilities/runtime/interactive_request_answer_test.dart` | 42 passed | 2.4s |
| `test/capabilities/permission_manager_test.dart` | 20 passed | 2.2s |
| `test/capabilities/interactive_user_input_test.dart` | 3 passed | 1.7s |
| `test/capabilities/secrets/secret_acquisition_metadata_test.dart` | 8 passed | 1.5s |
| `test/capabilities/secrets/secret_tools_test.dart` | 9 passed | 1.8s |
| `test/interfaces/runtime/answer_survives_crash_test.dart` | 4 passed | 3.6s |
| `test/interfaces/runtime/secret_request_bridge_test.dart` | 6 passed | 2.5s |
| `test/interfaces/suspended_resume_restart_test.dart` | 23 passed | 3.9s |
| `test/interfaces/suspended_resume_stream_delta_test.dart` + codec test | 5 passed | 2.7s |
| `test/interfaces/runtime/media_tool_event_ordering_test.dart` | 4 passed | 3.4s |
| `test/interfaces/runtime/background_card_answer_restart_test.dart` | 9 passed | 1.5s |
| `test/interfaces/runtime/background_pending_permission_stop_test.dart` + `background_wait_cancel_answer_race_test.dart` | 18 passed | 2.0s |
| `test/interfaces/runtime/pending_ask_restart_repro_test.dart` + `session_restart_checkpoint_test.dart` | 22 passed | 1.8s |
| `test/interfaces/runtime/platform_runtime_bridge_validation_test.dart` | 6 passed | 1.5s |
| `test/interfaces/notifications/moved_question_notification_test.dart` + `notification_payload_test.dart` | 14 passed | 1.6s |
| `test/interfaces/sanad_bridge_test.dart` | 55 passed | 22.7s |
| `test/cli/repl_session_test.dart` | 39 passed | 3.1s |
| `test/cli/session_command_test.dart` | 149 passed | 1.8s |
| `test/engine/agent_runner_test.dart` | 90 passed | 20.0s |
| `test/cli/run_command_test.dart` | 1 flaky failure, passed alone | 12.5s / 5s |
| full `test` | 6849 passed, 22 skipped, 7 failed | 583s |

Full-suite failures triaged: `tool_schema_snapshot_test` (3) and
`deferred_tool_payload_test` (1) are pre-existing on the base branch - the
actual tool list starts with `background_task`, the plan-252 companion tool this
task neither adds nor touches; `run_command_test`'s default-Home attach test is
timing-flaky and passed alone; the two `interfaces_test` Gate E rows were stale
`forcedOutput` stubs, updated to the canonical question answer and rerun green
(41 passed, 4.8s).

## Review round 1 (weight 8)

The review raised six blocking items. Each is closed with one test that failed
before the fix (verified by stashing only `agent/lib` and rerunning). Product
change: 178 lines over 6 `lib/` files.

| # | Finding | Fix | Red test |
|---|---|---|---|
| 1 | A skip marker with `allowed: true` could authorize | `InteractiveRequestAnswer.hasContradictoryPermissionDecision`; `PermissionDecisionValidator` refuses with `CONTRADICTORY_DECISION`; `SuspendedResumeService` refuses before claiming | owner table row; `a contradictory persisted decision never resumes` |
| 2 | A waiting deadline was dropped instead of typed | withdrawn from this branch: the deadline stays a cancellation (checkpoint deleted), as on `plan/252-background-tools`; the stored typed timeout is card 534 | - |
| 3 | Request text was unbounded and closable by the command itself | the owner bounds it at `maxRequestTextLength` (400) and JSON-quotes it | owner rows for a long command and a quote/newline command |
| 4 | Background delivery repeated the raw command | canonical body as-is, status/task id beside it, raw command only when the body does not name it | `a card answer is delivered as it is, without a second command line` |
| 5 | A typed skip without answer text was refused | validator and resume accept `{skipped: true}` without text | owner, validator and restart rows |
| 6 | Older checkpoints lost request fields | the owner reads string questions and keeps untyped secret fields; resume merges `permissionPayload` + `tool_input` + `toolArguments` | owner and restart rows |

Re-verified: `fvm dart analyze` clean; the four affected suites 88 passed
(9.1s); `test/guards` 43 passed (13.7s); `check_plan_numbers.rb` and
`check_done_gates.rb main` exit 0; full `test` 6864 passed, 22 skipped, 5 failed
(601s) - the same four plan-252 snapshot/payload failures (repaired in another
branch) plus the known `run_command_test` timing flake, which passed alone (5s).

## Review round 3 (weight 8)

The owner decided (card 530) to repair the wording half only, so the stored
timeout moved to card 534 and this branch keeps only the answer wording. One
test per item, each verified red against the pre-round code.

| # | Finding | Fix | Red test |
|---|---|---|---|
| 1 | The stored typed timeout was replayed after a restart | removed: the deadline deletes the checkpoint again, ingress and resume accept only a skip marker, and the reconciler no longer reconstructs a timed-out card; `plan/252-background-tools` behavior is restored and commit `cee7fc825` stays in history for card 534 | `a stored timeout decision does not resume` |
| 2 | Unbounded question labels and a UTF-16 cut through a surrogate pair | `boundedRequestText` cuts on a whole character; every echo is bounded: command, question phrase, answered question labels and secret field lists | `every request echo is cut on a whole character` (an astral character and a backslash at the cut) |
| 3 | The background entry reworded the answer | a card answer (the card's own tool, or a permission refusal by its typed error code) is delivered exactly as the live text, with no status, task id, error code, second command or side-effects warning; metadata carries the routing | `the background entry is byte-identical to the live and restored answers`; `a timed-out question carries no possible-side-effects warning` |

`plan/252-background-tools` was merged in first (it repairs the four snapshot
failures). Re-verified after the merge: `fvm dart analyze` clean; the four
affected suites 89 passed (4.4s); full `test` 6869 passed, 22 skipped, 1 failed
(the known `run_command_test` timing flake, green alone).

## Review round 4 (weight 5)

The owner decided (card 537) to repair the first and third blocking findings
only; the restart-between-settlement-and-delivery finding is card 534. One test
per item, each verified red against the pre-fix code through a temporary commit.

| # | Finding | Fix | Red test |
|---|---|---|---|
| 1 | A permission refused after the call moved settled as `executionFailed` | `ToolBackgroundRegistry.move` keeps `permissionDenied` for a real `ToolPermissionDeniedException`, so the delivered entry is the immediate refusal text byte for byte, with no failure prose and no second command | `a moved permission refusal keeps the immediate answer` (through the real moved future) |
| 3 | The timeout `fields` and stored `secrets` arrays were unbounded | `_listed` keeps whole names within the 400-character budget, then the count left out | `a long name list keeps whole names and states the rest` |

`main` was merged in first. Analyzer clean; five affected suites 116 passed
(4.6s); guards 43 passed (13.1s); plan-number and done-gate scripts exit 0.
Product change 38 lines over 2 `lib/` files.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | subq-savant-1.4 (opencode-go) | - | - | - | one session; verification durations above |

Estimate vs actual: lines 450 vs ~1730 (the table-driven test is 998 of them).
