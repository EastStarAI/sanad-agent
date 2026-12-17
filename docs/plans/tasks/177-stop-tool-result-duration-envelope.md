---
title: "Stop-class tool result duration envelope"
status: done
current_gate: G5
remaining: ""
---

# 177 — Stop-class tool result duration envelope

## Goal

Every tool result terminalized by Stop or interruption becomes one uniform
model-visible JSON envelope `{isError, output, duration_ms, terminal_reason}`
projected from the durable `ToolTerminalRecord`, so the model receives elapsed
time and the typed terminal reason instead of the bare phrase, while non-shell
Client tool tiles render the envelope's `output` phrase and never raw JSON.

## Baseline at `main` `d5d07305` (post-#566)

- Issue #483 is still reproducible. Stop terminalization builds
  `ToolTerminalRecord.cancelled` and flattens `record.message` into the
  checkpoint `result`, the committed history message, the live gateway message,
  the recovery history message, and late-result isolation.
- `#566` (`feat(agent,client): atomic send-now batch turn and first-class steer
  user rows`) landed and refactored the Stop-class write sites. The current
  owners are:
  - `agent/lib/engine/runtime/tool_terminal_record.dart` — record factories,
    `toCheckpointOutput`, `toHistoryMetadata`, `fromCheckpointOutput`.
  - `agent/lib/engine/runtime/tool_terminalization_service.dart`
    (`prepareExecutingTools`) — checkpoint output plus history message.
  - `agent/lib/interfaces/runtime/session_command_outcome_publisher.dart`
    (`toolTerminalCancelled`) — live gateway cancelled terminal.
  - `agent/lib/interfaces/runtime/session_recovery_restorer.dart` — recovered
    interrupted terminal checkpoint plus history message.
  - `agent/lib/engine/runtime/tool_execution_coordinator.dart`
    (`_lockedCancelledResult`) — late-result isolation.
- The shell execution backend already builds `{isError, output, duration_ms,
  terminal_reason}` for the dropped Producer 1 result
  (`agent/lib/capabilities/execution/direct_execution_backend.dart`) and
  `ShellExecuteTool._refusal` already matches that shape; no backend change is
  needed, only pinning assertions.
- Recovery already threads durable `tool_started_at` into
  `ToolTerminalRecord.interrupted`; `duration_ms` derives from `started_at` and
  `terminal_at`.
- Client `TerminalToolTile` already JSON-decodes `shell_execute` output and
  reads `output`/`isError`. Non-shell specialized tiles parse tool-specific
  output and would display the raw envelope JSON on a Stop-class terminal.
- PR #498 (`fix/483-stop-tool-duration`, draft) is superseded by this fresh
  branch and will be closed by the coordinator. Its tracked plan numbered 176
  is not reused because it is still present in that open PR; this plan uses
  the next free number, 177, free on `main` and every open PR.

## Locked decisions and scope

1. **Uniform Stop-class envelope:** every tool (not only `shell_execute`) with
   a Stop-class terminal (`status == cancelled || status == interrupted`)
   projects exactly `{isError, output, duration_ms, terminal_reason}` from one
   `ToolTerminalRecord` serializer. `output` is the unchanged canonical phrase
   or partial-plus-interruption text; `duration_ms` is the non-negative integer
   `terminalAt.difference(startedAt).inMilliseconds`; `isError` is the record's
   boolean.
2. **`terminal_reason` vocabulary:** `cancelled_by_user` for `cancelled`,
   `agent_interrupted` for `interrupted`. Record metadata `reason` stays
   `user_stop` / `daemon_interrupted` (resume validation depends on it). The
   envelope `terminal_reason` never uses `daemon_interrupted`.
3. **Single owner and inverse:** `ToolTerminalRecord.resultContent` owns the
   serialization; `toCheckpointOutput` writes it as `result`; every Stop-class
   message/content write site reads `resultContent`. `fromCheckpointOutput`
   restores `message` from the envelope's `output` only when the status is
   Stop-class, the JSON decodes to a map with string `output`, and both
   `duration_ms` and `terminal_reason` keys exist. Legacy plain records and
   non-Stop records (even with envelope-like JSON output) restore unchanged.
4. **Write sites:** update only the five current Stop-class projections named
   in the baseline (record serializer/checkpoint, `prepareExecutingTools`,
   `toolTerminalCancelled`, recovery interrupted message, `_lockedCancelledResult`).
   `HistoryHealer` legacy prose stays out of scope.
5. **Client fallback:** `CanonicalEvent.toolOutput` unwraps a recognized
   Stop-class envelope to its `output` phrase for non-shell tools only, so
   non-shell tool tiles show the phrase and never raw JSON. `shell_execute`
   keeps the raw envelope so `TerminalToolTile` keeps parsing `isError`/`output`;
   the terminal tile already shows the phrase. Ordinary tool outputs are
   unchanged.
6. **Out of scope:** no protocol/wire schema change, no new message type, no
   backend change, no prose append to the phrase, no `duration_ms` UI display
   in non-shell tiles, no history backfill, no change to the shell
   `agent_interrupted` law in `agent/lib/capabilities/tools/AGENTS.md`.
7. **Tracked plan:** this plan is the source of truth and follows gates G0
   through G4 in order.

## Execution gates

### G0 — Discovery and scope lock

- [x] Confirm the issue reproduces on `main` `d5d07305` (post-#566): the
  durable Stop-class record still projects a bare `message` string.
- [x] Adapt the write-site map to current `main`: `tool_terminalization_service.dart`
  (`prepareExecutingTools`), `session_command_outcome_publisher.dart`
  (`toolTerminalCancelled`), `session_recovery_restorer.dart`,
  `tool_execution_coordinator.dart` (`_lockedCancelledResult`), and
  `tool_terminal_record.dart`.
- [x] Confirm task plan number 177 is free on `main` and in open PRs, and that
  PR #498 is superseded (no merge-order dependency remains after #566 merged).

### G1 — Tracked task plan and draft PR

- [x] Write this task plan with goal, locked decisions, ordered gates,
  acceptance criteria, Definition of Done, and status.
- [x] Commit the plan on `fix/483-stop-envelope` and open a draft PR with
  `Closes #483` and labels `type/bug`, `comp/agent`, `comp/client`,
  `size/medium` (PR #622).

### G2 — Red-first tests

- [x] `agent/test/engine/tool_terminal_record_test.dart`: decode the cancelled
  checkpoint `result` as a JSON envelope; expect exact four keys,
  `output == cancelledMessage`, integer `duration_ms > 0`,
  `terminal_reason == 'cancelled_by_user'`; interrupted record preserves
  partial output with non-zero duration and `agent_interrupted`; non-Stop
  statuses keep the plain `message` and envelope-like JSON is not re-read;
  legacy plain cancelled checkpoint records restore unchanged; durable commit
  writes the envelope into both checkpoint output and committed history message
  and repeated commit stays `noChange`; live canonical payload carries the
  envelope unchanged.
- [x] `agent/test/interfaces/sanad_bridge_test.dart`: restored cancelled
  history fixture uses the envelope content and `tool_result['output']` equals
  it byte-for-byte (bridge neither parses nor rewrites it).
- [x] `agent/test/interfaces/runtime/pending_steer_send_now_test.dart`: live
  and persisted send-now cancelled tool terminals decode to the envelope with
  the phrase, integer `duration_ms`, and `cancelled_by_user`; status/reason
  metadata stays `cancelled`/`user_stop`.
- [x] `agent/test/capabilities/shell_execute_cancellation_test.dart`: add
  integer `duration_ms` and `terminal_reason == 'cancelled_by_user'` assertions
  for user cancellation; shutdown test keeps asserting `agent_interrupted`.
- [x] `client/test/unit/models/canonical_event_test.dart`: non-shell tool
  result with Stop-class envelope (JSON string and decoded map) exposes the
  `output` phrase through `toolOutput`; `shell_execute` keeps the raw envelope;
  ordinary outputs and envelope-like JSON on non-Stop outputs stay unchanged.
- [x] `client/test/widget/stop_tool_result_envelope_test.dart`: non-shell tool
  tile renders the phrase and never raw envelope JSON.
- [x] Run bounded focused tests one file per process and record the red-before
  lines in this plan.

Red-before lines on `main` `d5d07305`:

- `test/engine/tool_terminal_record_test.dart:33,105,320`:
  `FormatException: Unexpected character (at character 1)` decoding
  `Command cancelled by user.` and `partial output`.
- `test/interfaces/runtime/pending_steer_send_now_test.dart:653`:
  `FormatException: Unexpected character (at character 1)` decoding
  `Command cancelled by user.`.
- `test/unit/models/canonical_event_test.dart:1676,1685`:
  `Expected: 'Command cancelled by user.'` but the raw envelope string/map was
  returned.
- `test/widget/stop_tool_result_envelope_test.dart:45`: `duration_ms` was found
  in the rendered raw JSON (`Expected: no matching candidates`).
- Pinning tests already passed before implementation:
  `test/interfaces/sanad_bridge_test.dart` (+51) and
  `test/capabilities/shell_execute_cancellation_test.dart` (+5).

### G3 — Implementation

- [x] `ToolTerminalRecord`: add the single Stop-class serializer and
  `resultContent` getter; write `resultContent` in `toCheckpointOutput`;
  restore `message` from the envelope in `fromCheckpointOutput` only under the
  Stop-class gates; keep all other statuses and legacy records unchanged.
- [x] Route every Stop-class write site through `record.resultContent`:
  `tool_terminalization_service.dart`, `session_command_outcome_publisher.dart`,
  `session_recovery_restorer.dart`, `tool_execution_coordinator.dart`
  (`_lockedCancelledResult`). Keep `tool_execution_coordinator.dart` within its
  1053-line size-ratchet allowance.
- [x] Client fallback: unwrap the Stop-class envelope to `output` in
  `CanonicalEvent.toolOutput` for non-shell tools only; keep `shell_execute`
  raw for `TerminalToolTile`.
- [x] Run focused agent and client tests and both package analyzers bounded:
  `tool_terminal_record_test.dart` (+7), `pending_steer_send_now_test.dart`
  (+20), `sanad_bridge_test.dart` (+51),
  `shell_execute_cancellation_test.dart` (+5),
  `canonical_event_test.dart` (+67), `stop_tool_result_envelope_test.dart` (+1);
  `fvm dart analyze` and `fvm flutter analyze` reported no issues.

### G4 — Documentation, contracts, and delivery

- [x] `docs/technical/agent_runtime.md`: add a Stop-class result envelope
  subsection after the "Repeated calls ..." sentence in Durable Terminal Tool
  Events, documenting the four keys, durable duration from `tool_started_at`,
  inverse restore gates, unchanged non-Stop shapes, and the write sites.
- [x] `agent/lib/engine/runtime/AGENTS.md`: add one owning-contract law line
  in Tool Execution for the single Stop-class result envelope; do not
  duplicate the shell `agent_interrupted` law in
  `agent/lib/capabilities/tools/AGENTS.md`.
- [x] Update checklists and status, verify bounded analyzer/test output, and
  push the final commit; confirm the draft PR carries `Closes #483` and
  labels matching the complete changed-path list.
- [x] `docs/llms.txt`: index this plan record.

### G5 — Review fix (coordinator)

- [x] `unwrapStopClassResultOutput` requires the cheap substring precheck
  `"terminal_reason"` and `"duration_ms"` before calling `jsonDecode`, so
  ordinary JSON tool outputs are never decoded on the Client tile hot path.
- [x] Unit tests cover an ordinary large JSON output, a malformed
  brace-prefixed payload, and a decoded map without envelope keys staying
  identical, while an envelope still unwraps.
- [x] Run the changed Client test files one by one, `fvm flutter analyze`, and
  the Client file-size ratchet guard.

## Acceptance Criteria

- [x] Given a running tool call with durable `started_at`, when Stop
  terminalizes it (`cancelled`), then the model-visible tool message content
  and checkpoint `result` are a JSON object with exactly `isError`, `output`,
  `duration_ms`, `terminal_reason`; `output` is the canonical phrase,
  `duration_ms` is an integer `>= 0` equal to
  `terminalAt - startedAt`, and `terminal_reason` is `cancelled_by_user`.
- [x] Given a daemon-interrupted shell terminal with bounded partial output,
  when projected, then `terminal_reason == 'agent_interrupted'`, `output`
  keeps the partial-plus-interruption text, `duration_ms` is non-negative, and
  record metadata `reason` stays `daemon_interrupted`.
- [x] Given a non-Stop terminal (`running`, `done`, `error`, `timedOut`), when
  projected, then result content is the unchanged plain `message`; a completed
  record whose output JSON has envelope-like keys is not re-read as an
  envelope; a legacy plain cancelled checkpoint record restores its phrase
  unchanged.
- [x] Given a Client tool event for a cancelled non-shell tool whose output is
  the Stop-class envelope, when rendered, then the tile shows the `output`
  phrase and never raw JSON; a `shell_execute` cancelled envelope still renders
  through `TerminalToolTile` with the phrase and error styling.
- [x] Automated coverage proves the red-before tests fail on the baseline and
  pass after the implementation, and every focused test file passes.

## Definition of Done

- [x] `agent/` analyzer (`fvm dart analyze`) and `client/` analyzer
  (`fvm flutter analyze`) pass with bounded output.
- [x] Focused agent tests (`tool_terminal_record_test.dart`,
  `sanad_bridge_test.dart`, `pending_steer_send_now_test.dart`,
  `shell_execute_cancellation_test.dart`) and the focused client tests
  (`canonical_event_test.dart`, `stop_tool_result_envelope_test.dart`) pass,
  one test file per process.
- [x] Runtime documentation and owning contracts updated in the same change.
- [x] Task checklists and status updated; final commit pushed on
  `fix/483-stop-envelope`; draft PR #622 has `Closes #483` and the mandatory
  labels.
- [x] Graph maintenance: `graphify-out/graph.json` is absent in this worktree,
  so no graph update was applicable.

## Current status

Status: **done** — G0–G5 closed on `fix/483-stop-envelope` in draft PR #622.
Commits: `44671266` (task plan), `23d2236b` (G1 close), `e36a60f3` (G2
red-first tests), `65fc7a02` (G3 implementation), `afa641ae` (G4 docs), and the
G5 review-fix commit. Agent and Client analyzers are clean; all focused test
files pass one per process. No protocol/wire, backend, or file-size-ratchet
bound changed.


## Follow-ups

- Coordinator closes superseded draft PR #498 (`fix/483-stop-tool-duration`);
  its plan number 176 is abandoned in favor of 177.
- `HistoryHealer` legacy prose for orphaned unanswered calls remains outside
  this durable-terminal contract.
- Optional non-shell tile display of `duration_ms` is not part of this change;
  the phrase stays the visible output.
