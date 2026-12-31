# Read-Aloud: Egyptian Voice helper and Agent worker

The Agent can turn a sentence into sound with the Egyptian voice (two voices,
Egyptian Arabic with English words mixed in). The voice lives in a separate
GPL-3.0 helper program; the Agent starts it as a child process and talks to it
over stdin/stdout JSON lines. A Client asks for sound with the `read_aloud.*`
gateway commands. No download or model catalog row exists yet — those are later
cards.

## Layout

- `tools/tts_egyptian/` — the helper source (`helper.py`), its PyInstaller spec
  (`eghelper.spec`), `NOTICE`, `LICENSE` (GPL-3.0) and `README.md` with the
  exact upstream versions and the build command. No binary, model, dictionary
  or lexicon data is tracked.
- `agent/lib/infrastructure/tts/tts_engine.dart` — the small engine boundary:
  `voices`, `speak(text, id, voice, speed) -> Stream<Uint8List>` of 24 kHz
  mono 16-bit little-endian PCM, `cancel(id)`, `close()`, and the typed
  `TtsException` (`code`, `message`).
- `agent/lib/infrastructure/tts/tts_egyptian_config.dart` — the owning config:
  helper folder from `tts.egyptian_helper_dir` in `<sanadHome>/config.yaml`,
  idle timeout constant 2 minutes, ready timeout 60 seconds, shutdown timeout
  3 seconds.
- `agent/lib/infrastructure/tts/egyptian_tts_worker.dart` — `EgyptianTtsWorker`:
  starts the helper lazily on the first `speak`, keeps it warm, stops it after
  the idle time, ends it with the daemon (`TerminationCleanup` and
  `DaemonRestartCoordinator.beforeDaemonExit`), restarts it once after a crash
  and then reports `helper_crashed`. A missing helper folder is the
  `not_installed` state (`isInstalled == false`; `speak` errors with that code),
  never a construction failure. The helper receives only a minimal environment
  (`PATH`, `LANG`; `SYSTEMROOT` and `PATH` on Windows), never Agent secrets.
- `agent/lib/interfaces/runtime/read_aloud_session_owner.dart` —
  `ReadAloudSessionOwner`: the one queue of all Clients in front of the engine.
  It speaks one sentence at a time, cuts the sound into events, sends the single
  end, and maps engine codes to the three wire codes.
- `agent/lib/interfaces/platforms/sanad_gateway/handlers/read_aloud_command_handler.dart`
  — `ReadAloudCommandHandler`: reads the two commands for both transports and
  answers their sender. `agent/lib/core/di_read_aloud.dart` composes both.
- The daemon resolves one `EgyptianTtsWorker` through DI; the executable is
  `<helperFolder>/eghelper` (`eghelper.exe` on Windows).

## Gateway wire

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

## Helper protocol (version 1)

One UTF-8 JSON object per line; stdin carries commands, stdout carries answers.
Voice ids are `male` = 0 and `female` = 1; sample rate is 24000.

- helper → `{"type":"ready","protocol":1,"sample_rate":24000,"voices":{"male":0,"female":1},"chunk_samples":2048,"max_phonemes":512}`
- → `{"cmd":"speak","id":"...","text":"...","voice":0|1,"speed":1.0}`
  - ← `{"type":"sound","id":"...","seq":0,"pcm":"<base64>"}` — 16-bit PCM, at most 2048 samples per line (4096 bytes)
  - ← `{"type":"done","id":"...","cancelled":false,"audio_s":3.648}`
  - ← `{"type":"error","id":"...","code":"...","message":"..."}`
- → `{"cmd":"cancel","id":"..."}` — answered at once with
  `{"type":"cancelled","id":"..."}`; an active speak then ends with `done` and
  `"cancelled":true`.
- → `{"cmd":"quit"}` — exits 0 with no answer.

Stable error codes: `bad_message`, `unknown_command`, `unsupported_voice`,
`invalid_speed`, `empty_text`, `nothing_to_pronounce`, `too_long`,
`synthesis_failed`, `lexicon_missing`, `model_missing`. The worker adds
`not_installed`, `helper_failed`, `helper_crashed`, `ready_timeout`,
`protocol_error`, `closed`, and `config_invalid`. Non-JSON lines on stdout are
ignored so a library warning cannot break a sentence.

The model takes at most 512 phonemes per utterance (32 s of audio); the helper
splits longer text itself, sentence by sentence and then at clause borders
(commas and the like, otherwise between words). The helper writes nothing to
disk and opens no network. The prebuilt lexicon cache
(`tags-9-9e33178ba7db0eee.tsv.gz`) is required: when it is missing the helper
answers `lexicon_missing` and never attempts to build it.

## Licence border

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
