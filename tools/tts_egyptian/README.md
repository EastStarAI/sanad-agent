# Egyptian voice helper (`eghelper`)

GPL-3.0-only source of the Egyptian read-aloud helper that the Sanad Agent
starts as a separate process. It speaks Egyptian Arabic with English words
mixed in, at 24 kHz mono, two voices (`male` = 0, `female` = 1). See `LICENSE`
and `NOTICE`. No binary, model, dictionary or lexicon data belongs in git.

## Upstream versions built into the helper

- `tiny-voca-neural-egyptian-code-switching` — model, training code and
  `arz_frontend`, by oddadmix, Apache-2.0. fp32 ONNX export of the released
  checkpoint, 24 kHz, `max_tokens` 512, `max_frames` 3000.
- `dizione` English phonemizer, by n4ze3m, Apache-2.0, with phonemizer data
  pinned to CMUdict commit `74790861f652b15e4ac49015a90074ad62a27690`
  (sha256 `81917843c7f44ce2b094ac63873c2c7a4cf802040792c455ba3ca406891c3d22`)
  and homograph data commit `8f008f021e88f8b71118a27ae655f1f3121162bc`.
- espeak-ng fork with Cairene voice `arz` (oddadmix, branch `arz-v2`),
  GPL-3.0, built with
  `cmake -B build -DCMAKE_BUILD_TYPE=Release -DUSE_LIBPCAUDIO=OFF -DUSE_LIBSONIC=OFF -DUSE_MBROLA=OFF && cmake --build build -j8`,
  plus `tools-arz` (lexicon data and `paradigms.py`).
- Prebuilt lexicon cache `tags-9-9e33178ba7db0eee.tsv.gz` (1.19 MiB) from
  `arz_frontend.lexicon` over the same `tools-arz`. Required at run time: the
  helper answers `lexicon_missing` and never tries to build it.
- Python 3.13.9, onnxruntime 1.32.0, numpy 2.6.0, PyInstaller 6.16.0
  (pyinstaller-hooks-contrib 2026.11). None of these runtime dependencies may
  open a network or write to disk at run time.

## Protocol

One JSON object per line over stdin/stdout (UTF-8), protocol version 1:

- helper → `{"type":"ready","protocol":1,"sample_rate":24000,"voices":{"male":0,"female":1},"chunk_samples":2048,"max_phonemes":512}`
- → `{"cmd":"speak","id":...,"text":"...","voice":0|1,"speed":1.0}`
  - ← `{"type":"sound","id":...,"seq":n,"pcm":"<base64 PCM16 LE>"}` (at most 2048 samples per line)
  - ← `{"type":"done","id":...,"cancelled":false,"audio_s":...}`
  - ← `{"type":"error","id":...,"code":"...","message":"..."}`
- → `{"cmd":"cancel","id":...}` — acknowledged with `{"type":"cancelled","id":...}`; an active speak then ends with `done` and `"cancelled":true`
- → `{"cmd":"quit"}` — exits 0

Stable error codes: `bad_message`, `unknown_command`, `unsupported_voice`,
`invalid_speed`, `empty_text`, `nothing_to_pronounce`, `too_long`,
`synthesis_failed`, `lexicon_missing`, `model_missing`.

Text longer than the model (512 phonemes) is split by the helper itself at
clause borders (commas and the like, then at word boundaries) before synthesis.

## Build

The inputs are not tracked: point the three variables at the model repository
checkout (with the ONNX model at its root), the espeak build stage and the
prebuilt cache. Build with a PyInstaller 6.16.0 (its dependencies hoisted into
`PYI_DIR`, for example a pip `--target` folder):

```sh
APP_DIR=<model repo> STAGE_DIR=<stage with espeak/ and tools-arz/> CACHE_DIR=<cache with arz_frontend/tags-*.tsv.gz> \
PYTHONPATH=<PYI_DIR> <python> -m PyInstaller --noconfirm --clean \
  --distpath <out>/dist --workpath <out>/build tools/tts_egyptian/eghelper.spec
```

The output is `<out>/dist/eghelper/eghelper` beside its `_internal` data. The
Agent's configuration names the folder that holds the `eghelper` executable.
