---
title: "Task 176 — Stop-class tool result duration envelope"
issue: "https://github.com/EastStarAI/sanad-agent/issues/483"
status: in_review
priority: high
scope: "Agent durable tool terminal record, stop terminalization history/gateway content, recovery restorer content, late-result isolation, focused tests, and documentation"
---

## Goal

Make every Stop-class tool result carry the elapsed time the model is missing:
a cancelled or interrupted `shell_execute` result must reach the model as
`{isError, output, duration_ms, terminal_reason}`, with `output` still holding
the canonical phrase, instead of the bare string `Command cancelled by user.`

## Locked decisions

1. **One serializer, one shape.** `ToolTerminalRecord.toResultEnvelope()` is the
   only producer of the envelope, and `resultContent` is its serialized form.
   Keys are exactly the ones `DirectExecutionBackend.finishWith` and
   `ShellExecuteTool._refusal` already emit: `isError`, `output`, `duration_ms`,
   `terminal_reason`. No new wire field and no new protocol message.
2. **Both Stop classes, one vocabulary.** `cancelled` reports
   `terminal_reason: cancelled_by_user`; `interrupted` reports
   `daemon_interrupted` and keeps its partial output in `output`.
3. **Every write site uses it.** The durable checkpoint `result`
   (`toCheckpointOutput`), the committed history message content
   (`ToolTerminalizationService`), the gateway message content
   (`SessionStopCoordinator`), the restart-recovery history message
   (`SessionRecoveryRestorer`), and late-result isolation
   (`ToolExecutionCoordinator._lockedCancelledResult`) all read the serializer,
   so one event cannot have two shapes.
4. **The inverse lives with it.** `fromCheckpointOutput` restores `output` as the
   record message for a Stop-class record, so a restart neither loses the phrase
   nor the duration. Older plain-string records still restore unchanged.
5. **Duration is durable, not observed.** `duration_ms` is
   `terminal_at - started_at` in whole milliseconds, and `started_at` already
   comes from durable `metadata['tool_started_at'][toolCallId]` on both the Stop
   and the recovery path, so it survives a daemon restart.
6. **Nothing else moves.** Every other terminal status keeps its plain message
   shape, the phrase text is untouched, no prose is appended, no client parser
   is added, and the client only receives the same `tool_result.output` string it
   already renders.

## Gates

### G0 — Serializer and inverse

- [x] Add `toResultEnvelope` / `resultContent` / `durationMs` / `terminalReason`
      to `agent/lib/engine/runtime/tool_terminal_record.dart`.
- [x] Invert the envelope in `fromCheckpointOutput`, gated to the two Stop-class
      statuses so an ordinary JSON tool payload is never re-read as an envelope.

### G1 — Write sites

- [x] Durable checkpoint `result` and committed history content.
- [x] Gateway message content in `SessionStopCoordinator`.
- [x] Restart-recovery history content (durable `startedAt` was already passed).
- [x] Late-result isolation adopts the same serializer.

### G2 — Verification

- [x] `fvm dart analyze` clean in `agent/`.
- [x] Checkpoint output, history fixture, cancellation, and neighbouring
      engine/runtime suites updated and green.
- [x] Negative proof: reverting the change fails the new assertions.

## Out of scope

- Message/text changes, elapsed-time prose, client rendering, transport or
  protocol changes, and the protected execution backend (its refusal envelope
  already carries the same keys).
