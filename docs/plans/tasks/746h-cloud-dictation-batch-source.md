---
title: "746h: Cloud dictation, batch transcription source (one Groq slice)"
parent_plan: docs/plans/746-models-and-providers.md
depends_on: "746a, 746b, 746g, 746g2 (base and the press-to-capture with live segments)"
base_branch: plan/746-models-and-providers
merge_into: plan/746-models-and-providers
size: M
weight: 5
estimate_time: 4h
estimate_lines: 500
estimate_rationale: "M by one OpenAI-compatible multipart recognizer behind the existing seam and the source selection on the page; weight 5 by audio leaving only on a press and never switching source, under 8 because segmentation, session and insert already exist."
---

# 746h — Cloud dictation, batch transcription source

## Goal

The transcription task can use a cloud provider over the one standardized batch
wire — multipart `POST /v1/audio/transcriptions` — with one Groq slice in this
task. The chosen source is visible with its provider and place **before** the
press, audio leaves only on the press, and no failure rewrites the chosen source
or falls back.

## Locked decisions and scope

- Reuse the recognizer seam (`agent/lib/infrastructure/stt/stt_engine.dart`)
  and the segmentation from 746g2 behind the same session, lease, caps and
  transcript events.
- Source selection belongs here: the transcription task's current provider on
  the page chooses between the built-in Sanad model and a cloud provider; the
  internal model remains the default and stays installed.
- One Groq slice is bound and proven now. A custom or OpenAI batch option is not
  selectable in 746c before its wire ships, and is not advertised without its
  own gate.
- A listed-but-unentitled model or key produces a sanitized error and leaves
  settings alone.
- Provider limits (file size, minimum billed duration) come from pinned
  evidence; an unproven limit is an open point, not a number.

## Evidence — Groq batch wire (pinned 2026-12-31)

Official documentation read on 2026-12-31:
- https://console.groq.com/docs/speech-to-text (endpoint, request fields, limits)
- https://console.groq.com/docs/model/whisper-large-v3-turbo (model card, 100 MB)
- https://console.groq.com/docs/errors (HTTP status meanings)
- https://console.groq.com/docs/rate-limits (limit families)

| Fact | Pinned value |
|---|---|
| Endpoint | `POST https://api.groq.com/openai/v1/audio/transcriptions` |
| Auth | `Authorization: Bearer <API key>` |
| Multipart fields | `file` (required upload), `model` (required), `language` (optional, ISO-639-1, e.g. `en`, `tr`), `response_format` (`json` default, `verbose_json`, `text`), `temperature` (0–1, default 0), `prompt`, `timestamp_granularities[]` |
| Models | `whisper-large-v3-turbo`, `whisper-large-v3` (both multilingual) |
| Response (`json`) | JSON object whose `text` field is the transcript |
| Max file size | 25 MB free tier, 100 MB dev tier (`whisper-large-v3-turbo` card: 100 MB) |
| Min file length | 0.01 s |
| Minimum billed length | 10 s (shorter requests still bill 10 s) |
| Accepted formats | `flac`, `mp3`, `mp4`, `mpeg`, `mpga`, `m4a`, `ogg`, `wav`, `webm`; docs advise WAV for lower latency and 16 kHz mono ("downsample audio to 16KHz mono") |
| Error statuses | 400 bad request, 401 unauthorized, 403 forbidden, 404 not found, 413 request entity too large, 422 unprocessable, 429 too many requests, 500/502/503 server errors |
| Rate limits | organization-level RPM/RPD/ASH/ASD; exact values per account on the Limits page |

Open points recorded, not chosen as numbers: the account's tier (the build
enforces the lower 25 MB bound, which both tiers accept); the account's exact
rate limits (a 429 is surfaced as its own cause, never retried).

## Invariants

- No audio leaves without the press; no background upload.
- A cloud failure shows its cause and never rewrites the chosen source, never
  falls back to the internal model or another provider.
- No hidden transcode or size change; a refusal states why.
- Audio and transcript never enter logs; the key never enters logs or snapshots.

## Gates

### G0 — Evidence and discovery

- [x] Pin the Groq batch wire evidence (endpoint, auth, response shape, size and
      duration limits, language parameter) before writing the adapter.
- [x] Read the recognizer seam, 746g2's segmenter, the transcript events and the
      transcription projection from 746a/746b.

### G1 — Cloud batch recognizer

- [x] A batch cloud recognizer behind the existing seam sends one multipart
      request per closed segment with the instance credential and language and
      maps the response into the existing transcript events.
- [x] Typed, sanitized errors cover missing key, auth, quota, too large,
      timeout and unreadable response; over-limit segments are refused with a
      reason and nothing is sent.

### G2 — Source selection and page truth

- [ ] Choosing a cloud transcription provider sets the transcription task's
      current provider and shows provider and place before the press; switching
      back restores the internal model with no reinstall.
- [x] Only the Groq slice is offered; custom/OpenAI batch stays unselectable.

> Agent part landed (2026-12-31, branch `feat/1231-groq-dictation`):
> `DictationSourceStore` owns `<Sanad Home>/models/stt/dictation-source.json`;
> `stt_status.source` and the settings snapshot `dictation.source` carry
> `source` (`internal`|`cloud`), `provider_id`, `provider_name`, `place`
> (`inside_sanad`|`cloud`), `mode` (`batch`|`streaming`), `language`.
> `DictationService.selectCloudTranscriptionSource` /
> `selectInternalTranscriptionSource` write the choice; the session runs the
> cloud recognizer (cloud readiness needs no local install, no local engine
> load, no warm residency) and refuses `custom`, `openai` and streaming mode
> with `unsupported_source`, an unknown connection with `source_not_found`.
> The `groq` template is declared in `ProviderRegistry` (`https://api.groq.com/openai/v1`,
> API key required, abilities `chat` and `transcription`), so a real Groq
> connection can be created with an API key and bound as the source. A cloud
> engine is never warm-reused, and a cancel during an upload aborts the request
> at once; the abandoned take's late text never enters the next take (tests in
> `test/stt/groq_transcription_test.dart` and
> `test/stt/dictation_cloud_session_test.dart`).
> The source file is written atomically (temp file then rename); an invalid or
> unreadable file reports `source_invalid` / `source_unreadable` in status and
> at start, and neither engine runs until the user chooses again. The existing
> `select` command for a local model clears the stored cloud choice. The HTTP
> transport follows no redirect and bounds every answer to 1 MiB.
> The Client page still owes the wire command calling those two methods and the
> row showing those six fields before the press.
> Client page (card 759): showing the source before the press and requiring
> `start` to match the source the caller saw belongs to that card, so a stale
> or unaware Client cannot start a cloud take from a local-only view.
>
> Wire landed (2026-12-31, branch `feat/1264-source-choice`, card 762): the
> dictation command `selectTranscriptionSource` calls the two `select*`
> methods — fields `source` (`cloud`|`internal`), `provider_id` (cloud),
> optional `mode`/`language` — answers `stt_status` (new `source` projection)
> and broadcasts it to every attached channel of the device; refusals keep
> `source_not_found` / `unsupported_source` (a missing key still surfaces on
> the take as `missing_key`). Support is announced positively as capability
> `supports_dictation_source_selection: true`. `start` carries the additive
> optional `source` + `provider_id`: under a cloud source a missing or
> different pair is refused `source_changed` with the current projection in
> the error's `source`, sending nothing; internal without the fields works
> as before. A cloud failure is terminal. Remaining for card 801: the row
> showing the six fields before the press and sending those two fields on
> `start`.

### G3 — Evidence and close

- [x] Fake-transport tests: nothing before the press; one request per segment;
      refusal cases send nothing; no fallback or rewrite on failure; logs carry
      counts only; fresh install stays internal.
- [ ] Live with the owner's Groq key: a press yields finals with no local model
      load; a refused key shows the auth cause and no fallback.
- [x] `docs/technical/local_dictation.md` and
      `docs/technical/provider_protocol.md` updated.
- [ ] Task file moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Success test scenario

1. Fresh install: transcription is internal and no cloud request occurs.
2. Pick Groq in the transcription task row and press: provider and place were
   visible before the press, the take yields segment finals, and no internal
   model load happens.
3. Revoke the key and press: a visible auth cause appears and no audio reaches
   the internal model or another provider; the chosen source is unchanged.
4. Switch back to the internal provider: the installed model works with no
   reinstall.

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
