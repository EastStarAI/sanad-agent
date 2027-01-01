# Egyptian voice helper (`eghelper`)

The Egyptian Arabic voice of the Sanad Agent, run as a separate program: it turns text into
speech (Egyptian Arabic with English words mixed in, two voices, `male` and `female`,
24 kHz mono PCM). The Agent starts it as a child process and talks to it over a pipe.

It is not installed by hand: Sanad Agent downloads the matching package itself and checks
its SHA-256 before installing it. This repository is the helper's source and build recipe.

## Supported systems (tested floors)

macOS Apple silicon 14.0 · macOS Intel 13.4 (both enforced by the build checker, from the
pinned onnxruntime wheels) · Linux x86-64/arm64 built on Ubuntu 24.04 · Windows x86-64 built
on Windows Server 2025. Lower Linux/Windows versions are unverified.

## Licence

GPL-3.0-only; see `LICENSE` and `NOTICE`. Sanad Agent itself is MIT and stays MIT: no helper
code is in the Agent, and the two programs only exchange text and PCM over a pipe. The helper
stands apart because it is a modified work over the GPL-3.0 espeak-ng fork below, so the
helper as a whole is GPL-3.0.

## Upstream works (full credits in `NOTICE`)

- tiny-voca model weights and `arz_frontend` — oddadmix, Apache-2.0.
- tiny-voca training code and architecture, `dizione` phonemizer — Muhammed Nazeem
  (n4ze3m), Apache-2.0; its CMUdict lexicon data is Carnegie Mellon University, BSD-style,
  its homograph data Apache-2.0.
- espeak-ng fork with Cairene `arz` voice — Jonathan Duddington and the eSpeak NG contributors;
  Cairene voice and lexicon by oddadmix; GPL-3.0. Source archive in `upstream/` (reduced;
  see `upstream/UPSTREAM.md`). Some lexicon entries derive from WikiPron/Wiktionary data,
  CC BY-SA 4.0, used here under GPL-3.0 (see `NOTICE`).
- ONNX Runtime — Microsoft Corporation, MIT. NumPy — the NumPy developers, BSD-3-Clause.
- Python — Python Software Foundation License.
- PyInstaller (build tool) — GPL-2.0-or-later with the bootloader exception.

## Build

See `BUILDING.md`. In short, on the target platform: `./build_helper.sh --target macos-arm64`
(macOS/Linux) or `pwsh ./build_helper.ps1 -Target windows-x64` (Windows).

Every download is pinned by SHA-256 in `pins.txt`: model files at Hugging Face commit
`608ae276…`, Python 3.13.9 (release `20251014`), every wheel by exact file. Model weights,
wheels, Python and lexicon data are not in this repository; `pins.txt` names their pinned
addresses. The pinned frontend code and espeak-ng fork source are in `upstream/`.

## Check a package

`shasum -a 256 eghelper-1.0.0-<target>.tar.gz` (or `sha256sum …`). A release of this
repository carries the five packages with a SHA-256 list standing beside them; compare the
digest with that list (or with the build's `eghelper-1.0.0-<target>.check.json`,
`archive.sha256`). Inside the archive, `manifest.json` lists every file's size and SHA-256;
after a build, `check_helper.py verify` rechecks folder, archive and one spoken sentence.

## Problems

Report them in the Sanad Agent repository's Issues:
https://github.com/EastStarAI/sanad-agent/issues
