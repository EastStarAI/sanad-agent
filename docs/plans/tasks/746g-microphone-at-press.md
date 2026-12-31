---
title: "746g: Microphone opens at the press (Client capture and Agent buffer)"
parent_plan: docs/plans/746-models-and-providers.md
depends_on: "none (phase 2, first priority; may run beside phase 1 BASE)"
base_branch: plan/746-models-and-providers
merge_into: plan/746-models-and-providers
size: M
weight: 5
estimate_time: 5h
estimate_lines: 420
estimate_rationale: "M by the Client capture gate, the Agent pre-session buffer and the stop latch across connect and load; weight 5 by the cold-start and loss boundaries, under 8 because the decoder, silence policy and live groups stay in 746g2."
---

# 746g — Microphone opens at the press

## Goal

Pressing the microphone starts capture at once while the model loads in the
background; the first words are kept, and stopping at any moment still ends in
one transcript of what was said. This is the owner's addition to Issue 420,
reversing that Issue's "no Client-side capture change" non-goal. Silence
trimming and live segments are 746g2; this slice alone already keeps the speech
that arrives before the recognizer exists.

## Locked decisions and scope

- Verified today: the Client waits for `dictation_ready` before capturing
  (`client/lib/features/dictation/presentation/bloc/dictation_cubit.dart`,
  the `start` comment and `dictation_ready` handling); the Agent buffers
  pre-session audio in a 4 MiB FIFO (`agent/lib/infrastructure/stt/dictation_audio_buffer.dart`,
  `dictation_service.dart`) and flushes it after `session.start()`; the loaded
  model stays warm five minutes (`stt_settings.dart:259`).
- Capture opens at the press. The recording surface shows at once with a small
  loading mark until the recognizer is ready.
- Stop is latched through connect and load: a stop that arrives before the
  transport, session or recognizer exists still yields one transcript of what
  was buffered, then drains once and releases the microphone and the lease.
- Explicit disconnect, microphone denial, missing model, busy engine and load
  failure each surface a visible cause.
- Overflow is reported at every queue — Client capture, transport, the 4 MiB
  pre-session buffer and the engine queue (200 chunks, `stt_engine.dart`) —
  never dropped silently.
- No silence trimming, no live group decoding and no catalog or cloud change
  here.

## Invariants

- Dictation starts only from the user's press and never asks.
- No audio or transcript text in logs (codes, counts and durations only).
- One session and one engine lease; a closed or cancelled channel releases both.
- A missing/busy model or failed load leaves no orphan session holding the lease.

## Finish ordering behaviour

Review 1216 blocker 2: a Stop that reaches the engine while admitted frames
still wait behind a busy worker must not post `finish` ahead of them.

| State at Stop | What must happen |
|---|---|
| queue empty, worker idle | finish at once, as today |
| queue holds frames, worker busy | every admitted frame first, in order, then finish; all of it in the text of this take |
| queue overflowed before | the kept frames first, then finish; lost_chunks reported as today |
| cancel while finish waits | no text, queue cleared, next take clean |
| worker error or dispose while finish waits | the wait ends with that error, nothing hangs |
| worker never becomes idle | the wait is bounded by one named duration and ends with the existing failure path |
| a second take right after | gets none of the first take's audio |

## Gates

### G0 — Discovery

- [x] Read the dictation cubit, `dictation_service.dart`, `dictation_session.dart`
      (first-audio watchdog and `_stop`), `stt_engine.dart`, `whispercpp_isolate.dart`
      (`_audio` buffers the take) and `stt_settings.dart`.

### G1 — Client capture at the press

- [x] Capture starts immediately after the press and streams while the
      recognizer loads; the `dictation_ready` capture gate is gone.
- [x] The recording surface appears at once with a loading mark; microphone
      denial and explicit stop/cancel/disconnect end cleanly.

### G2 — Agent buffer and stop latch

- [x] Audio arriving before the transport, session or recognizer exists is
      buffered and delivered to the first decode.
- [x] A stop before readiness is latched: the buffered speech is decoded once,
      then the microphone and the lease are released once.
- [x] Missing/busy model and load failure surface their cause and release the
      lease.

### G3 — Overflow and tests

- [x] Overflow at each queue in the path reports a visible cause; a take longer
      than the buffer states its bound rather than dropping silently.
- [x] Offline tests cover press-to-capture, stop before ready, drain-once,
      overflow, denial, missing/busy/load failure and the zero-audio watchdog.
- [ ] Live evidence on a cold model: the first word spoken right after the press
      is in the text; a stop before ready yields one transcript; the microphone
      and lease are released.
- Deferred after merge (review round 1 findings 6, 9, 11; no 746g change): mobile backgrounding does not stop/cancel DictationCubit; cancel/restart while the first transport resolution is pending can write a stale transport; whisper.cpp past five minutes drops samples without reporting dropped chunks.
- Deferred after merge (review round 3 blocker 1; no 746g change): a stalled start or worker-port handshake retains the sole lease until the start returns or times out, so a retry inside the recovery budget can still receive `dictation_busy`.

### G4 — Close

- [x] `docs/technical/local_dictation.md` updated for the press-time capture.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Success test scenario

1. With the model not loaded, press the microphone and speak immediately: the
   recording surface shows at once and the first words appear in the transcript.
2. Press, speak one sentence, then stop before the recognizer is ready: the
   sentence is transcribed once and the microphone is released.
3. Deny the microphone, then request a missing model: each shows its cause and
   leaves no session running.
4. Fill the pre-session buffer past its capacity during load: the cause is
   visible and nothing is dropped silently.

## Definition of Done

- `fvm dart analyze` clean in `agent/`, `fvm flutter analyze` clean in
  `client/`; focused tests green through `sanad-dev test`; size-ratchet guards
  green.
- No decoder, catalog, cloud or segmentation change.
- Graphify refreshed when the pinned tool is current.
- Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
