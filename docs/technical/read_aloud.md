---
title: "Read Aloud"
description: "How the Client reads a final answer aloud: the drawn Markdown blocks become spoken sentences, the Agent speaks them one by one, and the present sentence is highlighted; what is read or skipped, the wire events, playback, and the button states."
---

# Read Aloud

`spokenSentencesFromBlocks` (`client/lib/features/read_aloud/domain/spoken_text.dart`)
turns a reply into the sentences to read aloud, in order. `ReadAloudCubit`
asks the Agent to speak them and plays the sound.

## Button and lifetime

A final answer shows one icon beside Copy while the presented Agent is online
with a ready route, no voice call is active, and the Agent knows read-aloud:
either the capability key `read_aloud` is present as a boolean or, over the
cloud relay, `read_aloud.state {request_id}` is answered with a boolean
`available` in `read_aloud.state_result`. The value is readiness: true means
a voice can speak now, false means known but not ready, and the speaker
still shows. An absent or malformed key, or an unanswered question, is an
older Agent and shows nothing. The Gateway's capability projection drops `read_aloud`, so a phone over
the cloud relay asks the Agent over the generic device command. That answer
counts only for the present device, wire target and connection: losing or
changing the route drops it, and a late answer of an old connection is ignored.
The question goes out when the route appears or changes and after each
successful capability refresh, even one with unchanged values; triggers
arriving together share one question, and the local route uses only the
declared capability. An unanswered question clears the hosted answer at timeout,
so an older Agent shows no button and no error. The icon is a
speaker, a blue loading ring, blue outlined pause, then blue outlined resume,
and the speaker again at the end. It is the first footer action, followed by
Copy, at the leading edge in either text direction.
Pressing the loading mark pauses too. Nothing is read without a press. A press
while known but not ready sends no speak command and opens the same voice
window a long press opens; closing that window never starts a reading, and
once it has stored a usable voice (or the Agent announces ready) the next
press reads. Ready turning false during a reading stops the reading, but the
speaker stays. A long press in any state (touch, mouse or semantics) opens the same one read-aloud voice window as the Models page Change action (`showReadAloudChangeSheet`, cards 885/1434) for this conversation's device, with the same changed-device guard; a running reading goes on while it is open, while opening the window from a paused reading stops that reading, and its Add provider row opens the same add-provider flow as from the Models page. After a successful delete, install or choice for this device the window refreshes the device's capabilities, so the cloud route re-asks `read_aloud.state` and the local route re-reads the declared capability at once.
Samples in the window keep working while not ready. The window opens on the choice `read_aloud.state_result` states at that moment (provider, model, voice, beside `available`), the cubit re-reads it after a pick so the next reading uses it, and an unanswered state marks nothing. It shows the last voice list and voices cached for the device in the first frame and re-reads quietly, as described under [Choosing the voice](#choosing-the-voice-on-the-models-page-and-the-read-aloud-button-cards-861-885-1434).

`ReadAloudScope` wraps the open conversation and owns the one cubit, so a
second answer replaces the first, and another conversation, another device,
leaving the page, losing the connection, or starting a voice call stops the
sound. A call and reading share the one native output of `mp_audio_stream`, so
they exclude each other. Availability updates on route, presence, capability,
and call changes, independently of conversation builds. An error shows one
short localized message and brings the speaker back. This includes an unavailable
native audio library and 30 seconds without audio or a terminal event for the
current sentence.

## Wire and playback

`ReadAloudClient` sends `read_aloud.speak {request_id, reading_id, seq, text,
voice}` for one sentence and `read_aloud.cancel {request_id, reading_id, seq}`
over the device's current connection. One reading id is generated for each
start and resume, and `seq` increases with each command of that reading. The
Agent keeps per Client the highest accepted number of its last four readings
and, for 30 s, up to 32 cancelled request ids: a command whose number is not
newer is dropped, and a late `speak` of a cancelled request or of an older
number is answered `read_aloud.done {cancelled: true}` and never queued. Thus a
stop pressed right after a press stops the sound whichever command arrives
first. A Client without these fields keeps the older behaviour.

The Agent answers with `read_aloud.audio {request_id, seq, sample_rate, pcm}`
(base64 of 16-bit little-endian mono) and exactly one
`read_aloud.done {request_id, cancelled}` or `read_aloud.error {request_id,
code}`, where the code is `not_installed`, `unsupported_language`,
`missing_key`, `limit`, `terms_required` (the provider refuses the voice
until the account accepts that model's terms), `reading_active` (a sample
asked while a reading of the same Client is live), or `failed`.

On the local connection the next sentence is asked for when the present one
starts to sound, never further ahead. Over the cloud relay at most one sentence
is in flight: the next one is asked 500 ms before the present sound ends (or at
once when less time is left), so a silent disconnect wastes at most one
sentence. The next sound waits in the Client until the present sentence ends;
that moment comes from the number of samples, because the audio package reports
no position. A heading is followed by a short pause, and after the last sentence
the output stays open 200 ms so the sound still buffered in it is heard. The
output is opened without the package's recovery threshold (100 ms by default),
which would keep a shorter tail silent after an underrun. Pause silences the output
at once and cancels both requests; resume asks for the same sentence again.

On phones only (`PhoneReadAloudSession`, `audio_session`), the reading holds
the spoken-audio session: iOS `Playback` category (required for the
`spokenAudio` mode; Apple's category table lists neither `Playback` nor
`PlayAndRecord` as silenced by Ring/Silent) with `spokenAudio` mode, Android
speech attributes with transient audio focus. `mp_audio_stream` uses
miniaudio with its default context configuration, which sets iOS
`PlayAndRecord` + `DefaultToSpeaker` and activates the session every time it
opens, so that category would win over any configuration made beforehand,
and `spokenAudio` cannot be used with it. One player-owned, generation-
stamped session lifetime therefore opens the stream empty, awaits the
post-open configuration and focus before the first PCM is queued (denied
focus is the normal playback failure), and does not reacquire for a second
sentence on the already-open stream. Pause, stop, or an interruption during
that setup cancels the generation and silences the output immediately.
A phone voice call or dictation waits for any in-flight session work and
release before starting its own audio, so no stale read-aloud write can
reach it; dictation also blocks a new read-aloud output while recording.
Closing the output (pause, stop, end, failure, leaving) relinquishes the
session/focus. Android clears even a denied focus request because the
plugin retains it. An interruption (a call, another app taking focus) pauses the
reading at the present sentence exactly like the user's pause and never
resumes it by itself when the interruption ends. Desktop and web never touch
the session. Only a real iPhone/Android can prove the category/focus
behavior, interruption delivery, and the speaker route.

## Highlight

`ReadAloudHighlight` paints the present sentence behind the finished layout,
so a new sentence is one repaint: no Markdown is parsed, built, or laid out
again, and the renderer is unchanged. It walks the painted paragraphs and the
`spokenTextOfBlock` strings together, comparing letters and digits only, and
looks past text that only one side has (list numbers, code labels, raw tags).
The alignment and the sentence's ranges are kept while the painted paragraphs
and the width stay the same, so repainting does not walk the text again.
Each painted line box has rounded corners and side padding, without changing
the text layout.

## Input: the blocks really drawn

The caller passes the parsed blocks the renderer actually drew — the
renderer exposes them as clones in draw order through
`MarkdownBlockBodyState.drawnBlockAsts`, the sticky whole-document fallback
included as a single block. This layer neither splits nor parses, so
sentences always address drawn content even when the drawn partition
differs from a fresh split of the final text.

## One string per block, with skipped ranges

`spokenTextOfBlock(ast)` builds, for one drawn block, a single plain string
of its visible text plus the ranges that are not spoken (code, addresses,
paths, emoji, and the like) and the unit ranges (paragraphs, headings, and
table header rows). A `SpokenSentence` is then `(blockIndex, start, end)`
with character offsets into that string, and its `text` is the slice with
the skipped ranges removed — one space where a removal fell between two
words, so words are never glued across a removal. There are no text-node
indexes anywhere: an empty text node adds no characters and moves nothing,
and inline formatting inside a word (bold across part of a word) has no
border in the string, so nothing splits there.

The highlight reuses this one helper (`spokenTextOfBlock`), so the offsets
it paints are the offsets produced here, never a second counting of its own.

Block traversal is iterative. Trailing punctuation and tag-like runs are
scanned without backtracking; the cutter sorts and merges the skip ranges
and walks them forward. Pathological trees — a
text node of repeated `()` pairs, one 200k-character token, 200k spaces, a
199999-period run, or `<b ` repeats with or without a closer — finish in
well under a second and never throw.

## What is spoken

Read: text, headings, list items, quotes, link labels (below), and the
header row of a table (cells joined by `،` for Arabic headers, `,` otherwise).
Not read: code blocks and inline code, addresses and file paths, emoji and
other pictographs (a whole keycap sequence goes; ordinary digits stay),
formatting marks, table body rows, images, raw HTML, and horizontal rules.
Punctuation inside a skipped range does not end a sentence. A sentence left
without a letter or a digit is dropped, and removals leave no double spaces. Underscores inside a word stay (`snake_case_names` is
read as written); a bracket pair is skipped only when a skipped range lies
inside it and at most five letters remain, so `(not)` and other short
qualifiers stay while `(with \`x\`)` or `(https://example.com)` disappear
with their closer.

A link is judged by its visible label alone: an address-like label (URL,
bare domain, e-mail, or path) is not read, while any ordinary label is read
whatever the destination. The same address/path rules apply to plain text,
except that numeric slash text (`24/7`, `3/4`, dates) and `and/or` are read.
A hostname-shaped label ending in a two-letter country suffix (`Example.de`,
`example.co`) counts as an address, except for known file endings (`md`,
`py`, `js`, `ts`, `sh`, `go`, `rs`, and the like) — `notes.txt`, `file.py`,
and `notes.md` stay readable as file names.

Sentences end at `. ! ? ؟`, the ellipsis, or the end of a paragraph,
heading, list item, or table header row. Dots inside numbers, versions,
one-letter abbreviations, file names, and times do not end sentences.
Sentences longer than about 250 characters are cut at `، ؛ , ; :` or, failing
that, at a space — never between two digits and never at a space between
two digits, so times and space-grouped numbers are not split; a single
token longer than the limit is cut at the limit. Numbers, percent signs,
and currency stay as written; the voice engine speaks them.

## Ownership and limits

`spoken_text.dart` builds one block's string and its skipped and unit
ranges; `sentence_cutter.dart` cuts that string into sentences and derives
each sentence's spoken text. Parsing already happened in the renderer, so
parser failures and deep nesting are not this layer's concern. This layer
only produces sentences; `ReadAloudCubit` hands them to the voice one by one.

## Read-Aloud: Egyptian Voice helper and Agent worker

The Agent can turn a sentence into sound with the Egyptian voice (two voices,
Egyptian Arabic with English words mixed in). The voice lives in a separate
GPL-3.0 helper program; the Agent starts it as a child process and talks to it
over stdin/stdout JSON lines. The Agent owns the package catalog and installer.
The `read_aloud.package` command works on both transports and only an explicit
`install` action starts a download. The voice window's local row drives it
(task 1447; see [Choosing the voice](#choosing-the-voice-on-the-models-page-and-the-read-aloud-button-cards-861-885-1434)).

### Layout

- `tools/tts_egyptian/` — the helper source (`helper.py`), its PyInstaller spec
  (`eghelper.spec`, GPL-3.0-only SPDX), `NOTICE`, `LICENSE` (GPL-3.0) and
  `README.md` with the exact upstream revisions/checksums and the build
  commands. `pins.txt` pins every fetched file (Python archive, wheels, model
  repository files at Hugging Face commit `608ae276…`) by SHA-256;
  `build_helper.sh` (macos-arm64, macos-x64, linux-x64, linux-arm64) and
  `build_helper.ps1` (windows-x64) build one target each and write
  `eghelper-1.0.0-<target>.tar.gz` with `manifest.json`, `LICENSE` and
  `NOTICE` in its top folder. Both apply
  `windows_frontend.patch` to the verified frontend to select `espeak-ng.exe`
  on Windows and use UTF-8 for espeak; the helper's JSON pipes also use UTF-8.
  On Windows the CMake generator falls back from Visual Studio 17 2022 to
  Visual Studio 18 2026 when only the newer compiler is installed, and
  `windows_espeak_has_include_next.patch` gives the espeak compat shims a
  `__has_include_next` fallback (0) for MSVC versions without the directive.
  `check_helper.py` writes that manifest and compares the archived copy with
  the verified folder (digests, sizes, executable bits, the lowest macOS
  version of each target Mach-O slice — 14.0 for arm64 from onnxruntime
  1.32.0, 13.4 for x64 from
  onnxruntime 1.23.2, the rest built for 12.0 — and one spoken Egyptian sentence
  that must not be silent). `.github/workflows/tts-helper-manual.yml` builds
  one target or all by hand only: read-only token, no secret, no release,
  artifacts only, never referenced by `ci.yml` or `release.yml`. No binary,
  model, dictionary or lexicon data is tracked.
- `agent/lib/infrastructure/tts/tts_engine.dart` — the small engine boundary:
  `voices`, `speak(text, id, voice, speed) -> Stream<Uint8List>` of 24 kHz
  mono 16-bit little-endian PCM, `cancel(id)`, `close()`, and the typed
  `TtsException` (`code`, `message`).
- `agent/lib/infrastructure/tts/cloud_tts_bindings.dart`,
  `gemini_tts_binding.dart`, `elevenlabs_tts_binding.dart`,
  `cartesia_tts_binding.dart`, `openrouter_tts_binding.dart`,
  `groq_tts_binding.dart`, `deepgram_tts_binding.dart`,
  `cloud_tts_engine.dart` and
  `read_aloud_source.dart` — the cloud voice binding interface/registry and
  shared helpers, one file per provider wire, its engine, and the stored voice
  choice; see [Cloud voice: Gemini](#cloud-voice-gemini-task-1374), [Voice-only
  providers: ElevenLabs and Cartesia](#voice-only-providers-elevenlabs-and-cartesia-task-1383)
  and [Cloud voice: Groq and Deepgram](#cloud-voice-groq-and-deepgram-task-1394).
- `agent/lib/infrastructure/tts/tts_egyptian_config.dart` — the timing and
  boundary constants: idle timeout 2 minutes, ready timeout 60 seconds,
  shutdown timeout 3 seconds, progress timeout 15 seconds, daemon exit-close
  bound 500 ms, stdout line byte limit 16 KiB (`egyptianTtsMaxLineBytes`), and
  largest PCM chunk 4096 bytes (`egyptianTtsMaxChunkBytes`). The helper folder
  comes from the existing configuration owner:
  `ModelAwareRuntimePolicy.ttsEgyptianHelperDir` (`tts.egyptian_helper_dir` in
  `<sanadHome>/config.yaml`; a wrong-shaped `tts` block fails the strict loader
  at startup). When the key is absent the helper folder is the folder the voice
  package for this device installs into,
  `<sanadHome>/models/tts/eghelper/<version>/<target>/`; a typed key wins.
- `agent/lib/infrastructure/tts/tts_voice_catalog.dart` — the pinned package
  catalog: one `TtsVoicePackage` row per shipped target (`macos-arm64`,
  `macos-x64`, `windows-x64`, `linux-x64`, `linux-arm64`; Windows arm64 has no
  row because the Agent ships no build for it) carrying the package version,
  address, SHA-256, packed and unpacked size, and the members that must keep
  the executable bit. Version 1.0.0 is published in the
  `SanadAgent/sanad-egyptian-voice` repository's GitHub release `v1.0.0` at
  `https://github.com/SanadAgent/sanad-egyptian-voice/releases/download/v1.0.0/eghelper-1.0.0-<target>.tar.gz`,
  and all five rows carry that address, the archive's SHA-256, its packed
  length and its unpacked length (sum of regular file sizes). A row without
  an address or digest would be the `not_hosted` state, and
  `currentTtsVoicePackage()` answers null on a target with no row
  (`unsupported_platform`). A new version needs a new release in that
  repository publishing all five target archives, then the five catalog rows
  updated together: version, release URL, SHA-256, packed bytes and unpacked
  bytes for every target.
- `agent/lib/infrastructure/tts/tts_voice_store.dart` — `TtsVoiceStore` installs
  and deletes the package under `<sanadHome>/models/tts/eghelper/`: the archive
  downloads to `.partial/eghelper-<version>-<target>.tar.gz` through the shared
  resumable transfer (`agent/lib/infrastructure/stt/artifact_transfer.dart`,
  the same one dictation uses: `Range` resume, bounded retries, digest while
  writing), and a cancel keeps the partial so a later install resumes it. A
  cancel is honoured after the last chunk and again after unpacking, before the
  swap: the checked archive stays and the retry reuses it without downloading
  again. The digest is compared with the pinned SHA-256 before anything is
  unpacked; a mismatch deletes the partial and extracts nothing
  (`checksum_mismatch`). The free-space guard charges the archive plus the
  unpacked size and the shared 256 MB margin before the first byte
  (`storage_full`), and a starting address must be https on the pinned
  GitHub release path for the `SanadAgent` repository named in the catalog URL,
  or loopback with the injected test transport
  (`download_failed`). Redirects are followed by the store, never
  automatically: at most five hops, every one https, only the pinned repository
  path on github.com and `*.githubusercontent.com` (a loopback fixture only to
  loopback), so a redirect cannot move the request to another host or downgrade
  it; dictation keeps its automatic redirects. The archive is unpacked into a
  private `.staging/<target>` folder. The release archive wraps its members in
  one `eghelper/` folder (`tar -czf … -C dist eghelper`). The store unwraps it
  only when it is a real directory and the sole top-level entry; otherwise it
  checks the entire unpack folder as a flat package. It allows regular files,
  directories and links that stay inside the package (each macOS and Linux
  archive carries one internal symlink). The unpacked total may not exceed the
  declared unpacked size plus 5 %, and every declared executable must exist
  (and keep its +x bit on POSIX). A failure removes the staging folder
  (`extract_failed`); no listing pass or tar parser runs, because the digest pins the
  content. One change runs at a time per store: a second install of the same
  target joins the running one, any other install or a delete is refused with
  `busy`. The partial, the staging folder and the rollback folder are per
  target, and an install first restores a `.rollback/<target>` left without a
  current folder. Activation quiesces the running helper through
  `EgyptianTtsWorker.withPackageStopped`: in-flight requests and new reads during
  the swap fail with `stopped`. After the swap the same worker starts the new
  helper on the next sentence. A helper from an explicitly configured folder is
  not stopped by package changes. The previous folder is parked in
  `.rollback/<target>`, the staged folder moves in, the old one is restored on
  failure, and the archive is deleted after the swap; `delete` quiesces the
  helper the same way and removes the installed folder (refusing a package a
  sentence is sounding from belongs to the owner that knows the session). No
  helper is started and nothing is unpacked before the digest matches.
- `agent/lib/infrastructure/tts/egyptian_tts_protocol.dart` — the wire owner:
  `TtsLineBuffer` caps every stdout line's bytes before UTF-8/JSON decoding and
  `decodeTtsFrame` validates frame field types, returning typed frames or
  throwing `TtsProtocolException`.
- `agent/lib/infrastructure/tts/egyptian_helper_session.dart` — one child
  process from spawn to reap: stdout reading, the `ready` handshake and its
  timeout, `write`, and the single teardown path (`stop`) that reports the
  failure once, sends `quit` when asked, waits for exit, kills on timeout,
  closes the pipes and clears the owner's reference. Duplicate stops share one
  future. An unexpected exit, a closed stdout without exit, a protocol
  violation and an explicit stop all go through that same path.
- `agent/lib/infrastructure/tts/egyptian_tts_worker.dart` — `EgyptianTtsWorker`:
  owns requests, cancellation, the progress watchdog, idle stop and the crash
  ceiling. Its lifecycle states are `TtsWorkerState.stopped`, `starting`,
  `ready` and `stopping`. Every request waits on the shared ready future; a
  request cancelled before it was sent (cold start or queued) is dropped
  locally and never written to the helper. Cancelling a sent id records it in
  a cancelling set so late `sound`/`done`/`error` frames of the old id are
  ignored until its `done`, which makes immediate id reuse safe. The helper
  restarts once after a crash (`helper_crashed` on the request that crashed),
  and a second crash without a successful `done` stops restarting. A missing
  helper folder is the `not_installed` state (`isInstalled == false`; `speak`
  errors with that code), never a construction failure. The helper receives
  only a minimal environment (`PATH`, `LANG`; `SYSTEMROOT` and `PATH` on
  Windows), never Agent secrets.
- The daemon resolves one `EgyptianTtsWorker` through DI (lazy), with its
  config built from `getIt<Config>().modelAwarePolicy.ttsEgyptianHelperDir`.
  The daemon's exit paths (`TerminationCleanup` and
  `DaemonRestartCoordinator.beforeDaemonExit`) call
  `EgyptianTtsWorker.closeStarted()`: it closes only workers that were actually
  built, never constructs one or reads configuration, never throws, and each
  close is bounded by `egyptianTtsExitCloseTimeout` (500 ms). The executable is
  `<helperFolder>/eghelper` (`eghelper.exe` on Windows).
- `agent/lib/interfaces/runtime/read_aloud_session_owner.dart` —
  `ReadAloudSessionOwner`: the one queue of all Clients in front of the engine.
  It speaks one sentence at a time, cuts the sound into events, sends the single
  end, and maps engine codes to the three wire codes.
- `agent/lib/interfaces/platforms/sanad_gateway/handlers/read_aloud_command_handler.dart`
  — `ReadAloudCommandHandler`: reads speaking, cancellation and the voice list
  and choice commands and answers their sender. `agent/lib/core/di_read_aloud.dart`
  wires it to the one session owner, the stored choice and the provider
  directory.
- `agent/lib/infrastructure/tts/read_aloud_state.dart` — the wire voice rows and
  the stored-choice state shared by the voice commands and the Models and
  Providers page reader.

### Gateway wire

The commands, events and limits a Client sees are in
[Communication Protocols](communication_protocols.md) §B.7. The hosted path is
not released: the Gateway drops `read_aloud`, so hosted Clients do not show the
button or send these commands. The “read aloud from the phone” card must:

- Preserve the `read_aloud` capability through Gateway registration and forwarding.
- Preserve hosted `speak`/`cancel` arrival order.
- Cancel only the originating Client’s work when its hosted connection disconnects.

On the released local path:

- **Pieces.** The helper sends 4096-byte chunks. Chunks that arrive together
  travel in one event of at most `kReadAloudMaxPcmBytes` (48 KiB of PCM, which is
  64 KiB of base64). Sound never waits longer than one event-loop turn for other
  chunks.
- **Who asked.** A local Client is identified by its socket. Only that socket
  receives the audio and can cancel the request.
- **Who left.** A closed local socket cancels its own requests. No terminal
  event is sent to the closed socket.
- **Codes.** Engine `not_installed` stays `not_installed`;
  `nothing_to_pronounce` and `unsupported_language` become
  `unsupported_language`; the cloud voice's `missing_key`, `limit` and
  `terms_required` keep their own codes; every other failure, a text that is
  empty or longer than `kReadAloudMaxTextLength`, and an unknown voice become
  `failed`.

### Helper protocol (version 1)

One UTF-8 JSON object per line; stdin carries commands, stdout carries answers.
Voice ids are `male` = 0 and `female` = 1; sample rate is 24000.

- helper → `{"type":"ready","protocol":1,"sample_rate":24000,"voices":{"male":0,"female":1},"chunk_samples":2048,"max_phonemes":512}`
- → `{"cmd":"speak","id":"...","text":"...","voice":0|1,"speed":1.0}`
  - ← `{"type":"sound","id":"...","seq":0,"pcm":"<base64>"}` — 16-bit PCM, at most 2048 samples per line (4096 bytes)
  - ← `{"type":"done","id":"...","cancelled":false,"audio_s":3.648}`
  - ← `{"type":"error","id":"...","code":"...","message":"..."}`
- → `{"cmd":"cancel","id":"..."}` — the helper registers the request with its
  cancel event as soon as the line is read, answers at once with
  `{"type":"cancelled","id":"..."}`, checks the cancel event before the front
  end and before every `sound` line, and ends a cancelled speak with `done` and
  `"cancelled":true` (a queued request never reaches the front end).
- → `{"cmd":"quit"}` — exits 0 with no answer. Closing stdin stops all work at
  once; the helper also arms a 1 s hard-exit grace so a native call cannot keep
  it alive.

Worker limits: a stdout line larger than 16 KiB (terminated or not) is a
`protocol_error` before decoding; non-object JSON and wrong field types in any
frame are a `protocol_error`; a non-JSON line is ignored so a library warning
cannot break a sentence. While a sent sentence runs, each valid frame resets
the 15 s progress watchdog; no frame for 15 s tears the helper down with
`helper_stalled`. A child whose stdout closes while the process still lives is
treated as a crash and killed/reaped. The worker adds `not_installed`,
`helper_failed`, `helper_crashed`, `ready_timeout`, `protocol_error`,
`helper_stalled`, `bad_request`, `stopped` and `closed` to the stable helper codes
(`bad_message`, `unknown_command`, `unsupported_voice`, `invalid_speed`,
`empty_text`, `nothing_to_pronounce`, `too_long`, `synthesis_failed`,
`lexicon_missing`, `model_missing`).

The model takes at most 512 phonemes per utterance (32 s of audio); the helper
splits longer text itself, sentence by sentence and then at clause borders
(commas and the like, otherwise between words). The helper writes nothing to
disk and opens no network; ONNX Runtime telemetry is disabled before the runtime
loads (`ORT_DISABLE_TELEMETRY=1`, plus `onnxruntime.disable_telemetry_events()`
before the first inference session), so a sandboxed helper with network and
file writes denied leaves stderr empty and reports no telemetry line.
The prebuilt lexicon cache (`tags-9-9e33178ba7db0eee.tsv.gz`) is required: when
it is missing the helper answers `lexicon_missing` and never attempts to build
it. The native espeak-ng build reads its data path through the Windows ANSI
code page, so on Windows the helper hands espeak the ASCII 8.3 short path of its
own `espeak/` folder when available for a non-ASCII path. If the original path
cannot round-trip through the ANSI code page and there is no usable alias,
the helper answers `lexicon_missing` with an 8.3 path diagnostic.

### Licence border

The helper as a whole is GPL-3.0-only, a modified work assembled from the
components listed in `tools/tts_egyptian/NOTICE` (the tiny-voca Egyptian model
and `arz_frontend` by oddadmix, Apache-2.0; `dizione` by n4ze3m, Apache-2.0;
the oddadmix espeak-ng fork with the Cairene `arz` voice and `tools-arz`,
GPL-3.0; ONNX Runtime, MIT; NumPy, BSD-3-Clause; Python; PyInstaller). The
Sanad Agent stays MIT and only exchanges text and PCM over a pipe with the
helper; no upstream code is copied into the MIT part of the repository. The
helper's source and build recipe are this `tools/tts_egyptian/` folder, which
serves as the GPL Corresponding Source together with the upstream sources it
names.

## Cloud voice: Gemini (task 1374)

The official pages were read on **2027-01-01**:
<https://ai.google.dev/gemini-api/docs/speech-generation>,
<https://ai.google.dev/gemini-api/docs/models/gemini-3.8-flash-lite-tts> and
<https://ai.google.dev/gemini-api/docs/models/gemini-3.8-flash-tts>. Speech
generation needs API version `v1beta`: `POST /v1beta/interactions` with
`stream: true` returns headerless raw `audio/l16` — 24 kHz mono 16-bit
little-endian PCM — in `step.delta` events whose `delta` is `type: "audio"`
with base64 `data`, the same PCM format the Egyptian voice uses. Both
`gemini-3.8-flash-tts` and `gemini-3.8-flash-lite-tts` list Egyptian Arabic in
the language table and accept 8,192 input tokens. The default model is
`gemini-3.8-flash-lite-tts` and the default voice `Kore`; both 3.8 models and
the 30 prebuilt voices are offered.

### Binding

`agent/lib/infrastructure/tts/cloud_tts_bindings.dart` owns the binding
interface, the registry, and the shared bound-GET/cache and raw-PCM helpers;
each provider wire lives in its own part file (`gemini_tts_binding.dart`,
`elevenlabs_tts_binding.dart`, `cartesia_tts_binding.dart`,
`openrouter_tts_binding.dart`, `groq_tts_binding.dart`,
`deepgram_tts_binding.dart`), so adding a provider does not reopen the
others. Gemini's generation page does not state gender. The
[Google Cloud Chirp 3: HD voice-options table](https://cloud.google.com/text-to-speech/docs/chirp3-hd#voice_options)
identifies the same 30 named voices; both the Gemini binding and OpenRouter's
Gemini entries use that table for gender only. It does not supply languages
for these bindings, and no gender is inferred for other voices.

A binding describes one provider only:
its pinned HTTPS origin,
one POST request per sentence or part (relative path, query, every header with the
credential included, JSON body) and a decoder that turns the answer bytes into
24 kHz mono 16-bit little-endian PCM, plus a default model and voice, the
models it offers, its voices (id, name, provider-stated language/accent tokens
in `languages`, and gender only when a source states it), the largest text one request carries (2000
for the read-aloud sentence bound, 200 for Groq's official request limit), and
`acceptsLanguage`, which refuses a text a voice cannot read before any request
(Deepgram's Arabic refusal). Voices are asked with the asynchronous
`voices(...)`: a fixed catalog (Gemini, Groq, Deepgram) answers at once, while
a provider that keeps voices on the account performs one bounded cached GET
(see the voice-only section below). The user chooses provider, then model, then
voice, like chat; the stored choice names all three. Bindings are looked up by
provider template and checked with `offers(model, voice)`. A further provider
is one more binding, never a new engine; no resampler and no mp3 decoder exist
here, and the only container reader is Groq's strict WAV header reader.

The Gemini binding posts JSON to `https://generativelanguage.googleapis.com`
`/v1beta/interactions` with `x-goog-api-key` and `stream: true`, and decodes
the SSE stream: a `step.delta` whose `delta` is `type: "audio"` carries base64
`data` and `mime_type: "audio/l16"`; `interaction.completed` (status
`completed`) in a fully framed SSE event is the provider's own end; `error`
refuses the sentence. HTTP EOF does not complete an unterminated SSE event. The
shape is grounded in the Interactions API schema
(<https://ai.google.dev/api/interactions>, read 2027-01-01) and the offline
fixture `agent/test/tts/fixtures/gemini_sse_stream.txt`; no live request was
made. Bytes of any other `mime_type` (for example `audio/wav`) are refused,
never read as raw PCM.

### Engine and key

`agent/lib/infrastructure/tts/cloud_tts_engine.dart` (`CloudTtsEngine`) is the
single owner of the POST, cancel, redirect, answer size and answer time limits,
and works for any binding: it resolves the request on the binding's pinned
HTTPS origin (a path or query cannot leave it), reads the connection and key
from `CloudProviderDirectory`/`ProviderRuntimeCloudDirectory` (key by instance
UUID, at speak time), sends the key only in the binding's headers (never in a
URL, log or error), and refuses redirects through the shared
`denyCloudRedirects` helper of `cloud_batch_transport.dart`. An answer is
successful only with valid non-empty even-length sound **and** the provider's
own end: an empty answer, metadata only, a cut stream, an unreadable event or a
refused format is `failed`, with no retry. All parts of a sentence share a
size cap (`kMaxCloudTtsAnswerBytes`, 8 MiB) and a deadline
(`kCloudTtsAnswerDeadline`, 60 s); past either the request is aborted and the
sentence fails without a retry. A refusal whose JSON `error.code` is exactly
`model_terms_required` is the typed `terms_required`; a 429, or a 403 whose
body mentions quota, is the typed `limit`; a missing connection or key is
`missing_key`. A provider refusal logs one warning with the provider template
and HTTP status and the provider's error code only when it matches
`^[a-z0-9_]{1,64}$` — never the provider's message, the spoken text, a URL or
the key — and the generic "Read aloud failed" line is not logged for it. A text longer
than the binding's `maxCharacters` is `failed` before any request unless Groq
can split it as described below. The Agent refuses a detectable script
mismatch before any paid call (`unsupported_language`). It does not guess
which language a sentence uses within a shared script: the selected voice
still receives it, and the provider may charge for the request even if the
user stops playback.
`cancel(id)` closes the HTTP request and the output stream at once, and late
sound is dropped; the session owner still speaks one sentence at a time, so no
batching is added. Dart's opt-in non-product HTTP profiler captures request
headers and body, so it stays off for credentialed voice requests.

### Stored choice and capability

`agent/lib/infrastructure/tts/read_aloud_source.dart` stores the choice at
`<sanadHome>/models/tts/read-aloud-source.json`: absent means the local
Egyptian voice, `local` is the same and may record the chosen local voice
(`voice`: `male` or `female`), and `cloud` names a provider connection, a bound
model and a voice id (`Kore`, `Puck`, …). An unreadable file is its own error
state. Nothing switches the voice on its own: a missing or failed local helper
never becomes a cloud voice, and a cloud failure never becomes the local voice.
A cloud connection can be used only from what the Agent already knows locally:
its template has a voice binding, a key is stored, and the credential is not
known invalid (`relogin_required`, `expired`, or an expired sign-in token, or a
connection marked `needs_auth`). The same rule (`readAloudCloudProblem`) is used
by options, selection, the stored-choice state and capability, and makes no
network call. A stored choice that becomes unusable later stays stored and
reports the true reason (`missing_key` or `sign_in_invalid`), never a fallback.
`ReadAloudSourceStore.write` serializes overlapping writes with one staging
file and returns the state of the caller's own write. The `read_aloud`
capability is true when the chosen voice can work under the same rule. Unknown
stored voices fail before a request is sent. `read_aloud.select` (task 1384) is
the one command that writes the choice. An ordinary reading speaks with the
stored local Egyptian voice (`male` or `female`); with no stored voice it keeps
the caller's `voice` and default as before.

## Voice list and choice commands (task 1384)

`ReadAloudCommandHandler` owns `read_aloud.options`, `read_aloud.voices` and
`read_aloud.select` beside `speak` and `cancel`, and is registered in
`agent/lib/core/di_read_aloud.dart`. `SanadGatewayBehavior` routes all these
commands before the protocol bridge on both the local and the cloud transport,
so no Gateway change is needed.

- **`read_aloud.options`** answers `read_aloud.options_result`: `local_models`
  (one row: `id: eghelper`, `name`, `installed`, `download_bytes` and its
  `default_voice` and `voices` with `id`, `name` and `gender`) and `providers`: every usable stored
  connection whose template has a cloud voice binding, with `provider_id`,
  `name`, `models` (`id`, `name`, `voice_count`), `default_model`, `default_voice` and
  `voice_count` (distinct voice IDs across the fixed catalog's models, counted locally and
  kept for older Clients; each model's `voice_count` is that model's own count; for a
  provider whose voices are listed from the account both counts are unknown, `null`,
  because options never asks the account). It reads disk and the provider runtime only,
  never the network.
- **`read_aloud.voices`** `{provider_id, model}` (`provider_id: local` or a
  connection UUID) answers `read_aloud.voices_result` `{voices}`: `id`, `name`,
  `gender` only when the source states it, and `languages` (every
  provider-stated token) only when the source states any. A fixed catalog answers locally
  for the requested model;
  an account provider performs the binding's bounded voice-list GET (the only
  command beside select that may await that list). Refusals: `invalid_request`,
  `provider_not_found`, `unsupported_provider`, `unknown_model`, `missing_key`,
  `sign_in_invalid`, `provider_changed`, `failed`. A removed connection or a
  changed key invalidates the pending account lookup; it is not retried for
  the new account.
- **`read_aloud.select`** `{provider_id, model, voice}` validates the connection,
  binding and local usability rule (key present, sign-in not known invalid),
  model and voice before writing (for an account provider, the voice must be in
  the provider's account list); an unusable connection is refused with
  `missing_key` or `sign_in_invalid` and never replaces the stored choice. It
  writes through `ReadAloudSourceStore` and answers `read_aloud.select_result` built by
  `read_aloud_state.dart` for its own write: `provider_id`, cloud
  `provider_name`, `model`, `model_name`, `voice`, `voice_name`, `ready` and
  `reason` (`invalid_choice`, `not_installed`, `provider_missing`,
  `unsupported_provider`, `unknown_model`, `unknown_voice`, `missing_key`,
  `sign_in_invalid`). Choosing local again works and clears the cloud choice.
- **Provider page row**: `ProviderPageProjection` takes `readAloudSnapshot`
  (read by `readReadAloudSettingsSnapshot` in `di_read_aloud.dart` from the
  same state builder)
  and reports the `read_aloud` task row with `state: chosen`, `executable: true`
  when ready, or `state: not_ready` with its `reason` when not; the row carries
  cloud `provider_instance_id` and `provider_name`, `model`, `model_name`,
  `voice`, `voice_name` and `ready`. The row never asks the network: for an
  account provider `voice_name` is unknown and omitted; for a fixed catalog it
  is the voice id. Without the snapshot the row stays `not_ready`,
  `executable: false`.

## Voice sample (task 1398)

`read_aloud.sample` `{request_id, reading_id, seq, provider_id, model, voice,
language}` speaks one fixed short sentence of the given voice through the one
session owner and answers with the ordinary `read_aloud.audio` / `done` /
`error` ending. `language` is `ar` or `en` and selects the fixed sentence
owned by `read_aloud_sample_cache.dart`; anything else is refused
`unsupported_language`. The number rules of a reading hold for samples too:
a sample carries the reading's next numbers, a stop is `read_aloud.cancel`
with the same request id and numbers, and a stale or already-cancelled
sample is answered `done {cancelled: true}` and never sounds. A sample never
changes the stored choice.

One sound at a time: while a reading of the same Client is live, a sample is
refused with `read_aloud.error {code: reading_active}` and nothing is sent;
it is never queued behind the reading. A sample of another Client queues
normally. The Agent guarantees this producer exclusivity only — sound the
Client has already buffered can still be playing after the reading's
producer ended, so the page (card 861) must not ask for a sample until its
own playback of that reading has finished.

Money: one press is at most one paid request. The voice and the provider are
proven before any synthesis — the same local checks and refusal codes as
`read_aloud.select` (`invalid_request`, `provider_not_found`,
`unsupported_provider`, `missing_key`, `sign_in_invalid`, `unknown_model`,
`unknown_voice`, `provider_changed`, `failed`); for an account provider the
voice membership is proven by the binding's bounded voice-list GET, never by
a paid POST. A stop during validation or cache lookup prevents the paid
request. A stop after the answer started can still bill that one request;
a stop during staging prevents promotion, and nothing incomplete is kept.
Complete, cacheable cloud answers are kept in `<sanadHome>/models/tts/samples/`
under the SHA-256 of an encoded tuple (template, model, voice, language and
sentence version). The cache reserves room before staging (2 MiB total,
oldest last-used samples evicted first) and removes abandoned staging files
on first use after a restart. A cache hit costs nothing. An overlapping
press for the same sample only reads the cache: if the first press leaves no
complete cache entry, the overlapping press ends with `sample_not_cached`
without a second paid request. The local voice is never cached; it costs
nothing to ask again.

## Choosing the voice on the Models page and the read-aloud button (cards 861, 885, 1434)

The Models and Providers page row for `read_aloud` is driven by the Agent's
page task row (`voice`, `voice_name`, `model`, `model_name`,
`provider_name`): a newer Agent is executable and the row reads
`{voice} · {model}` from `{provider}`, or the localized Egyptian voice for
the local choice. An older Agent without those fields keeps the row as it
was (coming soon, no action).

Both Change on that row and a long press on the read-aloud button open one
window (`models_read_aloud_change_sheet.dart` → `models_read_aloud_voice_window.dart`)
built from the shared picker parts (`PickerWindow`, `SliverPickerGroup`,
`PickerProviderHeader`, `PickerRow`, `PickerAddProviderRow`) in the glass presentation, with the
settings gear opening this device's provider settings. Change reloads the
Models row after a pick; the long press re-reads `read_aloud.state_result`.

- **One list, no second sheet.** `read_aloud.options` supplies the local
  Sanad provider and every usable connected cloud provider. Each provider is
  a `SliverPickerGroup` with its coloured header (icon, name, model count, and
  a check only when that provider is chosen), local first with the Sanad
  mark. There are no section headings and no place chip (the old cloud chip is
  deliberately not in this window).
- **Local Sanad row.** Installed: the Egyptian voice model row opens its two
  voices (male/female, titled by the localized man/woman label, line
  `Egyptian`), with the play button and check like every other voice, and a
  delete icon on the model row. Selecting a voice stores `provider_id: local`
  with that voice id. Local voices come from `local_models[0].voices` in
  `options`, so no `read_aloud.voices` call is made for the local provider.
  Not installed, the row carries the package states of the dictation model
  rows (task 1447):
  - ready: the packed size and voice count on the second line and a download icon
    button at the row's end, no play
    button and no voice rows;
  - running: the downloaded and total size in MB on the second line, the
    determinate bar under the row and an X icon button at the row's end
    (its spoken name stays Cancel, at the download icon's touch size). The window follows the daemon-owned install through the
    device's package progress/status events, so closing and reopening the
    window mid-download rebuilds the bar from `local_models[0].install` in
    `options` and keeps following; a tick addressed to another device never
    moves this device's row. Cancel answers at once while the install
    settles; its ending re-reads the catalogue as not installed, and the
    kept partial makes the next Download resume it;
  - failed: one localized sentence per code (`download_failed` no
    connection, `storage_full` no space, `checksum_mismatch`/
    `extract_failed` a damaged file, `busy`, and the generic failure) with
    a Try again button. `unsupported_platform`/`not_hosted` — and a device
    whose options state no packed size, which has no catalog row — show
    the not-available reason and no button;
  - an older Agent that never answers a package action keeps the
    coming-soon row it had before.
  Delete asks once, naming the freed size; when the Egyptian voice is the
  chosen one the confirmation also says replies will not be read aloud
  until it is downloaded again or another voice is chosen, because deleting
  never changes the stored choice and never falls back.
- **Model rows.** Multi-voice models show an expand arrow. A chosen model's
  row reads `voice: {voice} · {count}` with the voice name in an LTR isolate so
  it keeps its order inside Arabic; other models read `{count} voices`, or the
  account-voices line when the model's `voice_count` is null and the provider's is too;
  an older Agent that states no per-model count shows its provider count only for a
  single-model provider and no number for a multi-model one. A model with a single voice
  shows that voice's play button in its row, no arrow and no nested voice row,
  and tapping the row selects that voice. Voices not loaded yet show a loading
  or localized error/retry row inside the group.
- **Voice rows.** Nested under their model (`inset`), each voice row has its
  play/sample button, title (wire name; local stays the localized man/woman
  label), a second line with the gender only when the wire states it plus any
  stated language/accent (and `Egyptian` for local), and a check when it is the
  stored voice. `Kore · 30 voices` keeps its order in Arabic.
- **Two checks at most.** The chosen provider header carries one check; the
  other sits on the chosen voice row or, while its model is collapsed or its
  voices are not loaded yet, on the chosen model row — never both. Tapping a
  voice (or a single-voice row) runs `read_aloud.select` and the checks move
  only after its confirmation. A refusal shows the localized code text and
  keeps the stored mark; a mismatched confirmation shows the
  provider-changed text and keeps the window open.
- **Reveal and search.** The chosen model's group opens at the start and the
  chosen row is revealed once after the first list lays out (a lazily built
  sliver scrolls forward until the row exists); quiet re-reads never reveal
  again and never reset the scroll offset. The search field filters providers,
  models and voices by name or id (and localized local voice title); a
  voice-only match opens its model to show only the matching voices, and no
  match shows the localized empty text.
- **List-first cache per device.** The shared `ReadAloudClient` owns the last
  `ReadAloudCatalogue` and the per-model voices for each `device.id`
  (`catalogueFor`/`rememberCatalogue`, `voicesFor`/`rememberVoices`;
  `client/lib/features/read_aloud/domain/read_aloud_catalogue.dart` parses the
  wire rows leniently, including optional voice `language`/`languages`).
  The device inventory drops those answers with the other picker caches on
  device removal or sign-out. The Models page opens the window immediately
  and reads `read_aloud.state` for its checks; a cached layout hint may open
  a group but cannot mark an unanswered choice.
  Opening the window paints the cached catalogue and voices in the first frame
  while it quietly re-reads `options` under `PickerWindow.isUpdating` (the
  2 px line; no spinner); the answer replaces rows in place and keeps the
  scroll offset, open groups and typed search. A failed quiet re-read keeps
  the list with no error shown. The spinner shows only when nothing was ever
  read this run; with no list to show, offline (the client route is not live)
  and failed reads show the shared retry card with localized text.
- **Notes and samples.** The cloud note (no price; omitted when there is no
  cloud provider) and the sample cost are the last lines of the list, after
  the shared Add provider row (shown while the device is connected and a
  setup client is available); only the blocked reason and select/sample action
  errors pin under the list, so they are never hidden off-screen. Sample rules stay as above: one `read_aloud.sample`
  in a language the voice lists — the interface language when the voice
  lists it (or lists none), otherwise Arabic or English, whichever it
  lists, with tags such as `ar-SA` and names such as `Egyptian` understood
  (`readAloudSampleLanguage` in `read_aloud_catalogue.dart`) — through the one app-scoped `ReadAloudCubit` and
  `ReadAloudPlayer`; busy microphone and live reading refusals are localized;
  one press plays one sample; another sample, closing the window or leaving
  stops it; the local provider shows no cost note.

## Voice package commands (task 1397)

`read_aloud.package` `{request_id, action}` with `action` one of `install`,
`cancel`, `delete` manages the one Egyptian package (`eghelper`) for this
device through `TtsVoiceStore`, driven by the same `SttInstallControl`
dictation uses: coalesced progress, a repeated install joins the running one,
and only an explicit `cancel` stops it. The handler is the daemon-scoped
owner on both transports; there is no Gateway change. Clients targeting the
same Agent observe the same install, and either can explicitly cancel it.
An Agent on a different device needs its own install.

- **Progress**: `read_aloud.package_progress` `{package_id, received_bytes,
  total_bytes, phase, bytes_per_second}` with `phase` one of `downloading`,
  `verifying`, `extracting`, `activating`. `read_aloud.options` carries the
  same snapshot as `local_models[0].install` while an install runs, so a
  client that returns mid-download rebuilds its bar from options and then
  follows the ticks.
- **Exactly one ending per command**: a refused command (unknown action,
  `unsupported_platform` — no catalog row for this device or no store wired,
  `not_hosted` — the row has no pinned address or digest, `busy` — a
  delete during an install or an install during a delete) answers one `error`
  and nothing else. A failed install or delete likewise ends with one `error`.
  A successful or cancelled install ends with one
  `read_aloud.package_status` `{package_id, hosted, installed, installing,
  download_bytes, installed_bytes, install?}`; a successful delete ends with
  the same status (`installed: false`). `cancel` answers that status at once
  (`installing: true` until the install settles).
- **Closed codes, safe texts**: package errors carry only `invalid_request`,
  `unsupported_platform`, `not_hosted`, `busy`, `storage_full`,
  `checksum_mismatch`, `download_failed`, `extract_failed` or `failed`, each
  with a fixed message. A store, transfer or filesystem message never reaches
  the wire — it can hold a local path — and an unexpected throw maps to
  `failed` (the shared control maps install throws to `download_failed`).
  The store's activation failure likewise keeps its raw error out of its
  typed message.
- **Leaving detaches, never cancels**: the download belongs to the daemon.
  A local close, a hosted departure and a relay loss each detach that
  client's package channel, so it receives no further progress or ending;
  a failed send detaches that request's route. A returning client asks
  `read_aloud.options`, sees the live `install` snapshot, and follows the
  running install from there. Progress and endings keep the request ID and
  reply route that registered them; `cancel`, `delete`, and `options` never
  replace an outstanding install reply. Excess joins on one client get `busy`.

## Voice-only providers: ElevenLabs and Cartesia (task 1383)

The official pages were read on **2027-01-01**:

- <https://elevenlabs.io/docs/api-reference/text-to-speech/convert>,
  <https://elevenlabs.io/docs/api-reference/voices/search>,
  <https://elevenlabs.io/docs/api-reference/authentication>,
  <https://elevenlabs.io/docs/overview/models> and
  <https://elevenlabs.io/pricing/api>.
- <https://docs.cartesia.ai/api-reference/tts/bytes>,
  <https://docs.cartesia.ai/api-reference/voices/list>,
  <https://docs.cartesia.ai/use-the-api/api-conventions> and
  <https://docs.cartesia.ai/pricing>.

Both providers are generic API-key catalog rows with the `read_aloud` ability
only (shown as Speech), no chat and no model discovery: `elevenlabs`
(`https://api.elevenlabs.io`, key page
<https://elevenlabs.io/app/developers/api-keys>) and `cartesia`
(`https://api.cartesia.ai`, key page <https://play.cartesia.ai/keys>). Their
key check spends no credits and needs no synthesis or user-read permission:
ElevenLabs `GET /v2/voices?page_size=1` with `xi-api-key`, and Cartesia
`GET /voices?limit=1` with `X-API-Key` and `Cartesia-Version: 2026-08-14`
(Cartesia credits are used only by successful TTS, STT and Infill requests).
A key restricted to Text to Speech and Voices Read therefore becomes ready.
The key check follows no redirect at all: a same-origin or cross-origin `3xx`
is one dispatch and a failed verification, never a replayed key header. A
`401`/`403` refuses the key definitively; `429`, a network error and `5xx`
leave the connection status untouched.

- **ElevenLabs binding:** `POST /v1/text-to-speech/{voice_id}` with
  `xi-api-key`, query `output_format=pcm_24000` (raw 24 kHz 16-bit
  little-endian mono PCM), body `text` and `model_id` (`eleven_v4` default,
  plus `eleven_v4_turbo`, `eleven_v3`, `eleven_multilingual_v2`,
  `eleven_flash_v2_5`). The voice id is one strict path segment
  (`^[A-Za-z0-9_-]{1,64}$`) checked before any request. The official page
  states only PCM and WAV at 44.1 kHz need the Pro tier or above, so
  `pcm_24000` is allowed on every plan that can use the API; the Free plan
  lists API access.
- **Cartesia binding:** `POST /tts/bytes` with `X-API-Key`,
  `Cartesia-Version: 2026-08-14` and body `model_id` (`sonic-3.6` default,
  plus `sonic-3.5`, `sonic-3`, `sonic-latest`), `transcript`, `voice: {id}`
  and `output_format {container: raw, encoding: pcm_s16le, sample_rate:
  24000}`. Both bindings decode the answer as raw PCM and require a complete
  HTTP frame: the Content-Length must be reached or the chunked encoding must
  end with its terminal chunk. A close-delimited answer, an even cut, an
  empty or an odd-length body fails as `failed` with no second POST. There is
  no default account voice; the stored choice names one.
- **Account voices:** `CloudTtsBinding.voices` asks the provider only when
  called (the voice list, or a sentence that must prove its voice; never
  setup or readiness). Each provider makes one bounded GET — ElevenLabs
  `GET /v2/voices?page_size=100` with `xi-api-key`, Cartesia
  `GET /voices?limit=100` with the two headers above. The GET has one
  wall-clock deadline from open through the last byte and closes its HTTP
  client when it expires; overlapping misses of the same connection and
  credential share one GET. Results are cached in memory for five minutes
  per connection and credential, at most 100 voices, and expired entries
  leave the cache instead of lingering; the cache identity stores a SHA-256
  credential digest, never the raw key. The list is ordered Arabic first,
  Egyptian before other Arabic, then provider order; id, name,
  provider-stated language/accent tokens and gender only when stated. The
  engine refuses a voice that is not in that list before the paid POST.

## Cloud voice: OpenRouter (task 1393)

The official pages were read on **2027-01-01**:
<https://openrouter.ai/docs/guides/overview/multimodal/tts>,
<https://openrouter.ai/api/v1/audio/speech/models> (the public keyless speech
catalog), <https://openrouter.ai/api/v1/models?output_modalities=speech>,
<https://openrouter.ai/docs/api-reference/limits> and
<https://openrouter.ai/docs/api-reference/errors>, with Google's speech guide
<https://ai.google.dev/gemini-api/docs/speech-generation>. No live or paid
request was made.

OpenRouter is not a new connection: the present `openrouter` row keeps chat and
declares the ability `speech` (`read_aloud`, wire `cloud`) beside it, which is
shown as Speech on that row. The binding is
`agent/lib/infrastructure/tts/openrouter_tts_binding.dart`, one more part file
with one binding object.

**Fixed table, no network catalog.** As the Gemini, ElevenLabs and Cartesia
bindings pin theirs, the table names the seven models the public speech list
named on **2027-01-01** (`kOpenRouterSpeechTableReadOn`) with their voices:
`google/gemini-2.5-pro-tts`, `google/gemini-2.5-flash-tts`,
`google/gemini-3.8-flash-lite-tts` (default, voice `Kore`),
`google/gemini-3.8-flash-tts`, `google/gemini-3.1-flash-tts-preview`,
`microsoft/mai-voice-2.1` and `microsoft/mai-voice-2.1-flash`. Each Gemini
model carries the 30 prebuilt voice names; the two MAI-Voice models carry the
97 locale-prefixed ids `<locale>-<Name>:<Model>`. No request is made to read
the catalog, and a model or a voice outside the table is refused as `failed`
before any request, so a model the list names later needs this table updated
from the official pages.

**Raw 24 kHz mono 16-bit PCM only.** OpenRouter states 24 kHz mono for Gemini
TTS (`wav`) and for MAI-Voice (`pcm`, 24 kHz mono); Google's own speech guide
documents Gemini TTS native headerless signed 16-bit little-endian 24 kHz mono
PCM, which supports the route but is not a measured OpenRouter response. The
guide states 44.1 kHz mono PCM for HeyGen Voice and no PCM sample rate for
ElevenLabs or any other model, so none of those is offered.

- **Request:** one `POST https://openrouter.ai/api/v1/audio/speech` with
  `Authorization: Bearer <key>`, `Content-Type: application/json` and body
  `model`, `input`, `voice`, `response_format: pcm`, `stream_format: audio`
  and `output_delivery: stream` — the raw audio byte stream, never the signed
  URL. The answer must be a complete HTTP frame (Content-Length reached or
  chunked end) **and** carry the documented media type `audio/pcm`: a
  complete 200 of another type gives no sound and no `done`, because the wire
  distinguishes `audio/pcm` from JSON, WAV, MP3 and SSE. No container parser
  and no resampler exist here.
- **Voices and language:** the Gemini voices carry the languages Google's
  speech-generation page states for the two 3.8 models (Egyptian Arabic among
  them); the 2.5 and 3.1 models state none. A MAI-Voice id carries the locale
  prefix the guide names as its language; the current Azure catalog advertises
  **no Arabic or Egyptian locale**. The shared ordering still ranks Egyptian
  first, then other Arabic, then provider order.
- **Key check and failures:** the binding names `GET /api/v1/key` (any API
  key, no credits) as its cheap key check, but this row declares chat, so the
  shared verifier proves the key through its chat discovery and never calls
  that voice-only hook. The page maps `401` to invalid credentials, `402` to
  insufficient credits and `429` to rate limited; through the shared engine
  `429` is `limit` and `401`/`402` are `failed` with the status in the message
  and never the key. A cut raw answer fails with no second POST.
- **Price per 1,000 input characters** (public pricing list, 2027-01-01).
  Gemini bills per text input and audio output token, so these are estimates
  under 250 input tokens plus 65 seconds of audio at 25 audio tokens/second;
  real tokenization and duration vary. MAI-Voice bills per input character and
  is a direct conversion.

  | Model | Price per 1,000 characters |
  |---|---|
  | `google/gemini-3.8-flash-lite-tts` (default) | ~$0.00988 |
  | `google/gemini-3.8-flash-tts` | ~$0.01475 |
  | `google/gemini-2.5-flash-tts` | ~$0.01638 |
  | `google/gemini-2.5-pro-tts` | ~$0.03275 |
  | `google/gemini-3.1-flash-tts-preview` | ~$0.03275 |
  | `microsoft/mai-voice-2.1-flash` | $0.015 |
  | `microsoft/mai-voice-2.1` | $0.022 |

### No OpenAI voice (task 1393)

Checked first on **2027-01-01**:
<https://developers.openai.com/api/docs/models/gpt-4o-mini-tts> and
<https://developers.openai.com/api/docs/deprecations>. `gpt-4o-mini-tts` (with
its snapshots) and `tts-1`/`tts-1-hd` are **Deprecated**, shut down on
**2027-01-06**, and the listed replacement (`gpt-realtime-2.1-mini`) is a
Realtime API model that the deprecations page states **cannot run on
`/v1/audio/speech`**. The model catalog names no other speech-generation model
on that endpoint. No OpenAI voice binding is built; the deprecation date and
this fact are recorded here instead.

## Cloud voice: Groq and Deepgram (task 1394)

The official pages were read on **2027-01-01**:

- <https://console.groq.com/docs/text-to-speech>,
  <https://console.groq.com/docs/text-to-speech/orpheus>,
  <https://console.groq.com/docs/model/canopylabs/orpheus-v1-english> and
  <https://console.groq.com/docs/model/canopylabs/orpheus-arabic-saudi>.
- <https://developers.deepgram.com/reference/text-to-speech-api>,
  <https://developers.deepgram.com/docs/tts-models> and
  <https://developers.deepgram.com/docs/text-to-speech>.

Both providers are connections already used for transcription; the
`read_aloud` ability (wire `cloud`) is added to their templates beside the
present abilities (Groq `chat`, `transcription`; Deepgram `transcription`).
Their verification is unchanged: Groq keeps chat model discovery and Deepgram
keeps the cheap `GET /v1/projects` on the instance's own base. Only a template
whose non-chat ability is `read_aloud` alone (ElevenLabs, Cartesia) uses the
binding's key check. No live or paid request was made; fixtures only.

- **Groq binding** (`agent/lib/infrastructure/tts/groq_tts_binding.dart`):
  `POST https://api.groq.com/openai/v1/audio/speech` with
  `Authorization: Bearer` and body `model`, `input`, `voice`,
  `response_format: "wav"` (the only format the page lists). Models:
  `canopylabs/orpheus-v1-english` (default; voices `autumn` default, `diana`,
  `hannah`, `austin`, `daniel`, `troy`) and
  `canopylabs/orpheus-arabic-saudi` (voices `abdullah`, `fahad`, `sultan`,
  `lulwa`, `noura`, `aisha`); a voice belongs to its model only. One request
  carries at most 200 characters. Only WAV is proven, so the answer is read
  strictly: RIFF/WAVE, a `fmt ` chunk of PCM (format 1), mono, 16-bit, 24 kHz
  — any other container, channel count, bit depth or sample rate is a clear
  `failed` before any sound — then the `data` chunk is streamed without a
  resampler and unknown chunks are skipped with their pad byte. Finite
  declared sizes stay strict: a chunk outside its RIFF boundary, or a data
  chunk that does not reach its declared length, fails. Groq's live answer
  is streamed, though (proven live, task 1482): its RIFF size and its data
  size are `0xFFFFFFFF`, meaning "until the answer ends", so PCM is emitted
  as it arrives and an unbounded RIFF may equally carry a finite data
  chunk. Completeness then rests on the complete HTTP frame the binding
  requires (Content-Length reached or the chunked ending): a connection
  cut mid-chunk still fails and is never kept as a complete sample, and the
  decoder additionally demands the data chunk seen, at least one whole
  sample and an even byte count. Any other chunk carrying `0xFFFFFFFF`
  stays refused. The offline fixtures are
  `agent/test/tts/fixtures/groq_orpheus.wav` and the cut real streamed
  answer `agent/test/tts/fixtures/groq_streamed.wav`. **Long sentences:** the Agent
  splits a 201–250 character Client sentence at whitespace into two parts of
  at most 200 characters. It starts the second POST only after a complete
  first WAV and HTTP frame. Stop aborts the current POST and prevents any
  unsent part; an error in either part fails the whole sentence without retry.
  A sentence without a valid split is refused before the first POST.
- **Deepgram binding** (`agent/lib/infrastructure/tts/deepgram_tts_binding.dart`):
  `POST https://api.deepgram.com/v1/speak` with `Authorization: Token`, query
  `model` (the Aura voice id), `encoding=linear16`, `sample_rate=24000`,
  `container=none`, and body `{text}` at most 2,000 characters. The models are
  the two Aura families `aura-2` (default; voice `aura-2-thalia-en` default)
  and `aura-1`; the fixed catalog lists the 102 voices the page publishes with
  their provider-stated locale (`en-us`, `en-gb`, `en-au`, `en-ph`, `en-ie`,
  `es-es`, `es-mx`, `es-co`, `es-419`, `es-ar`, `de-de`, `fr-fr`, `nl-nl`,
  `it-it`, `ja-jp`), base language token and stated gender. Aura lists no
  Arabic: the language stands on each voice, and an Arabic sentence is
  answered `unsupported_language` by the engine before any request (never a
  paid call). The answer is raw linear16 24 kHz and requires a complete HTTP
  frame.

Published USD per 1,000 characters (pay as you go, checked 2027-01-01):
[Groq Orpheus](https://console.groq.com/docs/text-to-speech/orpheus#pricing)
English **$0.022**, Arabic Saudi **$0.040**;
[Deepgram Aura](https://deepgram.com/product/text-to-speech) Aura-1 **$0.015**,
Aura-2 **$0.030**. Volume or contract rates may differ.
