---
title: "Local Dictation"
description: "In-process speech-to-text dictation: ownership boundary, transport, event contract, model catalog and lifecycle, platform gate."
---

# Local Dictation

Dictation turns the microphone into text in the composer without sending audio
anywhere. Recognition runs **inside the agent daemon**; the Flutter client only
captures PCM and displays the transcript.

## Ownership boundary

| Concern | Owner |
|---|---|
| Microphone capture, insertion at the caret, draft preservation | `client/lib/features/dictation/` |
| Transport (WebSocket), command handling, channel lifecycle, session lifecycle | `agent/lib/infrastructure/stt/dictation_service.dart`, `dictation_connection.dart` |
| Pre-session microphone buffer (frames captured while the model loads) | `agent/lib/infrastructure/stt/dictation_audio_buffer.dart` |
| Recognition runtime (native, in-process) | `agent/lib/infrastructure/stt/stt_engine.dart` + worker isolate |
| Model catalog, download, checksum, activation | `agent/lib/infrastructure/stt/stt_catalog.dart`, `stt_model_store.dart` |

The resumable transfer (`Range` resume, retry budget, hash while writing) and the
free-space guard live in `agent/lib/infrastructure/stt/artifact_transfer.dart`
and serve dictation and the Egyptian voice package alike; the model store owns
only what is a dictation model (several artifacts, the shared VAD assets, the
selection, the resolution).

Two rules hold the boundary:

- The client never imports a recognizer and never depends on a model format. A
  test fails the build if the client project gains an STT dependency.
- The daemon never imports Flutter in dictation code, and no sidecar, CLI or
  local HTTP server is spawned: the runtime is a native binding in the daemon
  process.

## Transport and event contract

The client opens `ws://127.0.0.1:<port>/ws?type=dictation` on the local gateway
(authenticated with the owner-only local credential). Binary frames are 16 kHz
mono PCM16 little-endian audio; text frames are JSON commands.

Commands (client → daemon): `start`, `stop`, `cancel`, `status`, `install`,
`cancelInstall`, `select`, `selectTranscriptionSource`, `deleteModel`,
`prepareRuntime`.

Events (daemon → client):

| Event | Payload | Meaning |
|---|---|---|
| `stt_status` | `selected`, `models[]`, `supports_dictation`, `reason`, `install?` | Catalog, install truth, readiness |
| `dictation_ready` | `model_id`, `load_ms` | Recognizer loaded, audio accepted |
| `dictation_partial` | `seq`, `text` | Streaming only: open segment, replaced in place |
| `dictation_final` | `seq`, `text`, `audio_ms`, `decode_ms` | Terminal text of segment `seq` |
| `dictation_done` | `segments`, `dropped_chunks`, `lost_chunks` | Session drained; nothing follows. `dropped_chunks` is the legacy dropped/duplicate total; `lost_chunks` is real lost audio |
| `stt_download_progress` | `model_id`, `received_bytes`, `total_bytes`, `phase`, `bytes_per_second` | Coalesced install progress; `phase` is `downloading`, `verifying`, or `activating` |
| `dictation_error` | `code`, `reason`, `message` | Typed failure; no text is fabricated |

`seq` is the replacement key: a partial and its final share the same `seq`, so
the composer replaces the partial instead of appending, and no text is
duplicated. The transcript is inserted at the caret captured at session start;
typing during a session preserves the user's text and only the dictation-owned
range is rewritten.

Nothing logs audio or transcript text. The daemon logs metadata only: session
start, drain, and `audio_ms`/`decode_ms` per final.

### Press-time capture, buffering, and overflow

Capture opens at the press, before the transport and recognizer exist. On
phones the recorder first waits for any pending [read-aloud audio cleanup](read_aloud.md):
`dictation_ready` no longer gates recording. While `preparing`, the composer
shows the recording surface (live meter plus a small loading mark,
`dictation_loading_mark`) and the mic control is already Stop; `dictation_ready`
only clears the loading mark and moves the session to `listening`.

Every queue on the path is bounded, and an overflow names its cause instead of
dropping silently:

- **Client capture queue:** frames captured before `start` leaves the transport
  wait in a FIFO bounded at 4 MiB (about two minutes of 16 kHz mono PCM16LE).
  Overflow stops capture, resets the session with `audio_overflow`, and shows
  the localized loss notice. A stop arriving before the transport or `start`
  exists is latched and sent after `dictation_ready` with the queued frames, so
  buffered speech is delivered before the stop; this Client-side hold works with
  every Agent version, including one that ignores `stop` before the session.
  The held wait is bounded by `DictationCubit.preReadyStopTimeout` (75 s, just
  past the Agent's 60 s load limit): when it expires before ready, the Client
  sends `cancel`, closes the session on both sides, returns to idle, and shows a
  load-timeout cause; a ready arriving in time replaces that timer with the
  ordinary stop timeout.
- **Agent pre-session buffer:** `dictation_connection.dart` buffers incoming
  frames before `session.start()` in the same 4 MiB bound. A full buffer keeps
  the buffered take and transcribes it; frames that do not fit are counted as
  lost chunks (logging only byte counts and the limit) and never throw the
  session away. Before handing the take to the engine, the connection joins it
  into bounded 64 KiB frames, so even a 4 MiB take (at most 64 frames) cannot
  overflow the engine's 200-chunk queue; order is kept and live audio follows
  the flushed take. A stop that arrives before the recognizer is ready is
  latched; once ready, the buffered take flushes into the session and the stop
  is delivered once, so the session drains once and releases the microphone and
  lease. Missing/busy model, load failure and cancel clear the latch and buffer,
  publish their typed cause, release the lease, and close the transport so the
  hosted relay's next press is never answered `dictation_busy`.
- **Engine queue:** the engine queue holds 200 chunks; drops are counted as real
  loss and reach the client in `dictation_done.lost_chunks`. The Client surfaces
  the localized loss notice (`Some audio was lost, so the text may be
  incomplete.`) while keeping the transcript instead of `no_speech`. Hosted
  relay duplicate frames also count in the legacy `dropped_chunks` metric, but
  they are no loss and never surface a notice. A transport refusal at its own
  bound keeps `session_limit` as its typed cause. While `finish` waits on a
  busy worker, every admitted frame crosses the worker protocol and is
  acknowledged `idle` in queue order before `finish` is posted; an empty queue
  on an idle worker posts at once. Cancel clears the queue and settles the wait
  without posting `finish`; worker error, exit, or dispose ends the wait with
  that error; a worker that never becomes idle is bounded by
  `SherpaSttEngine.defaultFinishTimeout` (300 s). **Takes are numbered:**
  every engine command carries the current take number and both workers (and
  the stub) copy it onto every answer; the engine ignores every answer whose
  take is not the present one — idle included — so no stale acknowledgement
  can release a frame or publish an abandoned take's words. The control idle
  for init/cancel/reset never releases an audio slot, even on the same take.
  Cancel and reset start a new take at once (busy, queue and finish wait clear
  immediately;
  FIFO ordering needs no wait for an old idle), and an error answering a
  cancel/reset retires the engine. Cancel and reset clear each worker's pending
  audio: sherpa batch resets its VAD, and the whisper.cpp live VAD path resets
  its Silero state, open segmenter phrase, and carry frame, so speech still
  inside either never reaches the next take. Every live segment final carries
  the take of the audio it came from. A
  cancel command — or the channel closing — while a Stop drain is still
  pending interrupts it exactly once: the session races its finish wait
  against the interruption, cancels the engine best-effort, suppresses late
  output, and keeps the original termination as the single teardown (a
  throwing cancel or finish still tears down exactly once). A cancel that
  lands after the drain has settled does not touch the engine. **Warm reuse
  is earned, not assumed:** `warmReusable` is a getter on the `SttEngine`
  interface (true until invalidated in the base implementation), and the
  session calls `invalidateWarmReuse()` when a finish fails or has not
  settled by the interruption. An engine whose finish ended by error, crash
  or timeout (`finish_timeout`, also published as the typed
  `dictation_error`), or whose long native decode was still running when a
  cancel arrived, is retired and never parked warm. Its dispose waits for
  the worker's `closed` — sent only after the native free — without any
  isolate kill (cap: the finish timeout), detached from the lease in a
  serialized retiree chain: at most one retiree frees at a time, and a press
  that would load a third model waits for the chain first. The cap bounds
  this wait, not memory residency if a native call never returns. That busy worker
  cannot abandon a synchronous native decode mid-call: its cancel/dispose
  messages queue behind the decode, and its late final/done carry the old
  take and are ignored, while the next take proceeds on a fresh engine. A
  successful finish and a healthy cancel (none posted behind a decode) keep
  the warm engine, and with warming disabled (`model_idle_minutes: 0`) the
  lease is freed without waiting for the dispose, which uses the same
  serialized cleanup path.

### Session lifetime

A session is bounded from both ends, and each bound answers a different question:

- **Audio arrived, then stopped:** the session runs until `maxSessionDuration`
  (10 minutes), checked on every frame, and closes with `session_limit`. Silence
  during an open, speaking session is legitimate — the user may be thinking — so
  it never shortens a session.
- **No audio ever arrived:** `start()` arms `firstAudioTimeout` (15 seconds, a
  named constant beside `maxSessionDuration`) and the first frame disarms it.
  On expiry the daemon logs `audio_ms=0` and the model it was loading, then calls
  `_stop(drain: false)`. A streaming cloud take additionally reports the typed
  `first_audio_timeout` cause to the user (the connection opts in from the
  snapshotted streaming target); local and batch takes keep the silent
  closure. The bound is injectable through the service/connection so the
  real channel path can prove it without waiting out 15 seconds.

The second bound exists because the dictation lease is daemon-wide: a producer
that vanished between the claim command and its first packet held the only engine
until the Gateway's route TTL released it — five minutes in the live run, during
which every other press was refused with `dictation_busy`. The window keys on
**zero frames ever**, so it never fires for a user who is simply quiet.

The Agent is not the only side that cleans up. A Client that abandons a route ends
it with the ordered `dictation_end{reason: cancelled}`, which ends the daemon
session and releases the Gateway's route. The command path cannot do it: a
`dictation` command `op: cancel` is refused with `invalid_request` by design, so a
Client that relied on it released nothing and left the Gateway holding the device
for its whole idle TTL.

That end is sent **even when the route already failed**, because the two sides
release on different clocks: the watchdog below frees the daemon in 15 s, while a
route the Gateway never saw a frame on lives for 60 s. A Client that skipped the
end after a local refusal therefore left every press on every client answered
`busy` for a minute after a single failed one. The packet costs nothing when the
route is already gone, and a Client sends it at most once per session.

### Leaving a session

Every session exit settles the state before cleanup. `DictationCubit.abort()` is
synchronous and keeps the composer text: it bumps the take token, cancels the
stop timer, clears session flags, resets the meter range, smoother, throttle,
and notifier, emits idle (`discardText: false`, `awaitingSend: false`, no
error), resolves `stopAndWait`/`sendWhenSettled` as
not-sent, and runs cleanup behind the call (cancel/close transport, cancel audio
subscription); recorder release is queued through the recorder gate and never
waits the state. `cancel()` is the same exit with `discardText: true`; red Stop
emits `finalizing` synchronously and returns, keeping its wait for the last words
and its 75 s pre-ready / 240 s stop bounds. Its physical stop, recorder drain
(`drainTimeout`, 800 ms), and daemon `stop` run behind that state; socket close
and subscription cancellation remain bounded by `cleanupTimeout` (2 s).

The take token invalidates late answers of an old take: daemon events, stop
timers, resolver/transport replies, and recorder callbacks check the token (or
transport/event generation) and never emit, reset, or close a newer take. One
recorder is shared across takes and owned by `DictationRecorderGate`
(`client/lib/features/dictation/domain/dictation_recorder_gate.dart`). The gate
serializes every open, stop,
and dispose through their real platform completion; a timed-out UI wait never
marks a physical operation finished. An abandoned opening stops the recorder as
soon as it resolves and before the newest present take may open; a take
abandoned while waiting never opens. Waiting for the gate and opening native
capture after permission each have a 2 s `openingTimeout`; waiting for an OS
permission answer does not count. Past the limit the take ends idle with `microphone_error`,
never shows `listening`, never sends Agent `start`, and the gate still stops the
recorder when the opening finally resolves. A stop requested while opening is
queued after the open, so its flushed frames are kept and the recorder really
stops before the next take opens.

## Batch and streaming

`DeepgramSttEngine` is a single-press streaming adapter bound as the
`deepgram` template's wire (`nova-3`, Plan 746i). The engine choice lives in
`cloud_dictation_engines.dart`: on the press it reads the credential from the
provider directory (the secret owner) and starts the engine with the stored
choice's language unchanged (`ar-EG`, `en` — unlike Groq, there is no
primary-tag reduction). Audio streams straight to Listen v1: no silence
segmenter splits it on top of the vendor's finals, and partials/finals ride
the same transcript events and segment index as local streaming. Provider
duration supplies `audio_ms`; `decode_ms` is zero because the provider
reports no decode time. Stop sends `CloseStream` and waits up to ten seconds
for remaining results, Metadata and normal close. Cancel interrupts even
that wait without flushing. A terminal Deepgram error closes the session.
The connection enables `reportFirstAudioTimeout` for a streaming cloud take;
local and batch sessions still close silently when no audio arrives. A
cancel (×) before Ready aborts the still-opening connection at once through
the take's `DictationTakeCancel`: the HTTP transport is torn down, a socket
that wins the race is closed by the engine's cancel, the lease returns only
after that cleanup, and no late startup error is published for the
abandoned take — Stop's flush-on-ready latch and the connect timeout for a
take nobody cancelled are unchanged. The socket opens only on the
press, through `DeepgramSttEngine.openSocket`, which refuses redirects
instead of following them, so a 3xx can never open a second connection. A
refused credential or an unreachable endpoint answers `auth_refused` /
`offline` on the press, a missing key answers `missing_key` without
connecting, and every failure leaves the chosen source intact — there is no
fallback to another source. The engine is never in the warm pool: Stop,
cancel and the duration/byte caps release the lease and leave no socket.

| Mode | Runtime | Behaviour |
|---|---|---|
| `batchVad` (default, Arabic) | whisper.cpp through `dart:ffi` | Live Silero VAD segments when its ggml asset and shim exports resolve: a qualifying pause flushes a `dictation_final` and continuous speech stays one open segment until the next such pause or Stop; missing VAD falls back to buffered audio decoded once at stop (see below) |
| `streaming` | sherpa-onnx `OnlineRecognizer` | Text grows while the user speaks; a segment closes on real silence and its `final` replaces the partial |

### Streaming take isolation

A warm streaming worker keeps one `OnlineRecognizer`, but every take gets a
fresh native `OnlineStream` after `finish`, `cancel`, and warm `reset`; the
previous stream is freed. Sherpa's `OnlineRecognizer.reset(stream)` exists for
closing a segment **inside** one take: it keeps the feature extractor's audio
buffer and encoder context, so reusing that stream across takes prefixes the
next transcript with the previous take's tail and can drop the first take's
last phoneme. An endpoint inside one take still calls `reset(stream)` and keeps
the existing segment behaviour.

At `finish`, the worker appends 1.5 s of trailing silence and calls
`inputFinished()` before decoding every ready chunk. The Kroko streaming model
declares a 141-frame encoder window (1.41 s at 10 ms per feature frame) stepped
by 128 frames, so the final speech chunk can need up to 1.4 s of trailing audio;
the older 0.5 s tail left the final "g" of "dog" undecoded. Upstream's streaming
examples show the same `inputFinished()` pattern (their 0.66 s tail is shorter
than this model's window). The real-model regression
`agent/test/stt/streaming_warm_take_test.dart` runs three full takes plus a
cut-in-the-middle take and a cancelled take on one warm worker using Test Home
3's installed Kroko model and the committed
`client/test/fixtures/dictation/en_streaming_quick_brown_fox.pcm`; it skips when
that model is not present.

The sherpa batch path uses sherpa's silence-aligned VAD: silence is trimmed,
groups stay under the decoder's 30 s ceiling, and the groups are joined into one
transcript. A half-second of trailing silence is appended before decoding,
because a segment that ends on the last phoneme otherwise loses its final word.

### Live Silero VAD on the whisper.cpp path

whisper.cpp has no streaming recognizer, so the default `batchVad` path still
emits finals only. Instead of buffering the whole take, it feeds Silero VAD
(`ggml-silero-v6.2.0.bin`, 885098 B, `kSileroWhisperVadFile`) in 512-sample
windows as audio arrives. The pure `SilenceSegmenter`
([`agent/lib/infrastructure/stt/stt_segmenter.dart`](../../agent/lib/infrastructure/stt/stt_segmenter.dart))
owns the policy, shared with a cloud batch recognizer through plain
frame/probability input:

- `S` = 1 s pause threshold, `M` = 4 s minimum speech for a pause flush, `B` = 1 s
  kept break, `F` = 8.96 s encoder floor (448 mel frames). There is no duration
  ceiling: live text closes only at a qualifying real pause or at Stop.
  Measured on the Arabic fixture: VAD sees 4.74 s of speech with a
  0.16 s trailing pause, and repeated fixtures with 0.5 s breaks stay one
  segment; the chosen `S` clears short breaths and `M` sits below a measured
  4.74 s utterance.
- Short pauses stay in the audio. A long pause keeps `B` and drops the rest only
  when the segment has at least `M` speech **and** is at least `F` long. Below
  `F` the cost guard wins: the segment flushes only when the dropped pause
  (pause − `B`) can repay `F`, otherwise it merges forward. Leading and trailing
  silence is dropped; the 0.5 s tail pad is appended to every decoded segment.
- Continuous speech is never split by the VAD or by a clock: it stays one open
  segment until a qualifying pause or `finish()`. At that point the worker
  slices the closed segment into the same 100 ms chunks the buffered fallback
  uses and decodes it through the same long-take grouping helper
  (`_transcribeChunks`, `agent/lib/infrastructure/stt/whispercpp_isolate.dart:452`),
  emitting one final. Each VAD-admitted segment applies gain normalisation,
  tail pad, `audio_ctx` floor, and repetition guard but **no** separate crest
  veto, so a short voiced Stop tail survives; the whole-take fallback keeps the
  silence gate. Finals carry the next `seq`; `finish()` stays session end and
  flushes the remaining open segment; the wire contract is unchanged. Short
  hesitations stay in one segment; a long pause flushes, and live
  words/punctuation match the batch path (no invented sentence end).
- A missing VAD model, missing shim exports, or a VAD load failure logs one line
  and leaves today's path intact: whole take buffered and decoded at stop
  through the same grouping helper, no trim, no live segments.

While a segment stays open the worker acknowledges each 100 ms chunk after VAD,
so the 200-chunk engine queue (20 s) drains instead of accumulating an 80 s
take; the open audio itself is Float32 pieces (80 s = 5.12 MiB) and `cancel`
resets the segmenter, freeing it. Measured on the M4 Mac with Metal, a 24 s
group decoded in 876 ms (and the 5 s remainder in 364 ms); VAD detection itself
cost 42 ms over 29.2 s of audio. Before/after on the committed Arabic
fixture (M4 Mac, Metal, RTF = decode ms / audio ms; the continuous row now
closes only at Stop):

| Pattern | Before | After |
|---|---|---|
| long single pause (2 utterances + 4 s + 1 utterance) | 1 final, 18.6 s, RTF 0.035 | 2 finals (10.6 s + 4.7 s, flush before stop), RTF 0.039 |
| short pauses only (3 utterances, 0.5 s breaks) | 1 final, 15.6 s, RTF 0.035 | 1 final, 15.5 s, RTF 0.043 |
| continuous 29.2 s take | 1 final, RTF 0.039 | 1 final at stop (29.2 s open segment) |
| bursty 2 s speech × 5 with 2 s pauses | 1 final, 18.0 s, RTF 0.050 | 2 finals (12.1 s + 2.0 s), RTF 0.049 |

The repeated-identical fixture is collapsed by whisper's own decoding within a
group, so the table compares decode cost and grouping, not word counts; the
regressions cover the 24.100 s distinct-words take against the known speech,
an 80 s no-pause take ending complete at Stop (and an 80 s cancel freeing the
open group), and hesitation word/punctuation parity, while broader
Arabic/English word-boundary verification in the composer remains a manual
`sanad-dev ui` gate.

### The decode window

whisper.cpp's encoder defaults to the full 1500-frame (30 s) window for every
utterance, so a five-second dictation used to pay the same encoder pass as a
thirty-second one: **12.4 s of a 12.5 s decode** on the reference Ampere
Neoverse-N1 host. The window now follows the buffered audio; the encoder is the
whole cost of a short decode, so this is where dictation latency lived.

| Parameter | Value | Why |
|---|---|---|
| `audio_ctx` | `clamp(roundUp32(ceil(padded_samples / 320)), 448, whisper_n_audio_ctx(ctx))` | 320 samples per mel frame (10 ms); the ceiling is the loaded model's own window, so a future checkpoint smaller than the floor is still obeyed |
| floor | 448 frames = 8.96 s of audio | measured, not derived: with the bare proportional window **5 of 8 short Arabic clips (1.8–3.9 s) decoded into deterministic phrase loops** — the 3 s clip came back as 42 words of `تماما خلاص كدا` instead of 3. The trigger is trailing silence: the audio path guarantees only 0.5 s after the last phoneme, and a window ending within ~1 s of it leaves whisper no room to close a segment. In a 60-run sweep (6 clips × windows 320–768 frames) every loop sat at a 2.5–4.5 s window and every run at or above 448 frames was clean |
| `greedy.best_of` | 1 | whisper.cpp's default asks for five candidates per temperature tier. At `temperature = 0` it is unused; on a temperature fallback it multiplies the decode five times. Measured: it changed no transcript and rescued no loop |
| repetition guard | one retry at `audio_ctx = 0` | below |

The window is derived by `audioCtxForSamples` in
[`agent/lib/infrastructure/stt/stt_decode_params.dart`](../../agent/lib/infrastructure/stt/stt_decode_params.dart),
which is pure and unit-tested (`agent/test/stt/stt_decode_params_test.dart`), and
applied by the shim in `agent/native/whispercpp/sanad_whisper.c`. `audio_ctx = 0`
stays callable and means whisper's own window.

#### Decode-state isolation

The warm model context retains weights only. Every `sanad_whisper_run` allocates
a fresh `whisper_state`, calls `whisper_full_with_state`, reads results through
the `_from_state` accessors, and frees the state before returning — on success
and failure. No encoder, decoder, mel, prompt, or graph state crosses a decode.
The exported C ABI and Dart bindings do not change.

This is a correctness boundary for the pinned whisper.cpp v1.9.5. Its flash
attention views padded encoder and cross-attention K/V regions without masking
every padded position. A reused state therefore made a 448-frame decode after a
544- or 1500-frame decode read bytes from the preceding larger layout; the q8
fixture returned a deterministic corrupted tail until the model was reloaded.
`no_context = true` clears prompt text only and cannot reset those native
buffers. Keeping the weights in a no-state context and making the state
per-decode preserves warm-model residency while removing the carry-over.

`sanad_whisper_load` also allocates and frees one probe state right after the
model opens. A state the host cannot allocate (memory pressure, a backend fault)
therefore fails the load, where the worker's existing CPU fallback still applies,
instead of failing every utterance with `decode_failed` afterwards.

Fresh state is not free. On the Mac reference host (q8, Metal/flash), the
warm mean over ten calls went from 274.8 to 285.5 ms at 448 frames (+3.9 %) and
from 383.3 to 393.2 ms at 544 frames (+2.6 %). That is about +10 ms per decode
for state construction. First-call peak RSS is unchanged; repeated runs retain
6–14 MiB more through the allocator. The baseline is the old shim decoding the
same window repeatedly, which the stale-padding defect does not affect. The
zero-cost root fix is upstream whisper.cpp PR #4127, which is not yet in a tagged
release. Follow-up: adopt the first whisper.cpp tag that contains it, then
reconsider state reuse behind the same q8 regression.

#### The repetition guard

No fixed window is provably safe — one window value (512 frames) still looped on
one clip in the sweep — so a looped group would reach the composer as visible
garbage. `stt_repetition_guard.dart` therefore re-decodes a group **once** at the
full window when its transcript repeats any 4-gram three times, and keeps that
result. It logs one line (`dictation decode: repetition guard re-decoded group`)
and never logs transcript text.

Repetition alone is not sufficient evidence, and this was measured rather than
assumed: a 24 s group of the **same sentence said three times** repeats a 4-gram
three times, and re-decoding it at the full window on the reference host
**dropped two of the three sentences**. A loop is distinguished by throughput —
it emitted 42 words for 3.0 s of audio (14 words/s), while the deliberate
repetition emitted 36 words in 24 s (1.5 words/s) — so the guard also requires
the transcript to outrun five words per second, which no dictation pace reaches.
The retry is bounded to one attempt, and one decode line is written per actual
decode:

```
dictation decode: samples=85857 audio_ctx=448 threads=4
```

#### Measured decode cost

RTF is decode time ÷ audio duration. The N1 column is the reference host, the
Mac column is Metal on an Apple-silicon laptop; both used the shipped Egyptian
Arabic q8 checkpoint.

| Case | Window | N1 (CPU) | Mac (Metal) |
|---|---|---|---|
| 4.87 s dictation (product buffer) | 1500 (default) | 12.47 s / RTF 2.56 | 3.16 s / RTF 0.65 |
| 4.87 s dictation (product buffer) | 448 | ~2.7 s / RTF 0.55 | 0.73 s / RTF 0.15 |
| 8 s sentence | 448 | 2.93 s / RTF 0.37 (measured) | 0.81 s / RTF 0.10 |
| 24 s group | 1248 | ~10.3 s / RTF 0.43 | 2.82 s / RTF 0.12 |
| 26.3 s take (two groups) | 1248 + 448 | — | 4.21 s / RTF 0.16 |

The 448 row on the N1 interpolates between the measured 384 (2.39 s) and 512
(3.06 s) windows, because the encoder is proportional to the window; the 8 s row
is a direct measurement. The win is concentrated in short dictation, which is
what a composer microphone press is: long takes were never encoder-bound on
either host.

Streaming exists to keep the contract honest, not because Arabic streaming is
available: no sherpa-packaged Arabic streaming model exists today, so the only
streaming entry is English and labelled experimental.

### The default thread count

An explicit `stt.threads` always wins, and the accepted range stays `1..16`.
Without the key the daemon resolves a default through one owner,
`defaultSttThreads` in `agent/lib/infrastructure/stt/stt_settings.dart`, which
answers from the running ABI (`defaultSttThreadsFor`, so the policy is testable
from any host). It applies on every path that returns before the key is read,
including a missing `config.yaml`, because a literal constructor default would
silently disable whichever carve-out the host depends on.

| ABI | fewer than 8 logical processors | 8 or more |
|---|---|---|
| `windowsX64` | `min(4, cores)` | `4` |
| every other host | `min(4, cores)` | `6` |

An unknown, unreadable, or non-positive core count resolves to four rather than
to a count derived from it. Because the resolver owns the value on every path,
a host with no `config.yaml` at all follows this table too, instead of the
constructor's literal four.

The two halves have different evidence and must not be merged:

- **Non-Windows wide machines keep six** because the Apple-silicon Metal decode
  curve plateaus at five threads — 1607 ms at 4, 1060 ms at 5, 1069 ms at 6,
  1049 ms at 8 for the same 6 s sample on `egy-whisper-turbo-ggml-q8`. That
  result belongs to the Metal path and is not generalized to Windows.
- **Windows x64 is CPU inference** and does not inherit that curve. The accepted
  Windows benchmark
  (`docs/plans/tasks/windows-stt-cpu-thermal-benchmark.md`) compared 2, 4, and 6
  threads against one fixed model, audio fixture, and AVX2-safe runtime. In its
  certified evidence set, `matrix-ar-final`, the 4-thread row clears the
  investigator-chosen interactive thresholds — **median** RTF 0.628 against
  0.65, and a **median** 27.55 CPU-seconds against 30 — while the 6-thread row
  saved 1.27 s of **median** wall time in that set for 6.31 more CPU-seconds per
  utterance. The 4 → 6 ordering held in every paired set — that certified 1.27 s
  plus 0.84 s, 1.50 s, and 1.63 s in the three corroborating sets — but no single
  value is a resolved difference.

That benchmark is a latency and CPU-cost result only. Temperature, package
power, and fan behaviour were **not** measured — no hardware-monitoring driver
was installed — so this default claims nothing about heat or energy; the
CPU-seconds, utilization, and post-stop idle observations are proxies, not a
thermal result. Windows arm64 keeps the pre-existing resolver policy: it has no
producing runtime lane, and the accepted measurement covers x64 only, so the cap
is deliberately not generalized beyond the measured ABI.

The resolved count is what the existing decode log line reports (`threads=`), so
a host's effective width stays identifiable without a new field.

### Builds without the sherpa engine

The sherpa engine is a swappable package, and the Linux arm64 Agent is built
without it (see
[Native Dictation Runtime Platforms](native_stt_runtime_platforms.md#engine-availability)).
On that build:

- the catalog's sherpa entries are not offered — not in the model rows, not as a
  selection, and a stored selection that names one falls back to the default;
- `SttEngineAvailability.streaming` is false, so readiness and the surface report
  batch-only behaviour;
- local dictation runs the whisper.cpp path unchanged, and `select` refuses a
  sherpa model with `model_unavailable` instead of persisting it.

No new Client UI is involved: the Client already renders a session that produces
finals only, and the missing rows simply are not there.

## Model catalog and lifecycle

The catalog is data, not code: adding a model is an entry with pinned URL, size
and SHA-256. A model is installed through the same hosted download path,
verified against its SHA-256, and activated atomically.

### Deleting a non-used model

`deleteModel` (`{"model_id": id}`) removes one installed catalog model from the
device. The daemon refuses the selected model with `model_in_use`, an unknown
model with `model_unknown`, and a model whose install is running with
`install_in_progress`; malformed requests are `invalid_request`. On success it
removes only that model's directory (the shared VAD asset stays) and answers
with a fresh `stt_status` so every attached Client rebuilds from the daemon's
truth. The Client's transcription picker window offers delete only for hosted
installed models that are not in use and confirms before sending the command
(after a `GlassAlertDialog`); a refusal `dictation_error` maps `model_in_use`
to the localized "choose another model first" reason and keeps the current
list visible.

### The Client's transcription picker and per-device cache

One glass picker window serves every transcription entry point: a mic
long-press, the first-use press, the dictation settings card's Manage action,
the Models and Providers transcription Change row, and the built-in Sanad
row's Models action. It is owned by
`client/lib/features/settings/presentation/widgets/settings_pages/models_transcription_picker.dart`
(`showTranscriptionPicker` / `TranscriptionPicker`) and built only from the
shared picker parts (`showPickerWindow`, `PickerWindow`, `SliverPickerGroup`,
`PickerRow`, `PickerProviderHeader`, `PickerAddProviderRow`); its rows and helper cards live in
`models_transcription_rows.dart`. The old dictation model sheet, transcription
Change sheet, dictation rows, and Sanad models page are removed.

The window is built from two owners: lifecycle/ownership lives in
`models_transcription_picker_ownership.dart` (`TranscriptionPickerSession` /
`TranscriptionPickerOwnership`) and drawing stays in the picker. One window is
one device and one signed-in account, bound when it opens: changing the
inspected device or signing out closes both the window and any open delete
confirmation, and nothing more is sent on the old transport; late status or
provider answers are dropped. Remembered answers travel only through the
task-1436 per-device picker caches (`DictationModelCache` for dictation,
`ProviderPageClient` for cloud pages), cleared/fenced by `DeviceCubit` when a
device leaves the inventory or on logout; there is no second picker cache.

Both halves are **list first**: `DictationModelCache` keeps the last status
answer per device in this app run, and the cloud half renders
`ProviderPageClient.cachedSnapshotFor` for the opened device on its first
frame, including when opened from the Models and Providers page. `DictationCubit`
joins overlapping status reads for one device (`_statusRefreshes`) and drops late
answers for departed devices. Each device also carries a generation in
`DictationCubit`, raised by that same retention call on account reset,
removal, and re-adding: events of a transport attached under an older
generation write nothing, and a fresh read opens a new transport rather than
relabeling the old event stream. Joined reads and source-selection waits settle
without their old replies; an invalidated take retains already inserted text and
releases any pending Send without sending. Every command re-checks the generation
(and a picker window's ownership) before dispatch. Neither an ordinary reconnect
nor a device-list refresh that retains the same device raises its generation.
`ProviderPageClient` joins overlapping page reads
and fences late answers by session/epoch. The new answer replaces rows in place;
a failed quiet read leaves the cached list. A loading spinner or empty catalog
sentence appears only when the device has never been read; an answered empty
catalog keeps the install sentence, while a load error shows the channel reason
(with `Retry`). Cloud groups render even while the local half has no rows. The
window fits short content up to its height cap; cloud tokens are named by the
Agent-reported transcription model when present, otherwise by the provider's
present text.

The window keeps all model states: a blocked reason card (runtime repair
`prepareRuntime` for missing/failed runtimes, a bounded 2 s preparation refresh
cadence whose limit is final for that attempt and resets on a new attempt),
local rows ordered installed first with the used model on top, and each row's
name, badge, localized description, size, speed bars, streaming mark,
Use/Download/not-hosted states, delete confirmation and refusal mapping, and
install progress (percentage, remaining time or `verifying`/`activating` phase,
Cancel, and Download disabled on other rows while an install runs). Checks are
decided by the owner: when the chosen source is known, both the chosen provider
header and the chosen row carry the mark as in the chat and voice windows;
when `source == null` or unknown, nothing is marked. The notes stay two facts,
each once: the on-device-use line (`modelsSanadNote`) and, when the cloud
section shows, the cloud-cost line (`modelsChangeTranscriptionCloudNote`).

On an Agent that announces source selection, the same list carries a **With
your key** section below the Sanad provider group when it has a provider row
or the Add provider row (the heading and cloud cost note appear only then):
one provider group per
connected provider the page projection marks executable for transcription
(with its icon, name, count pinned at the far edge of the header, and chosen
check), a row whose title is the Agent-reported transcription model name when
present (otherwise the provider's present text) and whose subtitle names how
text arrives (batch for Groq, streaming for Deepgram), and the check on the
chosen provider group and row. On that same source-selecting Agent one
shared **Add provider** row sits below the cloud groups and opens the Add
provider flow on the `transcription` filter for the same device while the
device is connected and a setup client is available, staying visible once
Groq or Deepgram is connected; there are no per-provider Add
key rows, and an older Agent without source selection shows neither the
section nor the row.
Selecting a model sends `select`; selecting a cloud source sends
`selectTranscriptionSource` (and marks the pending row) and both are
single-flight, close the window only when the daemon's `stt_status` confirms
the choice, and bound the wait with `DictationCubit.statusReplyTimeout`
(localized `timeout` reason on expiry); a `dictation_error` refusal shows its
localized channel/model reason and keeps the list. Losing the window's own
transport after it opened ends a pending save with `connect_failed`; a device
change or sign-out closes the window and its open delete confirmation without
sending anything further, and late answers are dropped. Refresh re-asks the
daemon and joins an in-flight read, the gear opens provider settings (routing
to the settings providers section for the same device), and Close dismisses.
Opening from the composer dismisses its IME first, and `showPickerWindow` opens
without taking focus on mobile, so closing never restores the keyboard.

First use continues the press: a first-use press opens this window with
`continueAfterChoice`, and a confirmed choice that leaves dictation ready and
unblocked starts the recording the press asked for; the continuation belongs to
the window's ownership and is dropped if the sheet closes on a device/account
boundary. A late `model_not_installed` refusal also opens the window with that
flag. A long-press while recording opens or closes this window without
cancelling the active take: the take and its text stay, and the chosen model
counts from the next take. A long-press outside a session opens it as the
explicit picker without starting one.

### The install belongs to the daemon

An install is daemon-scoped, not connection-scoped. Closing the picker window,
switching to another device, reconnecting, or a Client restart all detach a
listener and leave the download running; only `cancelInstall` stops it, and even
that keeps the bytes it already received.

The Client side of that rule: a **closed** socket cannot report an install, and a
hard Agent restart ends one (the process that owned it died). So when the dictation
socket closes with an install row on screen, the Client drops the row instead of
leaving a Cancel button that reaches nothing, and re-asks the device for truth a
bounded number of times (three attempts, three seconds apart, silent) so the row
reappears if the daemon was merely reconnecting. That is what `stt_status.install`
exists for: any client that arrives mid-download rebuilds the same bar from the
daemon's own truth instead of relying on a continuous event stream.

The shape of the download is part of that contract, because each property was a
measured defect before it existed:

- **Every attached client sees it, from the start.** A channel attaches by asking for
  `status`, and an install that starts later is announced to every channel that has
  spoken to the control surface — a window that was already open learns about a
  download another client began instead of staying blank until it is reopened. A
  client that restarted mid-download, a second client, and a window reopened after a
  reconnect all receive the same ticks and the same terminal `stt_status` as the one
  that pressed the button. The terminal status is
  built **after** the install is released: built any earlier it still states
  `install`, and the row it was meant to unfreeze stays frozen until the window is
  reopened.
- **One writer per device.** A repeated `install` of a model already downloading
  joins the running install and is answered with its truth; a different model is
  refused with `install_in_progress`, and the refusal also carries the running
  install so the window can show it. Two writers could never share one partial
  file, and a second press used to reach a code path that discarded it.
- **Bounded memory, unpaced read.** Bytes cross a bounded write pipeline: the
  reader hands each chunk to a writer isolate and waits only when
  `kSttWriteWindowBytes` (4 MiB) of accepted bytes are already queued ahead of
  the disk. The window is what keeps the bound that PR391 established — an
  `IOSink.add` returns `void`, which let a fast producer queue the whole
  artifact in the Dart heap (measured at 723 MB retained for the 823 MB English
  entry), and a 4 MiB window is 21× the socket buffer the bound test observes
  while staying two orders of magnitude under that defect. Awaiting the write
  inside the reader's isolate bounded the heap too, but it also made the socket
  idle for the whole write: on the reference 4-core host reading alone ran at
  66.1 MB/s and the read-then-await-write loop at 29.1 MB/s, so the pipeline is
  what recovers the difference (61.2 MB/s, 19 CPU-s/GB instead of 43.5). The
  window is also the *only* admission rule: a chunk wider than it — a socket
  hands over whatever it has buffered, megabytes after a pause — is split into
  window-sized pieces and waited for piece by piece, never accepted whole.
- **Resume, not restart.** A `.partial` file is preserved across every
  interruption and continued with `Range: bytes=<n>-`; a prefix is re-read into
  the same SHA-256 hasher, so the final comparison still covers the whole
  artifact. Three retries with linear backoff cover a dropped connection; a
  resumable partial is deleted only when its digest is wrong. A 874 MB model on a
  27 Mbit/s link is a 4.5-minute download, and restarting it from zero at 99 % was
  the normal outcome before this. Resuming is only as good as the host serving it:
  a server that ignores `Range` and answers `200` makes the store rewrite the
  partial from zero, so that attempt's bytes are fetched again instead of
  continued. The artifact still ends up correct and the retry stays bounded, but
  no client-side change can resume against a host that does not honour the range.
- **Refusal beats stalling.** Before the first byte the store asks for the
  volume's free space and refuses with `storage_full` when the artifacts plus a
  256 MB margin do not fit. A write that still fails with `ENOSPC` maps to the
  same typed code, and the retry budget is never spent on either.
- **The projection is truthful before the first byte.** The install seed — the
  resumable partials already on disk, and the total of the artifacts this run holds
  plus the ones it still fetches — is part of `stt_status.install` from the moment
  the install starts, so a resumed download begins its bar at the offset it already
  reached instead of publishing a zero it has to contradict a second later.
- **Progress is cumulative across every artifact of the model**, including the ones
  an earlier run finished. A resumed encoder/decoder pair whose encoder is complete
  therefore opens at the model's real share (complete + partial bytes over the
  model's total), not at the pending file's share of the pending total; only the
  fetch — not the bytes already held — is charged against the volume.
- **Progress is a report, not a firehose.** One coalescing emitter serves both
  transports: at most one tick per 250 ms and one per 1 % of the total, always the
  first tick, every phase change, and the terminal 100 %. The ~160 000 per-chunk
  events of one install become ~100, and the same tick carries the observed rate
  the window turns into a remaining-time estimate.

#### What one artifact costs

An install pays for two things — the network that delivers the bytes and the
disk that has to keep them — and it pays for them serially unless the write side
overlaps the read. Three costs were measured rather than assumed, on a 4-core
ARM host against the real catalog URL and on an Apple M4 against a loopback
origin:

- **The digest is a native call.** SHA-256 is computed while the bytes are
  written, so it is a term in every second of every download. Pure Dart ran at
  196 MB/s and 5.25 CPU-s/GB — 42 % of the per-byte cost, and the one stage a
  slow core could cap. The OS already ships a hardware-accelerated
  implementation, so `stt_digest.dart` calls CommonCrypto (macOS),
  `libcrypto` (Linux) or `bcrypt` (Windows) through `dart:ffi`: 2 578 MB/s and
  0.41 CPU-s/GB, 13× the throughput for 13× less CPU, with nothing bundled or
  signed because the library belongs to the OS. A host without one falls back to
  the pure-Dart path silently; both paths are pinned against `package:crypto`
  across every chunking, including chunks wider than the 64 KiB native window.
  What is cached is the availability *answer*, never a context: each digest owns
  its own native state and its owner closes it in a `finally`, because native
  memory has no finalizer and a cancelled or refused transfer never reaches
  `finish()` — a shared context would corrupt two concurrent checksums and be
  freed under the survivor.
- **One connection, not many parallel ranges.** Splitting the artifact into
  concurrent `Range` requests is the obvious way to use an idle link, and it did
  not survive measurement: 1/2/3/4 workers ran at 29.4/31.0/30.1/28.4 MB/s on
  the reference host, because the pacing term is per-byte CPU rather than
  request latency, and the extra connections only added CPU and complexity. What
  did work was removing the pacing terms: HTTP-only read 66.1 MB/s, and the
  pipeline above 61.2 MB/s.
- **Writeback is forced during the transfer, and it does not stop the writer.**
  A write the kernel accepts lives in the page cache, not on the disk, and Linux
  does not start writing it back until `dirty_expire_centisecs` (30 s) unless
  `dirty_background_ratio` is reached first — 10 % of a 24.5 GB host is 2.45 GB,
  far above any single artifact. So the page cache is forced out every
  `kSttFlushWindowBytes` (64 MiB) of written bytes — but from a second isolate
  with its own handle of the same file, never on the writer's thread. That
  distinction is the whole difference between overlapping and re-serializing:
  `fsync` of one window costs about as much as reading it (~1.2 s against
  ~1.3 s per 64 MiB here), so a synchronous flush degenerates into "read a
  window, fsync it, read the next" and the end-to-end stays at their sum
  (measured below: 34.4 s against 31.9 s). The writer is held to **two windows
  ahead of the last completed flush** — past that it stops acknowledging, which
  caps the dirty page cache at ~128 MiB whatever the artifact size and paces the
  read to a disk slower than the link — and a request that arrives while one is
  running is *coalesced* into one remembered request, never a queue. `close()`
  waits for the running flush and then forces the remainder on the writer's own
  handle, so durability against a power cut is exactly what it was. A refused
  flush is the typed failure a refused write is (`storage_full` for `ENOSPC`),
  never a silently short artifact. Two handles are also what `RandomAccessFile`
  requires: it refuses a second concurrent async operation on one handle. A
  platform that refuses that handle — a stricter Windows sharing mode, an
  antivirus lock — degrades instead of failing: one lifecycle line
  (`background writeback unavailable (…), using close-only flush`), no bound, no
  requests, and the single flush at `close`, which is exactly the behaviour
  before this change. A flush that fails *after* the handle opened keeps its
  typed failure, because that one means the disk is gone rather than the
  platform being strict. The bound and the rule are one library of their own
  (`agent/lib/infrastructure/stt/stt_write_bounds.dart`), shared by the isolate
  pipeline and the in-process seam so the rule has a single owner and neither
  file outgrows the 1000-line ratchet.
- **Every handle is closed by the isolate that opened it, and `close()` waits for
  both.** A dictation install deletes or renames the `.partial` in the statement
  after `close()` returns, and Windows refuses either while any handle is open —
  including one this same process holds. Neither ending an isolate nor dropping
  the last reference releases its descriptor (measured: `Isolate.kill` leaves the
  file open after the isolate's own `exit` event), so the writer closes its own
  handle on every path it can take, the flusher does the same on `exit` and after
  a refused flush, and `close()` asks the flusher directly over a parent-facing
  channel — it reports `gone` only after its `closeSync()` — then awaits both
  isolate exits. `gone` and the exit are **different events and different
  completers**: `gone` proves the descriptor was closed by the isolate whose
  handle it was, while the isolate keeps running until its own `onExit` fires, and
  only that event (or a spawn that never produced an isolate) may count as an
  exit. Conflating them made `close()` report an exit it never observed. Three
  details carry the guarantee:
  - **The flusher handoff is a state, not a value.** The channel arrives
    asynchronously after the spawn, so `close()` first waits for the handoff to
    settle — channel received, or no handle, or isolate exited — and only then
    decides whether there is a handle to ask. Sampling the channel once and
    reading "not here yet" as "no handle" stranded one append descriptor per
    immediate cancel (17/200 measured by review; 63/200 on another host).
  - **One teardown, shared.** Every concurrent `close()` awaits the same
    completion, so a second caller cannot return while the flusher is still inside
    `closeSync`; a caller that arrives after the teardown settled gets a no-op,
    and the typed failure is rethrown once — by the close that ran it.

  `close()` never short-circuits: a pipeline whose writer or flusher already ended
  still tears down and still rethrows its typed failure, because the alternative
  is a `.partial` that can never be repaired, activated, or removed until the
  daemon exits. Killing an isolate remains only as the net for a flusher that
  never took a command channel.

The two changes together, measured on an Apple M4 against a loopback origin
serving one 1 GiB artifact, median of three runs after a warm-up: **142.9 MB/s
before, 1 137.6 MB/s after** (7.17 s → 0.90 s per GiB), with the same workload
falling from 40.3 s to 13.6 s of process CPU. The loopback origin removes the
network, which is the point: what is left is the cost this change removed.

End to end an install costs about **max(network, disk)** rather than their sum,
because the reader never idles for a write and the disk never waits for `close`
to start. Three builds of the shipped pipeline against the real f16 URL
(1 624 555 275 B), on the reference server, interleaved, median of three:

| Build | End to end | Transfer phase | Tail | Peak `Dirty` | CPU-s/GB |
|---|---|---|---|---|---|
| close-only flush (before #402's follow-up) | **59.12 s** (26.2 MB/s) | 28.9 s | 30.2 s | **1 500 MB** | 27.1 |
| synchronous flush every 64 MiB | **34.37 s** (44.8 MB/s) | 34.3 s | 0.06 s | 58 MB | 27.2 |
| asynchronous flush (this design) | **31.85 s** (48.6 MB/s) | 30.6 s | 1.27 s | 66 MB | 27.6 |

The middle row is why the second isolate exists: the fsync did not disappear, it
moved *into* the transfer phase, so the total was still the sum — and the
46 % it bought over the close-only build was all it could buy. The third row is
the overlap: 30.6 s of reading while the flusher drains, which is `max(read,
disk)` on a host whose disk needs 29.7 s for the same 1.62 GB at 54.7 MB/s. CPU
per byte is unchanged across all three (the fsync is I/O wait, not compute), and
the dirty page cache falls from ~1.5 GB to ~66 MB — one artifact's worth of RAM
that the host used to loan out at the owner's risk.

Pin the size and the digest from the hosting provider's own metadata — the
Hugging Face tree API field `lfs.size`/`lfs.oid`, or the `x-linked-size` and
`x-linked-etag` headers of the `resolve` URL — never from a mirror listing or a
number carried over from an earlier entry. A stale pinned size rejects the
download before the digest is ever compared, so a correct SHA-256 cannot save a
row whose size was never verified against the artifact itself.

| Entry | Decode language | Mode | Size | Note |
|---|---|---|---|---|
| `egy-whisper-turbo-ggml-q8` | `ar` | batch | 834 MB | default; ~1.2 GB RAM while listening |
| `egy-whisper-turbo-ggml-q5` | `ar` | batch | 547 MB | lighter; ~0.95 GB |
| `egy-whisper-turbo-ggml-f16` | `ar` | batch | 1.6 GB | unquantized; ~1.9 GB |
| `whisper-base-int8` | `ar` | batch | 153 MB | fastest, lowest Arabic accuracy; ~0.76 GB; sherpa |
| `whisper-small-en-ggml-q8` | `en` | batch | 264 MB | recommended English; ~0.5 GB |
| `whisper-medium-en-ggml-q8` | `en` | batch | 823 MB | more accurate English, ~3× slower on a CPU |
| `en-streaming-zipformer-kroko-2025-08-06` | `en` | streaming | 71 MB | live English text, sherpa builds only |
| `multilingual-streaming-zipformer-2025-02-10` | `ar` | streaming | 339 MB | live Arabic/English text, sherpa builds only |

### The decode language of a model

A whisper.cpp entry is decoded with the language it declares, because the entry
is the only thing that knows what the checkpoint was trained for: an Arabic
fine-tune handed English audio returns fluent Arabic, and an English-only
checkpoint handed `'ar'` returns Arabic too. `SttModelStore.resolve` therefore
passes `entry.language`, and the value travels unchanged through
`stt_engine.dart` → the whisper worker isolate → `sanad_whisper_run` →
`whisper_full_params.language`.

Two rules follow, and both are pinned by tests:

- `'auto'` is valid only for a multilingual checkpoint. whisper.cpp detects a
  language by scoring the language token of every language, and an English-only
  (`.en`) vocabulary contains none of them, so `'auto'` there would index
  outside the logits. Detection also costs one extra encoder pass, so it is not
  a free default.
- `stt.language` describes a `stt.model_path` override, which has no catalog
  metadata, and never overrides a catalog row.

`recommended` is a per-language badge: exactly one row per language carries it,
and `isDefault` stays unique, because the device still picks one row on its own.

### Residency

The recognizer is not reloaded on every press: the session releases it to the
service, which parks it warm and frees it when `stt.model_idle_minutes` (default
5) elapses — `0` frees it as soon as the session ends. Reloading a 1–2 GB model
per press would cost more than the wait it saves, and holding it all day is not
acceptable on the machines this runs on either. A cold load of the 874 MB
Arabic entry measured 1.5 s on a 4 vCPU arm64 host. Measured peaks: daemon idle
46 MB, listening ~1.2 GB with the q8 entry, ~0.6 GB after a session and flat
across sessions (no leak).

`stt.model_path` overrides the catalog with a local directory (a sherpa
directory or a single `.bin` ggml file) and requires no download or checksum;
that model has no declared language, so `stt.language` is its decode language.
`stt.model_id` pins an entry, including hidden ones.

### The shared VAD assets

Silero VAD is not part of any model entry: each runtime downloads its own file
once into `<Sanad Home>/models/stt/_shared/` from a pinned catalog descriptor.
A sherpa entry uses `kSileroVadFile` (`silero_vad.onnx`); a whisper.cpp entry
uses `kSileroWhisperVadFile` (`ggml-silero-v6.2.0.bin`, 885098 B, upstream
`ggml-org/whisper-vad`, SHA-256 checked after download). Both descriptors are
injectable (`SttModelStore(sharedVadAsset: …, sharedWhisperVadAsset: …)`), so a
unit test of `install` can serve each asset from its own loopback server instead
of depending on a live third-party release host. Nothing else about the assets
is configurable, and the on-disk path stays `<sharedDir>/<name>`. A whisperCpp
install fetches the recognizer first and the ggml VAD afterward;
the required free-space charge covers the checkpoint plus the margin only, and
the VAD's own bytes are probed separately inside that best-effort step, so room
for the checkpoint plus the margin is never refused over the extra 885098 B.
If the optional VAD download fails (other than a cancel), the checkpoint stays
installed and usable while the daemon logs one warning. An older Home whose
recognizer is already installed starts one detached background fetch for the
VAD; a take never waits for it, a failed fetch is one-shot (no retry loop), and
the next take resolves the new file and replaces a warm recognizer whose
resolved VAD path differs; resolution passes the VAD only when present, so a
device without it keeps the batch fallback. The whisper shim sets its quiet
whisper/ggml logger
once through `pthread_once`/`InitOnceExecuteOnce`, and Dart calls
`sanad_whisper_init_log` before a worker enters native code, so VAD loads and
overlapping retiring workers never rewrite the global logger.

## Transcription source: internal model or one cloud provider (Plan 746h)

Dictation sends audio either to the built-in model (the default) or to one
chosen cloud provider. The choice is stored, projected before the press, and
used by the session; the local model stays installed and switching back needs no
reinstall.

### Stored choice and read projection

`DictationSourceStore` (`agent/lib/infrastructure/stt/dictation_source.dart`) is
the single owner of `<Sanad Home>/models/stt/dictation-source.json`
(`{"source": "cloud", "provider_id": "<instance UUID>", "mode": "batch",
"language": "ar"}`). Writes are atomic: a flushed temporary file in the same
directory is renamed over the target, so a crash or lost power leaves either
the previous choice or the new one. The staging path is unique per write
(pid, clock, counter), so two near-simultaneous source changes — from two
devices or two stores over one Home — never share a temporary file. An absent
file means the internal model; a
file that exists but is invalid (`source_invalid`) or unreadable
(`source_unreadable`) is its own error state, never the internal model:
`readiness()` reports `ready: false` with that reason, the start refuses with
it, and neither engine runs until the user chooses a source again (selecting a
cloud source, switching to internal, or selecting a local model all repair it).

The read projection `transcriptionSourceProjection` answers where dictation
sends audio and is carried on `stt_status.source` and the settings snapshot
`dictation.source`:

| Field | Values |
|---|---|
| `source` | `internal`, `cloud`, or `invalid` |
| `provider_id` | provider instance UUID, or `null` for internal/invalid |
| `provider_name` | connection display name, `Sanad` for internal, `null` when the stored connection disappeared or the file is invalid |
| `place` | `inside_sanad` or `cloud` (`ProviderPlace.wireName`), `null` when invalid |
| `mode` | `batch` or `streaming`, `null` when invalid |
| `language` | explicit language (`ar`, `en`, `ar-EG`, …) |
| `error` | only when `source` is `invalid`: `{code, message}` |

It never carries a credential. A stored cloud choice whose connection vanished
still projects as `cloud` with a null name and never silently becomes internal.

`DictationService` owns the choice: `transcriptionSourceState` (internal,
cloud choice, or typed error), `transcriptionSourceChoice`,
`transcriptionSourcePayload()`, `selectCloudTranscriptionSource(providerId:,
mode:, language:)` and `selectInternalTranscriptionSource()`. Selection
validates before writing: the connection must exist and its template must be
bound to the requested mode in `cloud_transcription_bindings.dart`, otherwise
`source_not_found` / `unsupported_source` is thrown and nothing is written.
Two wires are bound: the Groq batch slice and the Deepgram streaming slice
(a `deepgram` template connection, model `nova-3`); a custom or OpenAI
connection and a streaming mode on Groq stay unselectable. Choosing a source
or switching back
unloads the warm local recognizer and leaves every installed model untouched.
The existing `select` command (a local model) also clears any stored cloud
choice, so an existing Client that only knows `select` switches the next take
back to the internal model.

### Choosing and naming the source on the wire (card 801 contract)

The wire command is `selectTranscriptionSource`, beside the other dictation
commands on both channels (local text frame, hosted `dictation` op):

- Cloud: `{event: "selectTranscriptionSource", source: "cloud", provider_id:
  "<instance UUID>"}` with optional `mode` (`batch` default) and `language`.
- Internal: `{event: "selectTranscriptionSource", source: "internal"}`.
- Answer: `stt_status`, whose `source` is the new projection (the six fields
  above). Every request is answered on its own origin (its own emit/request
  id), so overlapping hosted requests never lose their acknowledgement. The
  same snapshot is then broadcast to every **other** attached local channel,
  so a second local device sees the change before its next press. Selecting
  a local model (`select`) takes this same path, because it also clears the
  cloud choice.
- Hosted limit (no Gateway change): dictation delivery is origin-only
  (`dictation_transport_protocol.md` D9), so a hosted Client B's switch
  cannot be announced to hosted Client A. A is answered on its next ask,
  and a refused `start` carries the current source — that is the hosted
  convergence path. Audio and transcript still go only to the taking
  Client's origin; this broadcast never widens that.
- Refusals answer the caller only, as `dictation_error`: `source_not_found`
  (unknown connection, or cloud without `provider_id`) and
  `unsupported_source` (custom/OpenAI, a streaming mode on a batch-only
  template, or a batch mode on the Deepgram template). Nothing is written
  and nothing is broadcast.
- The Agent announces support positively before any send: capability
  `supports_dictation_source_selection: true` (absent on an older Agent).

A take is decided by **one snapshot**: at `start` the daemon reads the stored
source once, resolves that snapshot's target, compares the caller's named
source against the same snapshot, checks that target's readiness, and runs it
to the end of the take. A stale start carries the snapshot's source even if the
new source is not ready to dictate. A switch landing after the read — even
while the authorised engine is starting — never reroutes the audio, and no
second read decides the engine.

A cloud take starts only when the caller names the source it saw: `start`
carries the additive optional fields `source` and `provider_id`. When the
current source is `cloud`, a missing or different pair is refused with
`dictation_error` code `source_changed` carrying the current source projection
in `source` — before any engine or lease exists, so no capture is consumed
and no audio is sent. An `internal` source without the fields starts as
before, so older Clients keep working and can never start a cloud take
unaware. There is no fallback to another source, ever. The Client page
(card 801) transcription task row shows the provider name for a cloud
source (the local model for an internal one, and a choose-a-source prompt
when the stored choice is invalid or its connection vanished), all read
from the one device-scoped projection the press itself reads: a press
names only a source that projection already showed before the press, so a
cloud source learned during that press is published and announced but
starts only on the next press, while a change to a local model starts at
once. The Agent marks a provider's transcription ability `executable` on
the wire exactly when this build binds a cloud transcription source for
its template (the bound list in `cloud_transcription_bindings.dart` is the
one owner), and the Client reads that value instead of deriving
eligibility itself.

The Client side of that contract: `stt_status.source` is parsed into
`DictationTranscriptionSource` on the dictation model projection, and a
`start` names `source` (+ `provider_id` for cloud) from the last projection
the Client saw — never a language, which the Agent takes from its dictation
settings. On `source_changed` the Client adopts the projection the refusal
carries, ends the press with one localized line, and starts nothing until
the next press. Without `supports_dictation_source_selection` (or, before
the capability is fetched, without a source projection) `start` carries no
new field and the transcription picker shows no source section and no
shared Add provider row. The
transcription picker's **With your key** section lists the connected
providers the page projection marks usable for transcription (nothing assumes
Groq is the only one) and chooses one with `selectTranscriptionSource`;
choosing a Sanad model (`select`) returns to the internal source. Cloud take failures
map one cause per sentence (`auth_refused`, `missing_key`,
`quota_exceeded`, `offline`, `timeout`, `provider_unavailable`,
`source_not_found`) with the general failure text for the rest, exactly as
a local failure reads today.

### Session use and no fallback

`DictationService.resolveDictationTarget()` yields either the resolved local
model files (a Home with no choice) or a `DictationTarget.cloud` target. While a
cloud source is chosen, `readiness()` is ready without any installed local model
(settings and platform checks still apply), `acquireDictationTarget` starts the
cloud recognizer and never calls the local engine factory, and
`releaseEngine` disposes a cloud recognizer immediately (no warm residency): it
reports `warmReusable == false` and its `invalidateWarmReuse()` is a no-op, so
the warm lifecycle never parks, resets or queues it as a retiree. A cancel while
an upload is in flight aborts the HTTP request at once
(`CloudBatchUpload.abort()`), and the abandoned take's late answer is dropped by
the take counter, never entering the next take.
A cloud recognizer failure is published once as a terminal `SttErrorEvent`
(`terminal: true`), which ends the take at once; nothing falls
back to the local model or to another provider, and the stored choice is never
rewritten by a failure. A stored choice whose connection is gone resolves to
`UnavailableCloudEngine`, which publishes `source_not_found` at the end of the
take and sends nothing.

### Closed segments

Cloud batch recognition consumes closed PCM16 segments through
`DictationSegmenter` (`dictation_pcm_segment.dart`): `accept(chunk)` returns the
segments a chunk closed, `finish()` returns the rest of the take, `reset()`
drops it. Until the silence segmenter (card 76, 746g2) lands,
`WholeTakeSegmenter` closes one segment per take and cuts only at the provider's
byte limit; a fake segmenter drives the one-request-per-closed-segment tests.

### The bound Groq slice

`agent/lib/infrastructure/stt/groq_transcription.dart` speaks the pinned Groq
batch wire (evidence pinned 2026-12-31 in
`docs/plans/tasks/746h-cloud-dictation-batch-source.md`):

- `POST https://api.groq.com/openai/v1/audio/transcriptions`, header
  `Authorization: Bearer <key>` read from the provider instance's secret at
  request time; the key never enters the source value, a projection or a log.
- Multipart fields: `file` (WAV container of the segment: 44-byte RIFF/WAVE
  header plus the PCM16 bytes, no transcode), `model` (`whisper-large-v3-turbo`),
  `language` (ISO-639-1 primary tag, `ar-EG` is sent as `ar`),
  `response_format: json`.
- Response: JSON object whose `text` string becomes one `SttFinalEvent` with
  rising `seq`; one request at a time in segment order.
- Limits: a segment larger than the 25 MB free-tier file bound (minus the WAV
  header) is refused with `audio_too_large` before any request; the account's
  exact rate limits are an open point and a `429` is surfaced, never retried.
- Connection: the `groq` template in `ProviderRegistry`
  (`https://api.groq.com/openai/v1`, API key required, abilities chat and
  transcription) is the declaration a Groq connection is created from; its
  instance UUID is the `provider_id` the source choice stores.

The HTTP transport (`HttpCloudBatchTransport`) never follows a redirect (a 3xx
answer is returned as its status, so the bearer key only reaches the pinned
endpoint) and reads every answer, for any status code, under a 1 MiB byte cap
(`kMaxCloudBatchResponseBytes`); a larger answer fails with `response_too_large`
instead of being accumulated.

Typed, sanitized causes (`CloudDictationFailure`): `missing_key`,
`auth_refused` (401/403), `quota_exceeded` (429), `audio_too_large` (413 or the
local bound), `timeout`, `offline`, `provider_unavailable` (5xx),
`request_refused` (other HTTP), `unreadable_response`, `response_too_large`,
`source_not_found`, `unsupported_source`, `source_invalid`, `source_unreadable`.
Messages are one short sentence and never include a response body, audio or
transcript text.

Logs carry counts only (`cloud take: requests=… audio_bytes=…`,
`cloud segment: bytes=… audio_ms=…`, `cloud transcript: chars=… ms=…`); audio,
transcript text and the key never reach a log.

## Platform gate

The gate is the native target table, not a hard-coded OS list:
`SttNativeTarget.values` in
`agent/lib/infrastructure/stt/stt_native_platform.dart` names exactly the
OS/architecture pairs a runtime is built for — macOS arm64 and x64, Windows x64
and arm64, Linux x64 and arm64. `DictationService` asks
`SttNativeTarget.tryCurrent()?.dictationSupported`, so the daemon and the release
matrix cannot disagree, and an unresolvable host is reported as
`unsupported_platform` instead of being optimistically enabled.

Two facts narrow that table further at runtime, and neither is a platform
verdict:

- A build without the sherpa engine offers batch only (the Linux arm64 Agent);
  see [Native Dictation Runtime Platforms](native_stt_runtime_platforms.md).
- A device that is supported but has no usable model or no loadable runtime
  reports `ready: false` with its own reason, exactly as described below.

## Readiness is two facts, not one

The daemon reports `supported` (can this platform ever run dictation) separately
from `ready` plus `reason` (can it run *right now*). A supported device whose
native shim is missing reports `supported: true, ready: false,
reason: native_runtime_missing`, and the Client keeps that reason so the setup
action stays reachable. Conflating the two is what made the runtime states
unreachable in the composer: a supported device could not explain itself, and a
pressing user was told "not ready" with no way forward.

A recorded packaged-runtime failure reports `native_runtime_install_failed`
instead, which is the same setup action with a truthful reason: the runtime could
not be downloaded or verified, and `prepareRuntime` retries the verified download
without touching the Agent itself. That record is consulted before the
engine-specific disk probes, so it blocks a complete but stale runtime left by an
earlier release: those files still load, and reporting ready would move the
failure into the next press.

A runtime is **available only as a set**. `whisper.cpp` ships as a shim plus its
whisper and ggml siblings, and the loader resolves them from that one directory,
so `native_runtime_missing` covers both cases that cannot load: no shim at all,
and a directory holding some of the set (the daemon logs which files are absent,
once, instead of repeating it per status request). Reporting the shim alone as
ready promised a runtime that could not load and moved the failure into the first
press, which is the one answer readiness must never give.

An attempt the user started that ran and failed reports
`native_runtime_prepare_failed`. The preparation runs in a detached child that
cannot push an event, so readiness projects the newest verdict the acquisition
tool wrote to the durable log (`native/.stt-prepare.log`,
`native_stt_stage`/`native_stt_result`/`native_stt_failure`) with one bounded
tail read — no watcher, no second state file. The reason keeps the same retry
action, because the alternative is what the defect looked like: press, fail,
press again, and see exactly the state you started from.

The precedence is fixed: preparing (an attempt is running), then a recorded
packaged install failure (the more specific cause, and the one `prepareRuntime`
retries directly), then a preparation verdict, then the plain disk fact. An
in-flight packaged retry and a recorded packaged failure are answered before
the runtime disk probes, so a complete stale runtime cannot mask either.

The second fact is the **model**. A device whose runtime is fine but which has no
loadable model reports `supported: true, ready: false, reason:
model_not_installed`; a streaming entry whose engine libraries cannot be resolved
reports `sherpa_runtime_missing`. Both are answered from the same resolution the
session start uses, so readiness and start cannot disagree, and the composer's
first press opens the transcription picker instead of starting a session the
daemon would refuse. A `stt.model_path` override that no longer resolves counts as no model.

Readiness order is runtime before model: a missing engine makes every model
useless, and it is the reason with a build or download action behind it.

### A runtime that exists but cannot load

`engine_load_failed` is a typed status, not a crash. Engine acquisition happens
inside the session's `start`, and a `SttException` there is caught at the
dictation connection boundary: the lease is released, the failed engine is
disposed, `stt_status` is published with `ready: false` and
`reason: engine_load_failed`, and `dictation_error` carries the same code. The
daemon keeps running, and the failed start closes its transport so the next
press opens a fresh channel instead of leaving a hosted relay session wedged.

This is the same contract a missing runtime already had (`native_runtime_missing`,
`native_runtime_install_failed`, `native_runtime_prepare_failed`): a device that
cannot dictate says why. It used to be violated — v1.0.22's first arm64 install
raised the load failure through the command path, the daemon exited `255`, every
client socket died, and the clip that started the session received neither
`dictation_ready` nor `dictation_error`.

The typed code covers both ways a load fails. A shim the loader refuses is a
failed `DynamicLibrary.open`; a shim that loads but predates one of the four
exports (`sanad_whisper_load`, `sanad_whisper_free`,
`sanad_whisper_audio_ctx`, `sanad_whisper_run`) is a failed lookup. Leaving the
lookup unguarded reported the second case as `decode_failed`, so the Client could
only answer with its generic start failure and the fact that the installed
runtime was older than the Agent was lost on every press. A *stale but complete*
runtime that the package recorded a failure for is refused by the readiness
guard above; proving a shim's durable identity without a recorded failure remains
a separate problem and is tracked separately.

The wire carries the code and a stable English sentence only. The detail — which
library the loader refused — is written to the local log, because
`dictation_error` also travels over the hosted relay and a host filesystem path
is never part of a wire payload. Unless a packaged-runtime failure is recorded or
a retry is in flight, readiness keeps describing what is on disk: a later
`status` request still reports `ready: true` for a complete runtime that exists,
which is exactly what makes the next press retry the load instead of hiding the
button. The cause of such a failure is the shipped runtime itself; see
[Native Dictation Runtime Platforms](native_stt_runtime_platforms.md#relocatable-runtime-every-member-carries-its-own-search-path).

### Where the streaming engine is loaded from

The daemon resolves one directory and hands it to the worker, which passes it to
`initBindings`. Two sources, in order:

1. `agent/native/<tag>/sherpa/` — the packaged payload a released Agent installs
   from its runtime archive;
2. the engine's own package resolution (`sherpaNativeSourceDirectory()`) — the
   directory a source checkout has, and the exact directory release staging
   copies from.

Passing `null` is never an option: the engine would then resolve the library
itself, and on macOS that is `DynamicLibrary.process()`, which only works inside a
Flutter host. A source checkout therefore needs **no staging step** to run
streaming; `ensure_native_stt --stage` remains the packaging path, not a
developer prerequisite.

The same `reason` string is projected twice — as the platform verdict when
`supported` is false and as the readiness reason when it is true. There is no
second status field on the wire.

## The composer control while dictating

The trailing control of the composer's bottom row — the dictation mic plus the
Send/Stop control — lives in **one stable slot** in every layout. The middle
slot keeps the typing chips and the live meter mounted in the same box and
cross-fades them. This is a correctness rule, not a layout preference.

The row is `ComposerModeRow`, always exactly 48 pt tall (key
`composer_bottom_row`). Entering dictation is a 350 ms smoothstep change
(reversible from the current position when pressed during the change; reduced
motion snaps with no ticker, and no controller or meter ticker runs when idle):
the leading add button rotates into x and grows from 30 to 36 pt, the typing
chips stay mounted and change only opacity, clip and transform (faded, clipped
and sunk), and the meter grows in the same middle box. Pointer, focus and
semantics follow the painted fade at one threshold
(`ComposerModeRow.chipsUsableOpacity`): usable at half opacity or above,
excluded below it, in both directions — never keyed to the target state. At the midpoint
the trailing controls swap look: the mic stays the mic until the red look
passes half, and Send dims until then; both are 36 pt circles with stable keys,
taps and semantics. x calls `DictationCubit.abort()` and keeps the composer text
in preparing, listening, finalizing and awaiting-send states. Drafted
attachments and Send stay reachable while dictating; the red Stop keeps waiting
for the final words. The row owns the animation and layout; the composer owns
the control builders and passes the resolved `recordingLook` into the mic and
send controls.

Pressing Send while speaking stops the session, waits for the final transcript to
land in the composer, and dispatches it once. That wait resumes on the control's
own `BuildContext`; when the row moved the control between branches as the
session left `listening`, the element was unmounted mid-wait, the continuation
returned silently, and the message was never sent (v1.0.22, PR337). The
regression is pinned by
`client/test/widget/dictation/dictation_composer_send_control_test.dart`, which
also asserts that the `send_message_btn` element is identical before and after the
session ends.

The trailing control follows the session, not the turn:

| Dictation state | Trailing control | Turn Stop |
|---|---|---|
| listening | **Send** (enabled, even with an empty composer) | hidden — the mic's own Stop is the only stop |
| finalizing / awaiting transcript | spinner (`send_message_waiting_dictation`); pressing it abandons the automatic send and keeps the text | hidden — this branch is evaluated first |
| idle, composer empty | Send (disabled without content) | shown when the turn can be stopped |
| idle, composer holds text | **Send** | hidden until the text is sent or cleared |

The last row is the ordinary typed-text rule, not a dictation exception: unsent
text keeps the turn Stop hidden because the slot is the send action. A send is
always dispatched as `MessageDeliveryIntent.auto`; the daemon alone decides
whether that becomes a steer or a queued turn, so dictation adds no client-side
delivery logic.

## The meter while dictating

The live meter is drawn in the composer row (`dictation_row_meter`) beside the
microphone, inside the same middle box as the typing chips. Its motion comes
from a ticker that runs only while the meter is visible and stops when the
session ends, the widget disposes, `TickerMode` is disabled, `progress` is `0`
(it restarts above `0`), or reduced motion is on.
Loudness is published on `DictationCubit.levelNotifier`, never in
`DictationState` equality: two identical loud chunks used to produce an equal
state, Bloc suppressed the emission, and the bars froze. The adaptive range,
smoother, publish throttle, and notifier reset at every take start and at every
take exit (`stop`, `abort`, `cancel`, `reset`, `close`), so a new session's
first chunk is never skipped and an old take's level never shows in a new one.

Bars follow the approved design (`gen.py` `bars()`): a 30 px strip of 6.2 px
slots travelling at 13.5 slots per second, each bar born as a 3 px tick, growing
with the voice level captured when its slot was born through a 5% birth
envelope (full height within about 0.15 s at 250 px), and shrinking through
the 16% leaving envelope before it vanishes. Bars are born beside the microphone and
travel away from it — left to right in Arabic, mirrored right to left in
English. The widget takes a 0..1 `progress` value (default 1) for the composer
mode change, which scales heights and opacity; reduced motion snaps it and
draws static bars for the present level with no ticker.

The dBFS range is adaptive instead of a fixed `-50..-25` window calibrated on a
weak desktop microphone. Chunks are about 100 ms. The quiet reference is the
lowest chunk of the last 2 s (speech has dips, a steady fan does not); the
floor starts as the lowest of the first 3 chunks clamped to `[-60, -40]` dBFS,
falls to quiet at once, rises towards it by at most 2 dB per second, and never
goes above `-30`. The top is the 90th percentile of the last 4 s of chunks more
than 6 dB over the floor, at least `floor + 22` dB and at most `0` dBFS, so one
knock does not move it and a shout is forgotten after 4 s. The raw level is
`(db - floor - 4) / (top + 3 - floor - 4)`, clamped to `0..1`, then the
present attack/release smoothing (fast attack, slow release); drawn height is
`3 + 27 * level` px at full envelope.
`client/test/unit/dictation/dictation_level_range_test.dart` drives `update()`
through silence, a `-35` dBFS fan, weak desktop speech (`-38` with `-52`
dips), phone speech (`-20..-6`), a knock then `-45` speech, and a 4 s shout
then a `-48` whisper; `client/test/widget/dictation/dictation_meter_render_test.dart`
renders Arabic quiet, normal and loud speech evidence.

### Dictated words rise one by one

Words a dictation write adds appear one by one with rising opacity instead of
suddenly. The fade is visual only: `DictationInsertion` records the changed
range of the write (one timestamp for the whole write; the suffix after the
common prefix with what the session already showed, backed off to a word
boundary so a corrected word fades whole and unchanged words stay solid), the
mic button's write hook hands it to `SlashCommandTextController`, and the
controller splits only that range into per-word spans in `buildTextSpan`.

| Rule | Value |
|---|---|
| One word's rise | 200 ms, smoothstep |
| Delay per word | 35 ms |
| Whole fade ceiling | 600 ms — the stagger compresses for a long final result |
| Reduced motion | words appear at once, no ticker |

Only the colour's alpha changes. The editing value, selection, IME composition
and undo history are never rewritten for the fade: the editor controller owns
the ticker, so replacing the mic button does not interrupt the fade. The ticker
notifies listeners with an unchanged value, and
`ConversationInputPanel` ignores notifications whose value did not change, so a
repaint never reschedules the draft save or re-opens the slash menu. Splitting
happens only between words — never inside one — so Arabic shaping, combining
marks and bidi order are untouched, and a live IME composition is never split.
File and slash tokens in the same field keep their `WidgetSpan`s, and an edit
inside the fading range (typing while dictating, undo) clears the fade.


## The first-use picker window states the channel reason

An empty model list has two causes that look identical and mean opposite things:

- **The daemon answered and listed nothing.** That is the install state, and the
  window says so (`dictationModelRequired`).
- **The transport boundary refused before any command left the Client.** A hosted
  device without `dictation_relay_v1`, a Gateway that refuses the claim, a frame it
  read as malformed, or an outdated Agent raises `dictation_unavailable`,
  `relay_unavailable`, `relay_forbidden`, `relay_invalid_request`, or
  `update_required` from the resolver. Nothing reached the daemon, so the catalog
  is **unknown**, not empty.

The second case renders the localized channel sentence in the empty slot
(`dictationChannelRefusalLabel`), never the install instruction: a device that
cannot relay very likely has models installed, and telling its owner to install
one sends them after the wrong problem. Readiness reasons keep their own banner
(`dictationReasonLabel`), because a device that answered and reported
`model_not_installed` or a missing runtime is a different state with a different
action.

## One channel, chosen in one place

Dictation is transport-agnostic above the transport boundary. The local socket
channel and the hosted relay produce the same `{event, ...fields}` vocabulary, so
the session, the cubit, the insertion helper, and the widgets never branch on
connection scope. Only `DictationTransportResolver.resolve` chooses a channel,
and it fails closed when the hosted prerequisites are missing (no
`dictation_relay_v1`, no account device id, no authenticated socket). The
D-series invariants and the hosted rules live in
[dictation_transport_protocol.md](dictation_transport_protocol.md).

Consequences that are contract, not implementation detail:

- The mic cannot be hidden on a remote device that can relay; it opens the
  picker window or reports the exact reason.
- The device settings page renders the daemon's own `dictation` projection, so
  it cannot describe a state different from the mic.
- A catalog row carries `name` (the model's real name, a proper noun, identical
  in every locale), `description` (a locale map `{en, ar}`, English fallback),
  and the facts `badge` (`recommended|faster|more_accurate|custom`),
  `speed_tier` (1–4, relative), `size_bytes`, `streaming`, and `location`
  (`local` today, `cloud` when the catalog grows one).
- The description is the **one** exception to "the daemon ships no user-facing
  copy": it belongs to the model, so it travels with the model and adding a model
  never requires a Client string. Badges, titles, and every other word stay codes
  the Client localizes.
- A daemon-owned row that is not a model — the `stt.model_path` override — is
  identified by `label_code` (`path_override`) instead, and carries the `custom`
  badge.
- Adding a model is a catalog change only: one entry in `stt_catalog.dart` with
  its name, descriptions, badge, speed tier, and files.

## Driver acceptance seam

A driver-run acceptance leg can execute this same path without a microphone. The
`driver_main.dart` entry installs `dictationCaptureFactory` **before**
`AppProviders` builds the cubit and registers three `ext.sanad_client.*`
extensions:

- `dictation_capture` arms a bounded 16 kHz mono PCM16LE fixture (even bytes,
  at most 60 s, 320..32000-byte chunks every 10..500 ms). A fixture is
  single-use; arming or disarming during an active session is refused, and
  cancellation stops its timer so no late chunk reaches the transport.
- `dictation_probe` counts known dictation/voice event classes plus
device/dictation identity equality, for **both** transports: the relay classes
and the local ones (`stt_status`, `dictation_ready`, `dictation_partial`,
`dictation_final`, `dictation_done`, `dictation_error`). The local channel opens
its own WebSocket, so its events never appear on the main socket: the probe
subscribes to the main socket **and** to the events the cubit consumed from the
dictation transport (`DictationCubit.lifecycleEvents`), which is why a local leg
is evidential without reading daemon logs. A local event carries no identity, so
it is never counted as foreign. It stores no audio, transcript, or per-frame
history.
- `dictation_control` reports the cubit phase, can invoke the existing
`DictationCubit.cancel()` for a live control leg, and reports the **composer**
from the composer's own `TextEditingController` (`compose` →
`present`/`chars`/hash match). Reading the session state instead answered
`present: false, chars: 0` for a session that had just produced a transcript,
because the cubit drops its text when the session settles while the editor keeps
it. It locates the composer with the inspector's whole-tree traversal
(`findElementByKey`), never a visited-element cap: a bounded walk answered
`composer_not_mounted` on every Home with history while `inspect_ui` found the
same key instantly.


Committed acceptance audio:

| Fixture | Leg | Paired model | Shape |
| --- | --- | --- | --- |
| `client/test/fixtures/dictation/en_streaming_quick_brown_fox.pcm` | English streaming | `en-streaming-zipformer-kroko-2025-08-06` (any English streaming entry) | PCM16LE, 16 kHz mono, 2.7 s |
| `client/test/fixtures/dictation/ar_batch_dictation_check.pcm` | Arabic batch | `egy-whisper-turbo-ggml-q8` (default) | PCM16LE, 16 kHz mono, 4.9 s |

**A fixture is only meaningful against its paired model.** English audio decoded
by the Arabic q8 entry produces an empty final and **no error** — the engine is
working, the language does not match — so a leg that pairs the wrong model reads
like a product failure. Select the model the fixture belongs to (`select`) before
arming it, and select the Arabic entry back when the leg is done.

Both files are raw PCM (no container header), so a leg arms them without
conversion; `test/unit/dictation/dictation_audio_fixtures_test.dart` asserts
their shape and that they are not silence. Regenerate with macOS `say` plus
`afconvert -f WAVE -d LEI16@16000 -c 1` and strip the 44-byte header, or any
16 kHz mono PCM16LE encoder.

Production `main.dart` never installs the seam, so the real microphone remains
the default. Every response is a boolean, count, or phase: audio, transcript
bytes, and daemon messages never cross the driver surface. A VM-only service
extension is only reachable when the selected Client actually exposes a usable
DDS VM URL; that is an environment prerequisite, not something this seam
provides.

## Related

- [Experimental Realtime Voice](voice_streaming.md) — the duplex voice path,
  which is a different feature.
- Plan and verification record:
  [voice02-local-dictation](../plans/tasks/voice02-local-dictation.md).
