# Egyptian voice helper (`eghelper`)

GPL-3.0-only source of the Egyptian read-aloud helper that the Sanad Agent
starts as a separate process. It speaks Egyptian Arabic with English words
mixed in, at 24 kHz mono, two voices (`male` = 0, `female` = 1). See `LICENSE`
and `NOTICE`. No binary, model, dictionary or lexicon data belongs in git.

## Upstream components built into the helper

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
  open a network or write to disk at run time. ONNX Runtime telemetry is
  switched off before the runtime loads (`ORT_DISABLE_TELEMETRY=1` set at
  startup, plus `ort.disable_telemetry_events()` before the first session), so
  the helper writes no telemetry device id and opens no telemetry socket.

## Exact upstream revisions and checksums

The build copies kept outside git (`voice-samples-20261231/trial-1330`, and
`voice-samples-20261231/model-eg` for the training checkpoint) carry no `.git`
metadata, so their upstream commit revisions cannot be known from them. The
model repository files (`code/`, `phonemizer/`, the ONNX model) and
`espeak-ng-arz.tar.gz` (which also carries the `tools-arz` tree) are the same
content as Hugging Face commit `608ae27657690b44f18559a44f68b743e7c5604e`;
`pins.txt` holds the SHA-256 of every fetched file. Where a revision is not
known, the SHA-256 of the exact file or tree that was used is recorded instead:

| Component | Revision | SHA-256 |
| --- | --- | --- |
| ONNX model `tiny-voca-neural-egyptian-fp32.onnx` | unknown (no git metadata); fp32 export of the checkpoint below | `f3099dc042bfb9c66d0f61802c23e11c0f601102c618a751deb3dee4e8716a64` |
| Training checkpoint `tiny-voca-neural-egyptian-code-switching.pt` | unknown (no git metadata) | `a4bafd7ed91476f49c7a348668913ab3985b4f7e845a131ac31cee5dac825344` |
| Model `config.json` | unknown (no git metadata) | `86549e48e51f1556d64f6c405aa29a94d3fb1a94e03b0935651006fb59d34086` |
| Model repository `README.md` | unknown (no git metadata) | `3bac4cfac4e649906c3e09bf2b02fd357d49ee756b8f60ef1afcdac45e10827a` |
| Model training code `code/**/*.py` | unknown (no git metadata) | tree `cbe6dfb20360f40f41588f2d3da874956713fda34f34a32d1b0baff423c8027e` |
| `code/arz_frontend` | unknown (no git metadata) | tree `bd78adcd5a6f068ff23eb7d9af63a24fdc913a15507be8d92241897763835e8d` |
| `code/dizione` (`__version__` 0.1.0, `VERSION` 4) | unknown (no git metadata) | tree of its `.py` files `0ad252eec266810328eaf215ae59c0df5514a38140e77b69f5f4336b490d6c7a` |
| Phonemizer data `phonemizer/sources.json` | pins CMUdict `74790861f652b15e4ac49015a90074ad62a27690` and homograph `8f008f021e88f8b71118a27ae655f1f3121162bc` | `f4c54924d30a5bc0bc1e3d7b058adb924484b3fab8541bc8d8bcecfb028fdbad` |
| espeak-ng fork build stage (binary + data) | branch `arz-v2`, commit unknown (no git metadata) | built binary `9c2890ec410ac7b93782e0c3e5cbda37ee72788d07c4cc52039fcde4783b3923`; `arz_dict` `eb56dfe1f29e96f9f0db7b93beb9e3d5d0b8b757b697e50e6065b86de1f39eb8` |
| `tools-arz` (lexicon data and `paradigms.py`) | unknown (no git metadata) | tree `277a5d551390e9bba787f209106fed1f60fa514f37e06ea3da79a581d4ced59b` |
| Lexicon cache `arz_frontend/tags-9-9e33178ba7db0eee.tsv.gz` | built from the `arz_frontend` copy above | `52c47c42225bcdf07869f4a11656a738d3645d9140511795a213bd1211a29809` |

Tree hashes are computed inside the named folder with
`find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum`
(for `code/**/*.py` the `find` also filters `-name '*.py'`; for
`code/dizione` the filter is `-name '*.py'`). The espeak-ng fork tree is a
built stage, so its binary and `arz_dict` hashes above are the stable
identities.

## Protocol

One JSON object per line over stdin/stdout (UTF-8), protocol version 1:

- helper → `{"type":"ready","protocol":1,"sample_rate":24000,"voices":{"male":0,"female":1},"chunk_samples":2048,"max_phonemes":512}`
- → `{"cmd":"speak","id":...,"text":"...","voice":0|1,"speed":1.0}`
  - ← `{"type":"sound","id":...,"seq":n,"pcm":"<base64 PCM16 LE>"}` (at most 2048 samples per line)
  - ← `{"type":"done","id":...,"cancelled":false,"audio_s":...}`
  - ← `{"type":"error","id":...,"code":"...","message":"..."}`
- → `{"cmd":"cancel","id":...}` — registered at once: the helper answers
  `{"type":"cancelled","id":...}`, checks the request's cancel event before the
  front end and before every `sound` line, and ends an active speak with
  `done` and `"cancelled":true`. A cancelled request never reaches the front
  end.
- → `{"cmd":"quit"}` — exits 0. Closing stdin stops all work at once with the
  same hard-exit grace (1 s) as `quit`.

Stable error codes: `bad_message`, `unknown_command`, `unsupported_voice`,
`invalid_speed`, `empty_text`, `nothing_to_pronounce`, `too_long`,
`synthesis_failed`, `lexicon_missing`, `model_missing`.

Text longer than the model (512 phonemes) is split by the helper itself at
clause borders (commas and the like, then at word boundaries) before synthesis.

## Build

Two build scripts fetch every input from its pinned origin, build the helper
and run the checker, writing `eghelper-1.0.0-<target>.tar.gz` and
`eghelper-1.0.0-<target>.check.json` into `tools/tts_egyptian/dist/`:

| Target | Script | Runner | onnxruntime |
| --- | --- | --- | --- |
| `macos-arm64` | `build_helper.sh --target macos-arm64` | `macos-26` | 1.32.0 |
| `macos-x64` | `build_helper.sh --target macos-x64` | `macos-15-intel` | 1.23.2 |
| `linux-x64` | `build_helper.sh --target linux-x64` | `ubuntu-24.04` | 1.32.0 |
| `linux-arm64` | `build_helper.sh --target linux-arm64` | `ubuntu-24.04-arm` | 1.32.0 |
| `windows-x64` | `build_helper.ps1 -Target windows-x64` | `windows-2025` | 1.32.0 |

```sh
tools/tts_egyptian/build_helper.sh --target macos-arm64 [--work <dir>] [--out <dir>]
pwsh tools/tts_egyptian/build_helper.ps1 -Target windows-x64 [-Work <dir>] [-Out <dir>]
```

The build host must be the target platform. On Windows the CMake generator
names an installed Visual Studio: `Visual Studio 17 2022` whenever that version
is installed (the CI runner), otherwise `Visual Studio 18 2026` when that is the
only one (a newer host). The scripts install nothing
outside their working directory (`--work` / `-Work`, default
`tools/tts_egyptian/build/<target>`). Choose a dedicated directory: a rerun
replaces its build subdirectories, and first use refuses to remove an existing
subdirectory with one of those names. Python 3.13.9 comes from a pinned
`python-build-standalone` archive, the wheels
come from PyPI by exact file, espeak-ng is compiled with CMake (MSVC on
Windows) for the 12.0 macOS floor, the lexicon cache is rebuilt once from the
same tree (the build zeroes the gzip header timestamp so a rebuild is
byte-stable; the uncompressed content is sha256
`949b30bb394e06c7f5f898384c2827492346f34ab6e81be87b94d6bd6279caf7`) and the
spec runs with `APP_DIR`, `STAGE_DIR` and `CACHE_DIR`. The output folder is
`<work>/dist/eghelper/eghelper` (`eghelper.exe` on Windows) beside
`_internal/` and `manifest.json`. The Agent's configuration names the folder
that holds the `eghelper` executable through `tts.egyptian_helper_dir`
(`ModelAwareRuntimePolicy`).

Every fetched file is pinned in `pins.txt` (`<key> <sha256> <url>`): the model
repository files and `espeak-ng-arz.tar.gz` at Hugging Face commit
`608ae27657690b44f18559a44f68b743e7c5604e`, the Python archive per target from
`python-build-standalone` release `20251014`, and every wheel by exact file.
For prebuilt artifacts — the standalone Python archive and the wheels — the
exact release file plus its SHA-256 is the accepted provenance; no upstream
commit is claimed for their bytes.
The build fails on any digest mismatch and on a built `arz_dict` whose sha256
is not the recorded `eb56dfe1…9eb8`.

`windows_espeak_has_include_next.patch` (GPL-3.0-only, like the rest of the
helper source) is applied to the unpacked pinned espeak-ng fork source before
CMake on Windows: the compat shims `src/include/compat/{endian,getopt,unistd}.h`
give compilers without `__has_include_next` (the MSVC of the `windows-2025`
runner, which rejects it with C7780/C1017) a fallback that evaluates to 0, so
`endian.h` takes its `_WIN32` branch and `getopt.h` keeps the declarations
`src/compat/getopt.c` implements. A compiler that has the directive is
unaffected; the pinned archive and its SHA-256 stay as they are.

`windows_frontend.patch` (GPL-3.0-only, under this folder like the rest of the
helper source) is applied to the pinned `code/arz_frontend/phonemize.py` after
its upstream bytes are checked against the pin: it selects `src/espeak-ng.exe`
when `os.name == "nt"` and forces UTF-8 on both espeak text pipes, because the
upstream frontend looks only for `src/espeak-ng` and relies on the host text
encoding. `helper.py` likewise reconfigures its own stdin/stdout pipes to UTF-8
so Arabic JSON survives a non-UTF-8 host code page. The native espeak-ng build
reads its data path (`ESPEAK_DATA_PATH`) through the Windows ANSI code page, so
for a non-ASCII install path the helper prefers the ASCII 8.3 short path of
its own `espeak/` folder. If there is no usable short alias and the original
path cannot round-trip through the ANSI code page, it answers
`lexicon_missing` with an 8.3 path diagnostic.

`check_helper.py` writes the manifest and verifies one built folder and its
archive: per-file digests and sizes against `manifest.json`, the executable
bits of `eghelper` and `_internal/espeak/src/espeak-ng` inside the folder and
inside the tar (0755), the archive digest and size, the lowest macOS version of
every Mach-O binary, and one spoken Egyptian sentence that must not be silent.

`manifest.json` (inside the archive) carries `version`, `protocol`, `target`,
`entry`, `executables`, and a `files` list with each file's `size` and
`sha256` (a package-internal symlink is recorded as `link`); the archive itself
is `eghelper-1.0.0-<target>.tar.gz`.

## Lowest macOS version

The Client's floor is macOS 12.0, and the helper's own binaries are built for
it: espeak-ng (`-DCMAKE_OSX_DEPLOYMENT_TARGET=12.0`), the Python 3.13.9 runtime
and NumPy's older-tag wheel stay at or below 12.0. The wheels do not allow 12.0
for the frozen helper, so the true floor is set by onnxruntime:

- `macos-arm64`: **macOS 14.0** — `onnxruntime` 1.32.0 publishes only
  `macosx_14_0_arm64` (measured: 14.0 in `libonnxruntime.1.32.0.dylib` and
  `onnxruntime_pybind11_state.so`, every other Mach-O binary ≤ 12.0).
- `macos-x64`: **macOS 13.4** — onnxruntime has no macOS x86_64 wheel since
  1.23.2; the pinned 1.23.2 wheel's `libonnxruntime.1.23.2.dylib` and
  `onnxruntime_pybind11_state.so` carry minos 13.4 (measured in the wheel; the
  rest of that package is expected ≤ 12.0 from its pins, unmeasured until an
  Intel runner builds it). 1.23.2 still exports `disable_telemetry_events()`.

So the lowest true macOS version of the helper is **14.0** (arm64). Linux
builds use the `manylinux_2_28` wheels (glibc ≥ 2.28) on `ubuntu-24.04`;
Windows builds on `windows-2025` (x64, MSVC).

## Manual workflow

`.github/workflows/tts-helper-manual.yml` is started by hand only
(`workflow_dispatch`, one `target` choice or `all`). It keeps a read-only
token, reads no secret, publishes no release, is never referenced by `ci.yml`
or `release.yml`, and uploads only the archive and its check report as workflow
artifacts. Nothing binary, model or data belongs in git.

The inputs are not tracked: to run the spec by hand, point the three variables
at the model repository checkout (with the ONNX model at its root), the espeak
build stage and the prebuilt cache, and use a Python environment with
PyInstaller 6.16.0 (its dependencies installed):

```sh
APP_DIR=<model repo> STAGE_DIR=<stage with espeak/ and tools-arz/> CACHE_DIR=<cache with arz_frontend/tags-*.tsv.gz> \
<python> -m PyInstaller --noconfirm --clean \
  --distpath <out>/dist --workpath <out>/build tools/tts_egyptian/eghelper.spec
```
