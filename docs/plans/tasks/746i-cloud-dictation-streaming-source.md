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

- [ ] Record pinned wire evidence for Deepgram streaming (endpoint, auth,
      binary frame parameters, language, interim/final events, caps) with a
      source and revision before writing the adapter.
- [ ] Read the recognizer seam, the transcript events, 746h's source selection
      and the language field it exposes.

### G1 — Streaming adapter

- [ ] The adapter opens on the press, streams frames, maps interim and final
      results into the existing transcript events, and closes in order.
- [ ] First-audio timeout, duration cap and byte cap are enforced with visible
      terminal causes; a close during streaming leaks no socket and holds no
      lease.

### G2 — Source and language

- [ ] A streaming-capable provider declares transcription with streaming mode
      (a model fact); the page row shows the mode and the language on the same
      source choice.
- [ ] Failures leave the previously chosen source intact and never call another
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
