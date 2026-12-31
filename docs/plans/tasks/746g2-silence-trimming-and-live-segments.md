---
title: "746g2: Silence trimming and live segments on the whisper.cpp path (Issue 420)"
parent_plan: docs/plans/746-models-and-providers.md
depends_on: "746g (capture, buffer and stop latch; phase 2, may run beside the base)"
base_branch: plan/746-models-and-providers
merge_into: plan/746-models-and-providers
size: M
weight: 5
estimate_time: 6h
estimate_lines: 560
estimate_rationale: "M by one VAD-driven segmenter, shim exports and live 24 s groups on the default whisper.cpp engine; weight 5 by the measured thresholds and platform rebuilds, under 8 because the wire contract and the Client need no change."
---

# 746g2 — Silence trimming and live segments on the whisper.cpp path

## Goal

Dictation on the shipped default Arabic model (`egy-whisper-turbo-ggml-q8` on
whisper.cpp) stops sending silence and stops waiting for release: Silero VAD of
the pinned whisper.cpp marks pauses, a pause flushes a `dictation_final` after
enough speech, silence is trimmed to a short natural break, and continuous
speech is decoded live in 24 s groups. Source: Issue 420 (D1–D8, worked example,
measurements). 746g is the owner's addition to that design.

## Locked decisions and scope (Issue 420, checked against this worktree)

- **Scope (D1):** the whisper.cpp path only; Gemini Live realtime and the sherpa
  streaming path are out. Today nothing decodes before release
  (`whispercpp_isolate.dart` `_audio` buffers the whole take; groups of
  `_maxGroupSamples = 24 * 16000` decode at stop).
- **Detector (D2):** Silero VAD built into the pinned whisper.cpp 1.9.5
  (`agent/tool/ensure_native_stt.dart` default version), driven from Dart
  through new shim and binding exports around
  `whisper_vad_detect_speech_no_reset` and `whisper_vad_probs`; the model
  `ggml-silero-v6.2.0.bin` resolves through the existing model store. The shim
  (`agent/native/whispercpp/sanad_whisper.c`) exposes only the load/free/ctx/run
  calls today and must gain the VAD surface; bindings live in
  `whispercpp_bindings.dart`.
- **Fallback (D3):** capability-gated; without the VAD model or exports the
  engine behaves exactly as today.
- **Silence policy (D4):** short pauses stay in the audio; a longer pause keeps
  about one second as a break and the rest is dropped; silence with no adjacent
  speech is dropped; the existing 0.5 s tail pad (`_tailPadSamples = 8000`) is
  unchanged.
- **Flush rule (D5):** flush the open take when a pause ≥ `S` closes a segment
  whose speech is ≥ `M` (initial candidates ≈1 s and ≈4 s, both measured); a
  short segment merges forward; continuous speech is never split by the VAD and
  is decoded in 24 s groups while the user speaks.
- **Cost guard (D6, overrides D5):** the encoder floor is 448 mel frames, about
  8.96 s (`agent/lib/infrastructure/stt/stt_decode_params.dart`). A segment
  below the floor flushes only when the pause it drops repays that floor, else
  it merges forward; the guard wins over `S` and `M`.
- **Contract (D7):** no wire change. `dictation_partial`/`dictation_final` with
  per-segment `seq` already exist and the Client replaces by `seq`
  (`dictation_state.dart`, `dictation_cubit.dart`). `SttEngine.finish()` stays
  session end, not a per-chunk decoder.
- **Footprint (D8):** no new package dependency and no installer growth; the
  native runtime is rebuilt for the targets that ship it.
- Check the old `feat/voice02-native-intel` branch read-only; never port it
  wholesale.

## Invariants

- Continuous speech is never cut by the VAD; the cost guard beats both
  thresholds.
- Silence with no adjacent speech is never encoded; the tail pad survives.
- Capability-gated degradation, never a failure.
- No audio or transcript text in logs.

## Gates

### G0 — Evidence and pinning

- [ ] Pin the whisper.cpp 1.9.5 VAD entry points, `ggml-silero-v6.2.0.bin` (885
      KB, per Issue 420) and the existing model-store resolution
      (`stt_model_store.dart`, which resolves `silero_vad.onnx` for sherpa
      only); record the old branch status read-only.

### G1 — Segmenter

- [ ] Pure segmenter: silence policy D4, flush rule D5, cost guard D6; measured
      `S` and `M` recorded in the task evidence.
- [ ] Unit tests: continuous speech never split; a long pause flushes; a short
      segment merges forward; silence alone dropped; tail pad survives; guard
      wins over `S` and `M`.

### G2 — Live decoding and queue headroom

- [ ] Each 24 s group decodes while speaking; `dictation_final` events carry
      increasing `seq`; the existing crest gate still decides decode-or-not for
      the session.
- [ ] Worker queue headroom measured before release: 200 chunks ≈ 20 s of audio
      (`stt_engine.dart`) against a 24 s group at about 10 s on the N1
      reference; record the margin or close it.

### G3 — Shim, rebuild and fallback

- [ ] Shim and bindings expose the VAD symbols; the native runtime is rebuilt
      for the shipping targets (`agent/tool/build_whispercpp.sh`, Windows
      PowerShell counterpart).
- [ ] Missing model or symbol falls back to today's behavior unchanged.
- [ ] No new dependency; installer size unchanged.

### G4 — Measurements and live evidence

- [ ] Before/after RTF on the same fixtures for four patterns — long single
      pause, short pauses only, continuous long take, bursty short speech — on
      Mac (Metal) and the N1 CPU reference.
- [ ] Live through `sanad-dev ui`: text appears during recording without
      duplicates; Arabic and English boundary checks lose and repeat no word.
- [ ] Streaming models unchanged on direct and relayed paths.

### G5 — Documentation correction and close

- [ ] `docs/technical/local_dictation.md` §"Batch and streaming" corrected: the
      silence-trimmed batch sentence is true for sherpa only, not for the
      default whisper.cpp path; document the VAD, thresholds, guard and live
      groups.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Success test scenario

1. One 80 s take shaped like Issue 420's worked example: segments flush at the
   pauses with about one second of silence each, the dead stretches never
   reach the model, the continuous tail decodes in 24 s groups while speaking,
   and only the last group waits for release.
2. A continuous five-minute speech has no VAD cut and the cost guard never
   splits a segment early.
3. With the VAD model removed, the same take behaves exactly as today.
4. The four-pattern measurement table is recorded with before and after values.

## Definition of Done

- `fvm dart analyze` clean in `agent/`; focused tests green through
  `sanad-dev test`; size-ratchet guards green.
- Measurements, queue-headroom number and final `S`/`M` are recorded.
- Graphify refreshed when the pinned tool is current.
- Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
