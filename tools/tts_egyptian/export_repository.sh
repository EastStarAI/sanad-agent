#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
#
# Builds the content of the public sanad-egyptian-voice repository into
# <out folder>, from the tools/tts_egyptian folder of a Sanad checkout
# (regular files of HEAD only): tracked files at the top (README.md
# exported as BUILDING.md, REPOSITORY_README.md as README.md), an
# upstream/ folder with the pinned frontend code files from pins.txt and
# a reduced espeak-ng fork archive (see upstream/UPSTREAM.md), each
# checked against its SHA-256, plus SOURCE_COMMIT naming the Sanad
# commit exported. Model weights, wheels, Python and build output are
# not exported; pins.txt names their pinned addresses.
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
[ "$REL" = "tools/tts_egyptian/" ] \
  || die "run from the tools/tts_egyptian folder of a Sanad checkout, not from $REL"
command -v python3 >/dev/null 2>&1 || die "missing required tool: python3"

while IFS=$'\t' read -r pin_key _pin_sha _pin_url; do
  case "$pin_key" in /*|*..*|*\\*) die "unsafe pin key: $pin_key" ;; esac
done < <(grep -v '^#' "$HERE/pins.txt")

if git -C "$ROOT" ls-tree -r HEAD -- "$REL" | grep -q '^120000 '; then
  die "symlinks under $REL are not exported"
fi
[ -n "$(git -C "$ROOT" ls-tree -r HEAD --name-only -- "$REL")" ] \
  || die "no tracked files under $REL at HEAD"

if command -v sha256sum >/dev/null 2>&1; then
  sha256_file() { sha256sum "$1" | cut -d' ' -f1; }
else
  sha256_file() { shasum -a 256 "$1" | cut -d' ' -f1; }
fi

mkdir -p "$OUT/upstream/code"
git -C "$ROOT" archive HEAD "$REL" | tar -xf - -C "$OUT" --strip-components=2
mv "$OUT/README.md" "$OUT/BUILDING.md"
mv "$OUT/REPOSITORY_README.md" "$OUT/README.md"

count=0
ESPEAK_SHA="" ESPEAK_URL="" PINNED="$OUT/upstream/.espeak-pinned.tar.gz"
while IFS=$'\t' read -r key sha url; do
  case "$key" in
    hf/espeak-ng-arz.tar.gz)
      dest="$PINNED"; ESPEAK_SHA="$sha"; ESPEAK_URL="$url" ;;
    hf/code/*) dest="$OUT/upstream/${key#hf/}" ;;
    *) continue ;;
  esac
  mkdir -p "$(dirname "$dest")"
  echo "fetch $key"
  curl -fsSL --retry 3 --retry-delay 2 -o "$dest.part" "$url" || die "download failed: $url"
  got=$(sha256_file "$dest.part")
  [ "$got" = "$sha" ] || die "sha256 mismatch for $key: $got"
  mv "$dest.part" "$dest"
  count=$((count + 1))
done < <(grep -v '^#' "$HERE/pins.txt")
[ "$count" -gt 1 ] || die "no pinned upstream files fetched"
[ -n "$ESPEAK_SHA" ] || die "espeak-ng-arz pin not fetched"

# Reduced espeak archive: the build needs neither egyptian-tts/ (training
# corpus, no declared licence) nor tools-arz/gold/ (WikiPron data; its
# terms are honoured in NOTICE). Deterministic: sorted names, zeroed
# mtimes/owners, gzip mtime 0.
python3 - "$PINNED" "$OUT/upstream/espeak-ng-arz.tar.gz" <<'PY'
import gzip, sys, tarfile
src, dst = sys.argv[1], sys.argv[2]
def skipped(name):
    n = name[2:] if name.startswith("./") else name
    return n == "egyptian-tts" or n.startswith("egyptian-tts/") \
        or n == "tools-arz/gold" or n.startswith("tools-arz/gold/")
with tarfile.open(src, "r:gz") as tin, \
        gzip.GzipFile(filename="", mtime=0, mode="wb", fileobj=open(dst, "wb")) as gz, \
        tarfile.open(fileobj=gz, mode="w", format=tarfile.GNU_FORMAT) as tout:
    for m in sorted((m for m in tin.getmembers() if not skipped(m.name)),
                    key=lambda m: m.name):
        m.mtime = 0; m.uid = m.gid = 0; m.uname = m.gname = ""; m.pax_headers = {}
        if m.isfile():
            tout.addfile(m, tin.extractfile(m))
        else:
            tout.addfile(m)
PY
rm -f "$PINNED"

cat > "$OUT/upstream/UPSTREAM.md" <<EOF
# Upstream source in this folder

- \`code/\` — the pinned frontend code files from \`pins.txt\` (\`hf/code/*\`),
  each fetched from its pinned address and checked against its SHA-256.
- \`espeak-ng-arz.tar.gz\` — a reduced archive of the pinned espeak-ng fork
  source. Removed from the pinned archive: \`egyptian-tts/\` (training
  corpus, no declared licence, not a build input) and \`tools-arz/gold/\`
  (WikiPron data, not a build input; its terms are credited in \`NOTICE\`).
  The reduction is deterministic (sorted names, zeroed times/owners).
  Pinned original: $ESPEAK_URL
  SHA-256: $ESPEAK_SHA
EOF

git -C "$ROOT" rev-parse HEAD > "$OUT/SOURCE_COMMIT"
echo "exported $count upstream files + tracked helper source to $OUT"
echo "Sanad commit $(cat "$OUT/SOURCE_COMMIT")"
