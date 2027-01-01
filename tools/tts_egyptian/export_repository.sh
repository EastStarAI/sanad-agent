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

# The commit is taken once; pins, validation, downloads and the exported
# files all read from it, never from the worktree.
COMMIT=$(git -C "$ROOT" rev-parse HEAD)
PINS_TMP=$(mktemp "${TMPDIR:-/tmp}/egpins.XXXXXX")
git -C "$ROOT" show "$COMMIT:${REL%/}/pins.txt" > "$PINS_TMP"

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
done < <(grep -v '^#' "$PINS_TMP")

if git -C "$ROOT" ls-tree -r "$COMMIT" -- "$REL" | grep -q '^120000 '; then
  die "symlinks under $REL are not exported"
fi
[ -n "$(git -C "$ROOT" ls-tree -r "$COMMIT" --name-only -- "$REL")" ] \
  || die "no tracked files under $REL at $COMMIT"

if command -v sha256sum >/dev/null 2>&1; then
  sha256_file() { sha256sum "$1" | cut -d' ' -f1; }
else
  sha256_file() { shasum -a 256 "$1" | cut -d' ' -f1; }
fi

mkdir -p "$OUT/upstream/code"
git -C "$ROOT" archive "$COMMIT" "$REL" | tar -xf - -C "$OUT" --strip-components=2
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
done < <(grep -v '^#' "$PINS_TMP")
[ "$count" -gt 1 ] || die "no pinned upstream files fetched"
[ -n "$ESPEAK_SHA" ] || die "espeak-ng-arz pin not fetched"

# Reduced espeak archive: egyptian-tts/ stays out (training corpus, no
# declared licence, not a build input). Of tools-arz/gold/ only the three
# tables the lexicon-cache step reads stay (traced by running it; see
# UPSTREAM.md); every other gold/ file, both WikiPron tables included,
# stays out. Deterministic: sorted names, zeroed mtimes/owners, gz mtime 0.
python3 - "$PINNED" "$OUT/upstream/espeak-ng-arz.tar.gz" <<'PY'
import gzip, sys, tarfile
src, dst = sys.argv[1], sys.argv[2]
KEEP_GOLD = {"tools-arz/gold/corpus_top.tsv", "tools-arz/gold/corpus_types.tsv",
             "tools-arz/gold/paradigm_disputes.tsv"}
def skipped(name):
    n = name[2:] if name.startswith("./") else name
    if n == "egyptian-tts" or n.startswith("egyptian-tts/"):
        return True
    if n.startswith("tools-arz/gold/"):
        return n not in KEEP_GOLD
    return False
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
  corpus, no declared licence, not a build input) and every file of
  \`tools-arz/gold/\` except the three build inputs kept below (both
  WikiPron tables stay out; their terms are credited in \`NOTICE\`).
  Kept from \`tools-arz/gold/\`, because running the lexicon-cache step
  reads exactly these three (traced, not grepped):
  - \`corpus_types.tsv\` — the corpus's word types with 3+ tokens, by
    frequency; word and count. Its counts drive the generated forms.
  - \`corpus_top.tsv\` — hand-labelled Cairene pronunciations for the
    most frequent word types in the project's Egyptian corpus, with
    token counts; the reviewed gold readings win over generated ones.
  - \`paradigm_disputes.tsv\` — generated forms the reviewed gold
    disagrees with (word, source, gold reading, generator's reading,
    note); the generator does not emit those spellings.
  The reduction is deterministic (sorted names, zeroed times/owners).
  Pinned original: $ESPEAK_URL
  SHA-256: $ESPEAK_SHA
EOF

# Proof (~30 s): the lexicon-cache step of build_helper.sh, run with the
# pinned Python for this host on the reduced archive alone plus the
# exported frontend code, must reproduce the documented uncompressed
# digest of the lexicon cache (see BUILDING.md).
case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) PY_KEY="python/macos-arm64" ;;
  Darwin-x86_64) PY_KEY="python/macos-x64" ;;
  Linux-x86_64) PY_KEY="python/linux-x64" ;;
  Linux-aarch64) PY_KEY="python/linux-arm64" ;;
  *) die "no pinned Python for host $(uname -s)-$(uname -m); cannot run the lexicon check" ;;
esac
PY_LINE=$(awk -F'\t' -v k="$PY_KEY" '$1 == k { print $2 "\t" $3; exit }' "$PINS_TMP")
[ -n "$PY_LINE" ] || die "no pin for $PY_KEY"
rm -f "$PINS_TMP"
CHECK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/eglex.XXXXXX")
trap 'rm -rf "$CHECK_DIR"' EXIT
curl -fsSL --retry 3 --retry-delay 2 -o "$CHECK_DIR/python.tar.gz" "${PY_LINE#*$'\t'}" \
  || die "download failed: pinned Python"
[ "$(sha256_file "$CHECK_DIR/python.tar.gz")" = "${PY_LINE%%$'\t'*}" ] \
  || die "sha256 mismatch for $PY_KEY"
tar -xzf "$CHECK_DIR/python.tar.gz" -C "$CHECK_DIR"
mkdir -p "$CHECK_DIR/espeak" "$CHECK_DIR/cache"
tar -xzf "$OUT/upstream/espeak-ng-arz.tar.gz" -C "$CHECK_DIR/espeak"
PYTHONDONTWRITEBYTECODE=1 XDG_CACHE_HOME="$CHECK_DIR/cache" "$CHECK_DIR/python/bin/python3" -c \
  'import sys; sys.path.insert(0, sys.argv[1]); from arz_frontend import lexicon; lexicon.Lexicon(sys.argv[2])._load_dump()' \
  "$OUT/upstream/code" "$CHECK_DIR/espeak/tools-arz"
set -- "$CHECK_DIR"/cache/arz_frontend/tags-9-*.tsv.gz
[ $# -eq 1 ] && [ -f "$1" ] || die "lexicon cache was not built by the check"
gunzip -c "$1" > "$CHECK_DIR/dump.tsv"
LEXICON_SHA=$(sha256_file "$CHECK_DIR/dump.tsv")
[ "$LEXICON_SHA" = "949b30bb394e06c7f5f898384c2827492346f34ab6e81be87b94d6bd6279caf7" ] \
  || die "lexicon check digest mismatch: $LEXICON_SHA"
echo "lexicon check OK: uncompressed sha256 $LEXICON_SHA"
rm -rf "$CHECK_DIR"
trap - EXIT

printf '%s\n' "$COMMIT" > "$OUT/SOURCE_COMMIT"
echo "exported $count upstream files + tracked helper source to $OUT"
echo "Sanad commit $(cat "$OUT/SOURCE_COMMIT")"
