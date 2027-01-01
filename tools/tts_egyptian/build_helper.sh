#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
#
# Builds the Egyptian voice helper (`eghelper`) for one macOS or Linux target,
# writes `eghelper-<version>-<target>.tar.gz` and runs the checker on it.
# Every download is pinned in pins.txt by SHA-256 and by the commit/release
# its URL names. Nothing is installed outside the working directory.
#
#   tools/tts_egyptian/build_helper.sh --target macos-arm64 \
#       [--work <build dir>] [--out <output dir>]
#
# Targets: macos-arm64, macos-x64, linux-x64, linux-arm64. Windows uses
# build_helper.ps1. The build host must be the target platform.

set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PINS="$HERE/pins.txt"
VERSION="1.0.0"
TARGET=""
WORK=""
OUT=""

die() { echo "build_helper: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --target) TARGET="${2:-}"; shift 2 ;;
    --work) WORK="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done
[ -n "$TARGET" ] || die "--target is required (macos-arm64, macos-x64, linux-x64, linux-arm64)"
[ -f "$PINS" ] || die "missing pins.txt beside the build script"
valid_pin_key() {
  local key=$1 part IFS=/
  [[ $key =~ ^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$ ]] || return 1
  for part in $key; do
    [ "$part" != "." ] && [ "$part" != ".." ] || return 1
  done
}
while IFS=$'\t' read -r pin_key _pin_sha _pin_url; do
  [ -n "$pin_key" ] || continue
  valid_pin_key "$pin_key" || die "unsafe pin key: $pin_key"
done < <(grep -v '^#' "$PINS")

HOST_OS=$(uname -s)
HOST_ARCH=$(uname -m)
BUILD_FLOOR="12.0"
CMAKE_ARCH=""
case "$TARGET" in
  macos-arm64)
    [ "$HOST_OS" = Darwin ] && [ "$HOST_ARCH" = arm64 ] || die "macos-arm64 needs an arm64 macOS host"
    CMAKE_ARCH="arm64"; PY_SUFFIX="macos-arm64"; TARGET_FLOOR="14.0" ;;
  macos-x64)
    [ "$HOST_OS" = Darwin ] && [ "$HOST_ARCH" = x86_64 ] || die "macos-x64 needs an Intel macOS host"
    CMAKE_ARCH="x86_64"; PY_SUFFIX="macos-x64"; TARGET_FLOOR="13.0" ;;
  linux-x64)
    [ "$HOST_OS" = Linux ] && [ "$HOST_ARCH" = x86_64 ] || die "linux-x64 needs an x86_64 Linux host"
    PY_SUFFIX="linux-x64"; TARGET_FLOOR="" ;;
  linux-arm64)
    [ "$HOST_OS" = Linux ] && [ "$HOST_ARCH" = aarch64 ] || die "linux-arm64 needs an aarch64 Linux host"
    PY_SUFFIX="linux-arm64"; TARGET_FLOOR="" ;;
  *) die "unsupported target: $TARGET (macos-arm64, macos-x64, linux-x64, linux-arm64)" ;;
esac

# Exact wheel files per target; the pins carry their digests.
SHARED_WHEELS=(
  "pyinstaller_hooks_contrib-2026.11-py3-none-any.whl"
  "altgraph-0.17.5-py2.py3-none-any.whl"
  "packaging-26.4-py3-none-any.whl"
  "setuptools-84.2.1-py3-none-any.whl"
)
case "$TARGET" in
  macos-arm64)
    WHEELS=(
      "onnxruntime-1.32.0-cp313-cp313-macosx_14_0_arm64.whl"
      "numpy-2.6.0-cp313-cp313-macosx_11_0_arm64.whl"
      "pyinstaller-6.16.0-py3-none-macosx_10_13_universal2.whl"
      "macholib-1.16.4-py2.py3-none-any.whl"
    ) ;;
  macos-x64)
    WHEELS=(
      "onnxruntime-1.23.2-cp313-cp313-macosx_13_0_x86_64.whl"
      "numpy-2.6.0-cp313-cp313-macosx_10_13_x86_64.whl"
      "pyinstaller-6.16.0-py3-none-macosx_10_13_universal2.whl"
      "macholib-1.16.4-py2.py3-none-any.whl"
    ) ;;
  linux-x64)
    WHEELS=(
      "onnxruntime-1.32.0-cp313-cp313-manylinux_2_28_x86_64.whl"
      "numpy-2.6.0-cp313-cp313-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl"
      "pyinstaller-6.16.0-py3-none-manylinux2014_x86_64.whl"
    ) ;;
  linux-arm64)
    WHEELS=(
      "onnxruntime-1.32.0-cp313-cp313-manylinux_2_28_aarch64.whl"
      "numpy-2.6.0-cp313-cp313-manylinux_2_27_aarch64.manylinux_2_28_aarch64.whl"
      "pyinstaller-6.16.0-py3-none-manylinux2014_aarch64.whl"
    ) ;;
esac

WORK=${WORK:-$HERE/build/$TARGET}
OUT=${OUT:-$HERE/dist}
DL="$WORK/dl"
mkdir -p "$WORK" "$DL" "$OUT"

if command -v sha256sum >/dev/null 2>&1; then
  sha256_file() { sha256sum "$1" | cut -d' ' -f1; }
else
  sha256_file() { shasum -a 256 "$1" | cut -d' ' -f1; }
fi
for tool in curl tar cmake cc git; do
  command -v "$tool" >/dev/null 2>&1 || die "missing required tool: $tool"
done
jobs_count() { nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4; }

pin_line() { awk -F'\t' -v k="$1" '$0 !~ /^#/ && $1==k { print $2 "\t" $3; exit }' "$PINS"; }
pin_sha() { awk -F'\t' -v k="$1" '$0 !~ /^#/ && $1==k { print $2; exit }' "$PINS"; }

# fetch <key> <destination>: download once into $DL/<key>, verify the pinned
# SHA-256, then copy to the destination.
fetch() {
  local key=$1 dest=$2 line sha url cached="$DL/$1" got
  line=$(pin_line "$key")
  [ -n "$line" ] || die "no pin for $key"
  sha=${line%%$'\t'*}; url=${line#*$'\t'}
  mkdir -p "$(dirname "$cached")"
  if [ ! -f "$cached" ] || [ "$(sha256_file "$cached")" != "$sha" ]; then
    echo "fetch $key"
    curl -fsSL --retry 3 --retry-delay 2 -o "$cached.part" "$url" || die "download failed: $url"
    mv "$cached.part" "$cached"
  fi
  got=$(sha256_file "$cached")
  [ "$got" = "$sha" ] || die "sha256 mismatch for $key: $got"
  [ "$cached" = "$dest" ] && return 0
  mkdir -p "$(dirname "$dest")"
  cp "$cached" "$dest"
}

echo "target $TARGET (work $WORK)"
STALE=(src venv espeak-build stage cache dist pyi)
MARKER="$WORK/.eghelper-build-work"
if [ ! -f "$MARKER" ]; then
  for name in "${STALE[@]}"; do
    if [ -e "$WORK/$name" ] || [ -L "$WORK/$name" ]; then
      die "refusing to remove $WORK/$name: choose a dedicated --work directory"
    fi
  done
  touch "$MARKER"
fi
for name in "${STALE[@]}"; do
  rm -rf "${WORK:?}/${name:?}"
done
mkdir -p "$WORK/src/app" "$WORK/stage" "$WORK/cache"

# 1. Python 3.13.9, isolated in this work directory.
fetch "python/$PY_SUFFIX" "$DL/python/$PY_SUFFIX"
tar xzf "$DL/python/$PY_SUFFIX" -C "$WORK/src" || die "cannot extract Python"
PY="$WORK/src/python/bin/python3"
[ -x "$PY" ] || die "Python missing after extraction"

# 2. Virtual environment with the pinned wheels only.
"$PY" -m venv "$WORK/venv" || die "cannot create the virtual environment"
VP="$WORK/venv/bin/python"
PIP_FILES=()
for file in "${SHARED_WHEELS[@]}" "${WHEELS[@]}"; do
  fetch "wheel/$file" "$DL/wheels/$file"
  PIP_FILES+=("$DL/wheels/$file")
done
"$VP" -m pip install --quiet --disable-pip-version-check --no-input --no-index --no-deps --no-cache-dir \
  "${PIP_FILES[@]}" || die "pip install failed"

# 3. Pinned model repository files at commit 608ae27657690b44f18559a44f68b743e7c5604e.
while IFS=$'\t' read -r key sha url; do
  case "$key" in hf/*) fetch "$key" "$WORK/src/app/${key#hf/}" ;; esac
done < <(grep -v '^#' "$PINS")

# 3b. The pinned frontend needs espeak-ng.exe on Windows and UTF-8 espeak
# pipes (windows_frontend.patch). The upstream bytes are checked first.
PHONEMIZE="$WORK/src/app/code/arz_frontend/phonemize.py"
[ "$(sha256_file "$PHONEMIZE")" = "$(pin_sha hf/code/arz_frontend/phonemize.py)" ] \
  || die "frontend bytes differ from the pinned hash"
( cd "$WORK/src/app" && git apply "$HERE/windows_frontend.patch" ) || die "cannot apply windows_frontend.patch"

# 4. espeak-ng fork source, built for the 12.0 floor.
mkdir -p "$WORK/src/espeak-src"
tar xzf "$DL/hf/espeak-ng-arz.tar.gz" -C "$WORK/src/espeak-src" || die "cannot extract the espeak source"
ESRC="$WORK/src/espeak-src"
EBUILD="$WORK/espeak-build"
CMAKE_ARGS=(-S "$ESRC" -B "$EBUILD" -DCMAKE_BUILD_TYPE=Release
  -DUSE_LIBPCAUDIO=OFF -DUSE_LIBSONIC=OFF -DUSE_MBROLA=OFF -DENABLE_TESTS=OFF)
if [ -n "$CMAKE_ARCH" ]; then
  CMAKE_ARGS+=(-DCMAKE_OSX_DEPLOYMENT_TARGET="$BUILD_FLOOR" -DCMAKE_OSX_ARCHITECTURES="$CMAKE_ARCH")
fi
cmake "${CMAKE_ARGS[@]}" > "$WORK/espeak-cmake.log" 2>&1 || { tail -20 "$WORK/espeak-cmake.log" >&2; die "espeak cmake configure failed"; }
cmake --build "$EBUILD" --target data -j "$(jobs_count)" > "$WORK/espeak-build.log" 2>&1 || { tail -20 "$WORK/espeak-build.log" >&2; die "espeak build failed"; }
ESPEAK_BIN=$(find "$EBUILD/src" -type f -name espeak-ng -perm -u+x | head -1)
[ -n "$ESPEAK_BIN" ] || die "espeak-ng binary missing after the build"
ESPEAK_DATA=$(dirname "$(find "$EBUILD" -type f -name arz_dict -print -quit)")
[ -f "$ESPEAK_DATA/arz_dict" ] || die "compiled espeak data missing after the build"

# 5. Stage: binary, the data the voice reads, and the tools-arz inputs.
mkdir -p "$WORK/stage/espeak/src" "$WORK/stage/espeak/espeak-ng-data" "$WORK/stage/tools-arz/lexicon"
cp "$ESPEAK_BIN" "$WORK/stage/espeak/src/espeak-ng"
chmod 755 "$WORK/stage/espeak/src/espeak-ng"
for name in arz_dict en_dict intonations lang phondata phonindex phontab voices; do
  cp -R "$ESPEAK_DATA/$name" "$WORK/stage/espeak/espeak-ng-data/$name" || die "espeak data missing: $name"
done
cp "$ESRC/tools-arz/paradigms.py" "$ESRC/tools-arz/gen_rules.py" "$WORK/stage/tools-arz/"
cp "$ESRC/tools-arz/lexicon/"{adjectives,ambiguous,nouns,verbs,words}.tsv "$WORK/stage/tools-arz/lexicon/"

ARZ_DICT_SHA=$(sha256_file "$WORK/stage/espeak/espeak-ng-data/arz_dict")
ARZ_DICT_PIN=$(pin_sha "built/arz_dict")
if [ "$ARZ_DICT_SHA" != "$ARZ_DICT_PIN" ]; then
  die "arz_dict sha256 $ARZ_DICT_SHA differs from the recorded $ARZ_DICT_PIN"
fi
echo "espeak data arz_dict sha256 $ARZ_DICT_SHA"

# 6. Prebuilt lexicon cache, built once from the same pinned tree.
XDG_CACHE_HOME="$WORK/cache" "$VP" -c 'import sys; sys.path.insert(0, sys.argv[1]); from arz_frontend import lexicon; lexicon.Lexicon(sys.argv[2])._load_dump()' \
  "$WORK/src/app/code" "$ESRC/tools-arz" || die "lexicon cache build failed"
# Zero the gzip header timestamp so a rebuild produces the same bytes.
"$VP" -c 'import glob, os, sys
paths = glob.glob(os.path.join(sys.argv[1], "arz_frontend", "tags-9-*.tsv.gz"))
if len(paths) != 1:
    raise SystemExit("expected one lexicon cache, found %d" % len(paths))
data = bytearray(open(paths[0], "rb").read())
data[4:8] = bytes(4)
open(paths[0], "wb").write(data)' "$WORK/cache" || die "lexicon cache was not built"
echo "lexicon cache $(basename "$(ls "$WORK/cache/arz_frontend"/tags-9-*.tsv.gz)")"

# 7. Frozen helper.
APP_DIR="$WORK/src/app" STAGE_DIR="$WORK/stage" CACHE_DIR="$WORK/cache" \
  "$VP" -m PyInstaller --noconfirm --clean --distpath "$WORK/dist" --workpath "$WORK/pyi" \
  "$HERE/eghelper.spec" > "$WORK/pyinstaller.log" 2>&1 || { tail -20 "$WORK/pyinstaller.log" >&2; die "PyInstaller failed"; }
[ -x "$WORK/dist/eghelper/eghelper" ] || die "eghelper binary missing after PyInstaller"

# 8. Package and check. The helper's own licence and notice go in the top
# folder beside manifest.json, before the manifest (and its file count).
for name in LICENSE NOTICE; do
  [ -f "$HERE/$name" ] || die "missing $name beside the build script"
  cp "$HERE/$name" "$WORK/dist/eghelper/$name" || die "cannot stage $name"
done
mkdir -p "$WORK/dist/eghelper/licences"
for name in COPYING COPYING.APACHE COPYING.BSD2 COPYING.UCD; do
  [ -f "$ESRC/$name" ] || die "espeak source missing $name"
  cp "$ESRC/$name" "$WORK/dist/eghelper/licences/$name" || die "cannot stage licences/$name"
done
"$VP" "$HERE/check_helper.py" manifest --dir "$WORK/dist/eghelper" --target "$TARGET" --version "$VERSION"
ARCHIVE="$OUT/eghelper-$VERSION-$TARGET.tar.gz"
rm -f "$ARCHIVE"
if [ "$HOST_OS" = Darwin ]; then
  tar --no-mac-metadata -czf "$ARCHIVE" -C "$WORK/dist" eghelper || die "tar failed"
else
  tar -czf "$ARCHIVE" -C "$WORK/dist" eghelper || die "tar failed"
fi
"$VP" "$HERE/check_helper.py" verify --dir "$WORK/dist/eghelper" --archive "$ARCHIVE" \
  --target "$TARGET" --version "$VERSION" --report "$OUT/eghelper-$VERSION-$TARGET.check.json"
echo "built $TARGET floor ${TARGET_FLOOR:-n/a} in $SECONDS s"
