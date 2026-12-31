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

## Behaviour table (written before code)

Terms: `S` = pause threshold that ends a segment candidate, `M` = minimum speech
in a segment for a pause flush, `B` = kept break from a long pause, `F` = encoder
floor (448 mel frames = 8.96 s), `G` = live group ceiling (24 s). A **long pause**
is ≥ `S`; a **short pause** is < `S` and stays in the audio unchanged. The decoder
still appends its 0.5 s tail pad to every decoded group.

| Speech / pause pattern | Result |
|---|---|
| Silence only (no speech frame) | No segment emitted, no decode; leading and trailing silence is dropped. |
| Leading silence, then speech | Silence dropped; the segment starts at the first speech frame. |
| Speech, short pause (< `S`), speech | One open segment; the short pause stays in the audio; no boundary. |
| Speech ≥ `M`, segment ≥ `F`, then long pause (≥ `S`) | Flush at the pause: emit open audio + `B` of the pause, drop the rest; next speech starts a new segment. |
| Speech < `M`, segment ≥ `F`, then long pause | Short segment merges forward: keep `B` of the pause, drop the rest, continue the same segment when speech resumes. |
| Speech ≥ `M` or < `M`, segment < `F`, then long pause where dropped pause (pause − `B`) < `F` | Cost guard wins over `S` and `M`: merge forward, keep `B`, drop the rest. |
| Segment < `F`, then long pause where dropped pause ≥ `F` | Cost guard allows the flush: emit open audio + `B`, drop the rest (the dropped silence repays the floor). |
| Continuous speech, no pause ≥ `S`, below `G` | Never cut by the VAD; one open segment until a pause or finish. |
| Continuous speech reaching `G` | Emit one `G` group live while audio continues; the next sample continues the next group with no overlap and no gap (every frame once). |
| Continuous speech for five minutes | Only `G` groups emitted while speaking; no early VAD cut; only the remainder waits for Stop. |
| Finish / Stop after speech | Flush the remaining open segment once (trailing silence dropped); the padding path is unchanged. |
| Finish / Stop with no speech | No segment emitted; no final. |
| VAD model missing or shim lacks VAD symbols | Today's behaviour exactly: whole take buffered, one decode at Stop (`24 s` groups joined into one final), no trim, no live segments. |

## Evidence (filled by the implementation run)

- Pinned VAD asset: `kSileroWhisperVadFile` in `stt_catalog.dart` pins
  `ggml-silero-v6.2.0.bin` (885098 B) from
  `https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin`,
  sha256 `2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987`;
  the downloaded copy verified both size and digest and sits in
  `<Test Home 3>/models/stt/_shared/`. Shim exports
  `sanad_whisper_vad_load/free/reset/detect`; old branch
  `feat/voice02-native-intel` recorded read-only at `135bccd36` (2026-11-08,
  deferred Windows/Linux packaging work, not ported).
- Measured `S` / `M`: fixture `ar_batch_dictation_check.pcm` (77857 samples,
  4.87 s) yields 153 VAD windows: 4.74 s speech (148 windows) and a 0.16 s
  trailing pause (prob 0.005–1.000). Chosen `S` = 1.0 s (clears 0.5 s short
  breaks measured as one segment), `M` = 4.0 s (below the measured 4.74 s
  utterance), `B` = 1.0 s, `F` = 8.96 s, `G` = 24 s. VAD-only cost: 42 ms for
  29.2 s of audio (467142 samples).
- Queue headroom: 200 chunks × 100 ms = 20 s in `stt_engine.dart`. A 24 s
  group costs ~10.3 s on the N1 reference (Issue 420), leaving ~9.7 s (~97
  chunks) margin. Measured on M4 Mac Metal: the 24 s live group decoded in
  876 ms and the queued 5.1 s remainder in 364 ms (real test: 29.2 s take,
  `droppedChunks=0`).
- Measurements (M4 Mac, Metal, committed Arabic fixture; RTF = decode ms / audio
  ms; before = no-VAD buffered path, after = live VAD path):

  | Pattern | Before | After |
  |---|---|---|
  | long single pause (2 utterances + 4 s + 1 utterance, 18.6 s) | 1 final, 647 ms, RTF 0.035 | 2 finals (10.6 s + 4.7 s) before stop, 731 ms, RTF 0.039 |
  | short pauses only (3 utterances + 2×0.5 s, 15.6 s) | 1 final, 540 ms, RTF 0.035 | 1 final (15.5 s), 664 ms, RTF 0.043 |
  | continuous 29.2 s take | 1 final, 1143 ms, RTF 0.039 | 2 finals (24.0 s live + 5.1 s), 1240 ms, RTF 0.042 |
  | bursty 2 s speech × 5 with 2 s pauses (18 s) | 1 final, 902 ms, RTF 0.050 | 2 finals (12.1 s + 2.0 s), 879 ms, RTF 0.049 |

  The repeated-identical fixture is collapsed by whisper within one group, so
  the table compares decode cost and grouping, not word counts; N1 reference
  measurements and `sanad-dev ui` live word-boundary verification remain open.
- Builds: macOS arm64 runtime rebuilt from pinned whisper.cpp v1.9.5
  (`GGML_METAL=ON`, portable baseline) with VAD symbols and checksums updated in
  `agent/native/checksums.json`; `ensure_native_stt --verify` passes. Windows,
  Linux, and macOS x64 builds remain open (build scripts needed no change:
  whisper.cpp 1.9.5 builds the VAD source by default).
- Fallback: real test with no VAD model keeps one final at stop; shim missing
  VAD symbols sets `supportsVad=false` and logs `vad unavailable:
  missing_symbols` (inspected; no separate old-shim process test).
- Live gate: every emitted segment and final flush runs the existing crest gate
  and gain normalisation; a blocked segment emits nothing, so the gate still
  governs whether the take decodes (per-segment rather than once at session end,
  because decoding now happens before `finish`).
- Protocol merge: `plan/746-models-and-providers` (`cfd9ee063`) merged; every
  worker answer carries the take of its command, every live segment final
  carries the take of its audio, and cancel/reset clear the segmenter, Silero
  VAD state, carry frame and open phrase. Tests cover cancel mid-phrase then a
  new take with no old word, cancel during a live decode with the late final
  ignored, and Stop delivering every live segment in order.

## Gates

### G0 — Evidence and pinning

- [x] Pin the whisper.cpp 1.9.5 VAD entry points, `ggml-silero-v6.2.0.bin` (885
      KB, per Issue 420) and the existing model-store resolution
      (`stt_model_store.dart`, which resolves `silero_vad.onnx` for sherpa
      only); record the old branch status read-only.

### G1 — Segmenter

- [x] Pure segmenter: silence policy D4, flush rule D5, cost guard D6; measured
      `S` and `M` recorded in the task evidence.
- [x] Unit tests: continuous speech never split; a long pause flushes; a short
      segment merges forward; silence alone dropped; tail pad survives; guard
      wins over `S` and `M`.

### G2 — Live decoding and queue headroom

- [x] Each 24 s group decodes while speaking; `dictation_final` events carry
      increasing `seq`; the existing crest gate still decides decode-or-not for
      the session.
- [x] Worker queue headroom measured before release: 200 chunks ≈ 20 s of audio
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

- [x] `docs/technical/local_dictation.md` §"Batch and streaming" corrected: the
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
|---|---|---:|---:|---|---|
| Implementer | deepseek-v4.1-flash | ~65 | ~8 | focused test queue contention | 05:33–06:47 local wall ≈74 min; waiting from observed runner queue waits |

Estimate vs actual: time ~1h14m wall vs 6h estimate; lines ≈ +1,800 / −55
(production ~760, tests/new tests ~970, docs ~75) vs 560 estimate; weight 5;
review rounds 0. Open gates left unchecked: G3 Windows/macOS x64/Linux rebuilds
and missing-symbol process test, G4 N1 reference and `sanad-dev ui` live word
boundaries, G5 task move/`docs/llms.txt` per brief not to move the task file.
