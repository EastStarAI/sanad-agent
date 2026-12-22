#!/bin/bash
# Stub check for build_macos.sh: temp HOME, stub fvm and codesign, no real build or signing.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; SUT="$HERE/build_macos.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
S="$T/stubs"; mkdir -p "$S"
export HOME="$T/user-home" PATH="$S:$PATH"
export SANAD_SIGNING_IDENTITY="Developer ID Application: NanoSoft LY LLC (UC2824B99G)"
SHA="$(git -C "$HERE" rev-parse HEAD)"; OUT="$HOME/.sanad/local-build/$SHA"
fail() { echo "FAIL: $*" >&2; exit 1; }
# shellcheck disable=SC2016 # the stub's own variables expand when it runs
printf '#!/bin/bash\ncase "$*" in *"compile exe"*) out="${@: -1}"; echo "#!/bin/bash" > "$out"; chmod +x "$out" ;; esac\n' > "$S/fvm"
printf '#!/bin/bash\ncase "$*" in *--verify*) [ ! -f "%s" ] || exit 1 ;; *-dv*) echo TeamIdentifier=UC2824B99G ;; esac\nexit 0\n' "$T/bad" > "$S/codesign"
chmod +x "$S"/*

# 1. A branch or short name is refused.
"$SUT" --commit main 2>"$T/err" && fail "1: a branch name was accepted"
grep -q "full 40-character SHA" "$T/err" || fail "1: wrong refusal"

# 2. A bad signature publishes nothing and leaves no staging or lock.
: > "$T/bad"
"$SUT" --commit "$SHA" 2>"$T/err" && fail "2: a bad signature was accepted"
[ ! -e "$OUT" ] || fail "2: a failed build was published"
[ ! -e "$HOME/.sanad/local-build/.publish" ] || fail "2: the publish lock stayed"
[ -z "$(find "$HOME/.sanad/local-build" -maxdepth 1 -name '.stage.*' -print -quit)" ] || fail "2: staging stayed"

# 3. An existing complete build is never replaced.
mkdir -p "$OUT"; echo keep > "$OUT/manifest"
"$SUT" --commit "$SHA" 2>"$T/err" && fail "3: an existing build was replaced"
grep -q "already exists" "$T/err" || fail "3: wrong refusal"
[ "$(cat "$OUT/manifest")" = keep ] || fail "3: the existing build changed"
echo "OK: 3 checks"
