#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
#
# Builds the content of the public sanad-egyptian-voice repository from a
# clean checkout into <out folder>: this folder's tracked files at the top
# (README.md exported as BUILDING.md, REPOSITORY_README.md as README.md),
# an upstream/ folder with the pinned espeak-ng fork archive and the
# pinned frontend code files from pins.txt (each checked against its
# SHA-256), and SOURCE_COMMIT naming the Sanad commit exported. Model
# weights, wheels, Python and build output are not exported; pins.txt
# names their pinned addresses.
#
#   tools/tts_egyptian/export_repository.sh <out folder>

set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT=${1:-}
[ -n "$OUT" ] || { echo "usage: $0 <out folder>" >&2; exit 1; }
die() { echo "export_repository: $*" >&2; exit 1; }
mkdir -p "$OUT"
[ -z "$(ls -A "$OUT")" ] || die "refusing non-empty target: $OUT"
OUT=$(cd "$OUT" && pwd)

ROOT=$(git -C "$HERE" rev-parse --show-toplevel) || die "not in a git checkout"
REL=$(git -C "$HERE" rev-parse --show-prefix)
[ -n "$(git -C "$ROOT" ls-files -- "$REL")" ] || die "no tracked files under $REL"
[ -z "$(git -C "$ROOT" status --porcelain -- "$REL")" ] \
  || die "uncommitted changes under $REL; export from a clean checkout"

if command -v sha256sum >/dev/null 2>&1; then
  sha256_file() { sha256sum "$1" | cut -d' ' -f1; }
else
  sha256_file() { shasum -a 256 "$1" | cut -d' ' -f1; }
fi

mkdir -p "$OUT/upstream/code"
while IFS= read -r file; do
  rel=${file#"$REL"}
  case "$rel" in
    README.md) dest="$OUT/BUILDING.md" ;;
    REPOSITORY_README.md) dest="$OUT/README.md" ;;
    *) dest="$OUT/$rel" ;;
  esac
  mkdir -p "$(dirname "$dest")"
  cp -p "$ROOT/$file" "$dest"
done < <(git -C "$ROOT" ls-files -- "$REL")

count=0
while IFS=$'\t' read -r key sha url; do
  case "$key" in
    hf/espeak-ng-arz.tar.gz|hf/code/*) ;;
    *) continue ;;
  esac
  dest="$OUT/upstream/${key#hf/}"
  mkdir -p "$(dirname "$dest")"
  echo "fetch $key"
  curl -fsSL --retry 3 --retry-delay 2 -o "$dest.part" "$url" || die "download failed: $url"
  got=$(sha256_file "$dest.part")
  [ "$got" = "$sha" ] || die "sha256 mismatch for $key: $got"
  mv "$dest.part" "$dest"
  count=$((count + 1))
done < <(grep -v '^#' "$HERE/pins.txt")
[ "$count" -gt 1 ] || die "no pinned upstream files fetched"

git -C "$ROOT" rev-parse HEAD > "$OUT/SOURCE_COMMIT"
echo "exported $count upstream files + tracked helper source to $OUT"
echo "Sanad commit $(cat "$OUT/SOURCE_COMMIT")"
