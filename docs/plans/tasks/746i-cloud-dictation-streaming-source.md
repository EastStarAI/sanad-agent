---
title: "746i: Cloud dictation, streaming transcription source (Deepgram only)"
parent_plan: docs/plans/746-models-and-providers.md
depends_on: "746h (cloud source selection and recognizer seam)"
base_branch: plan/746-models-and-providers
merge_into: plan/746-models-and-providers
size: M
weight: 5
estimate_time: 4h
estimate_lines: 480
estimate_rationale: "M by one vendor streaming adapter with its own transport and event mapping plus an explicit language on the existing source choice; weight 5 by the live audio stream and its socket and teardown boundaries, under 8 because selection and the seam already exist."
---

# 746i — Cloud dictation, streaming transcription source

## Goal

Genuine streaming cloud transcription for one vendor whose wire is its own
(Deepgram `/v1/listen` over WebSocket): frames in, interim and final text out on
the same transcript events, with an explicit language (including Arabic
`ar-EG`) on the source choice that 746h added. Nothing else is bound here.

## Locked decisions and scope

- Only Deepgram is bound in this task; no shared "streaming protocol" is
  assumed. Endpoint, auth, frame parameters, language field, interim/final
  events and caps come from pinned wire evidence recorded before
  implementation.
- The streaming recognizer sits behind the same seam as 746g/746h; the explicit
  language rides on the existing source choice (no second selector).
- Audio leaves only on the press; a failure shows its cause and never rewrites
  the chosen source or falls back to the internal, batch or another provider.

## Invariants

- No audio before the press; no background connection.
- A streaming session closes in order and releases the single lease; one
  session at a time.
- Session duration and byte caps bound every stream and end it with a visible
  cause.
- Audio, partial and final text never enter logs.
- Credentials stay in the existing secret owner.

## Gates

### G0 — Evidence

- [x] Record pinned wire evidence for Deepgram streaming (endpoint, auth,
      binary frame parameters, language, interim/final events, caps) with a
      source and revision before writing the adapter.
- [ ] Read the recognizer seam, the transcript events, 746h's source selection
      and the language field it exposes.

Deepgram hosted Listen v1, checked 2026-12-31 (revision
`subpackage_listen/v1.listen.v1`):

- [Streaming reference](https://developers.deepgram.com/reference/speech-to-text/listen-streaming):
  `wss://api.deepgram.com/v1/listen`, `Authorization: Token <API key>`;
  binary raw signed PCM16 LE, `encoding=linear16&sample_rate=16000&channels=1`,
  `interim_results=true`, explicit `model` and `language`. For `Results`, read
  `channel.alternatives[0].transcript`; `is_final` commits a segment, not
  `speech_final` (endpoint). Duration is seconds.
- [Model table](https://developers.deepgram.com/docs/models-languages-overview):
  Nova-3 monolingual includes `ar-EG`, `ar`, `en` and `en-US`; preserve the tag.
- [KeepAlive](https://developers.deepgram.com/docs/audio-keep-alive): send text
  `{"type":"KeepAlive"}` every 3–5 s; hosted idle limits approximately 12 s
  without any frame or 30 s without audio or `KeepAlive` even if WebSocket
  pings are sent. [CloseStream](https://developers.deepgram.com/docs/close-stream):
  text `{"type":"CloseStream"}` flushes remaining results before Metadata and close.
- The reference gives no take byte ceiling. Sanad bounds one press to 15 s
  awaiting audio, 5 min elapsed and 9,600,000 bytes (300 × 16,000 × 2),
  independent of vendor quotas.

- Cheap key check for the Add-provider connection (task 1277), checked
  2026-12-31: [List projects](https://developers.deepgram.com/reference/manage/projects/list)
  — `GET https://api.deepgram.com/v1/projects` with
  `Authorization: Token <API key>` retrieves the projects associated with
  the key; no audio is sent. A key is created at
  `https://console.deepgram.com/api-keys` (reachable 2026-12-31).

`SttEngine.ready` replays readiness; Sherpa partials reuse the zero-based
segment index until a final advances it. 746h describes the source but its
selector is not present on this base; model, language and credential come
from the caller. Current: G1 verified by `agent/test/stt/deepgram_stt_engine_test.dart`
(loopback, including cancel during Stop). Remaining: inspect the actual 746h
fields when available, then G2 and G3.

### G1 — Streaming adapter

- [x] The adapter opens on the press, streams frames, maps interim and final
      results into the existing transcript events, and closes in order.
- [x] First-audio timeout, duration cap and byte cap are enforced with visible
      terminal causes; a close during streaming leaks no socket and holds no
      lease.

### G2 — Source and language

- [x] A streaming-capable provider declares transcription with streaming mode
      (a model fact); the page row shows the mode and the language on the same
      source choice.
- [x] Failures leave the previously chosen source intact and never call another
      provider.

### G3 — Evidence and close

- [ ] Tests: frame/config fixture, partial then final mapping, caps, ordered
      teardown, no-fallback failure, logs carry counts only.
- [ ] Live with the owner's Deepgram key in `ar-EG` and English: real partials
      and finals; a refused key shows the auth cause.
- [ ] `docs/technical/local_dictation.md` and
      `docs/technical/provider_protocol.md` updated.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Success test scenario

1. Select the streaming provider with language `ar-EG` and press: partial text
   appears while speaking and a final closes the utterance.
2. Change the language to English on the same source choice and press: the next
   utterance is transcribed in English.
3. Cut the network mid-stream: a visible cause appears, the session ends clean,
   the chosen source stays, and no other provider is called.

## Definition of Done

- `fvm dart analyze` clean in `agent/`, `fvm flutter analyze` clean in `client/`;
  focused tests green through `sanad-dev test`; size-ratchet guards green.
- No new dependency; no new permission or setting.
- Graphify refreshed when the pinned tool is current.
- Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
