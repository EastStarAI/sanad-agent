---
title: "Read Aloud Spoken Text"
description: "Pure-Dart conversion of a reply's drawn Markdown blocks into spoken sentences addressed by character offsets into one visible-text string per block: what is read or skipped, sentence boundaries, and the linear cost."
---

# Read Aloud Spoken Text

`spokenSentencesFromBlocks` (`client/lib/features/read_aloud/domain/spoken_text.dart`)
turns a reply into the sentences to read aloud, in order. Nothing calls it
yet; a later task wires it to the voice engine and to sentence highlighting
in the rendered message.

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

The later highlighting task must count painted characters the same way:
it reuses this one helper (`spokenTextOfBlock`) so the offsets it paints
are the offsets produced here, never a second counting of its own.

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
parser failures and deep nesting are not this layer's concern. Sentences
are handed to the voice one by one by the future caller; this layer only
produces them.

## Read-Aloud: Egyptian Voice helper and Agent worker

The Agent can turn a sentence into sound with the Egyptian voice (two voices,
Egyptian Arabic with English words mixed in). The voice lives in a separate
GPL-3.0 helper program; the Agent starts it as a child process and talks to it
over stdin/stdout JSON lines. A Client asks for sound with the `read_aloud.*`
gateway commands. No download or model catalog row exists yet — those are later
cards.

### Layout

- `tools/tts_egyptian/` — the helper source (`helper.py`), its PyInstaller spec
  (`eghelper.spec`, GPL-3.0-only SPDX), `NOTICE`, `LICENSE` (GPL-3.0) and
  `README.md` with the exact upstream revisions/checksums and the build
  command. No binary, model, dictionary or lexicon data is tracked.
- `agent/lib/infrastructure/tts/tts_engine.dart` — the small engine boundary:
  `voices`, `speak(text, id, voice, speed) -> Stream<Uint8List>` of 24 kHz
  mono 16-bit little-endian PCM, `cancel(id)`, `close()`, and the typed
  `TtsException` (`code`, `message`).
- `agent/lib/infrastructure/tts/tts_egyptian_config.dart` — the timing and
  boundary constants: idle timeout 2 minutes, ready timeout 60 seconds,
  shutdown timeout 3 seconds, progress timeout 15 seconds, daemon exit-close
  bound 500 ms, stdout line byte limit 16 KiB (`egyptianTtsMaxLineBytes`), and
  largest PCM chunk 4096 bytes (`egyptianTtsMaxChunkBytes`). The helper folder
  itself comes from the existing configuration owner:
  `ModelAwareRuntimePolicy.ttsEgyptianHelperDir` (`tts.egyptian_helper_dir` in
  `<sanadHome>/config.yaml`; a wrong-shaped `tts` block fails the strict loader
  at startup).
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
  — `ReadAloudCommandHandler`: reads the two commands for both transports and
  answers their sender. `agent/lib/core/di_read_aloud.dart` composes both.

### Gateway wire

The commands, events and limits a Client sees are in
[Communication Protocols](communication_protocols.md) §B.7. This is how the
Agent keeps them:

- **Pieces.** The helper sends 4096-byte chunks. Chunks that arrive together
  travel in one event of at most `kReadAloudMaxPcmBytes` (48 KiB of PCM, which is
  64 KiB of base64), so the relay carries about one event for each second of
  sound. Sound never waits longer than one event-loop turn for company.
- **Who asked.** A local Client is its socket. A hosted Client is the
  `client_instance_id` the Gateway wrote into `origin_client`. A cancel works
  only for the Client that sent the request.
- **Who left.** A closed local socket cancels that socket's requests, and a lost
  relay cancels all hosted ones, both without an answer. The Gateway does not
  announce one hosted Client's disconnect: the Agent reads it from
  `cloud_delivery_interest`, when a new set no longer names an instance that the
  previous set named. Such a Client may still be connected, so its requests get
  their `read_aloud.done` with `cancelled: true`.
- **Codes.** Engine `not_installed` stays `not_installed`;
  `nothing_to_pronounce` and `unsupported_language` become
  `unsupported_language`; every other failure, a text that is empty or longer
  than `kReadAloudMaxTextLength`, and an unknown voice become `failed`.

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
`helper_stalled`, `bad_request` and `closed` to the stable helper codes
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
it.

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
