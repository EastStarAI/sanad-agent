#!/bin/bash
# Stub test for build_and_install_macos.sh: temp Home and App, no signing, no service.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; SUT="$HERE/build_and_install_macos.sh"
T="$(mktemp -d)"; DECOY=""; trap 'kill $DECOY 2>/dev/null || true; rm -rf "$T"' EXIT
H="$T/home"; A="$T/app"; S="$T/stubs"; L="$T/log"; C="$T/curl"
mkdir -p "$H/bin" "$A" "$S"; : > "$L"
export SANAD_LOCAL_HOME="$H" SANAD_LOCAL_APP_DIR="$A" SANAD_WAIT_TIMEOUT=2 PATH="$S:$PATH"
export SANAD_SIGNING_IDENTITY="Developer ID Application: NanoSoft LY LLC (UC2824B99G)"
SHA="$(git -C "$HERE" rev-parse HEAD)"; OUT="$H/local-build/$SHA"; BIN="$H/bin/sanad"; APP="$A/Sanad.app"
PORT=$((20000 + $$ % 20000)); PLIST="$H/Library/LaunchAgents/com.eaststarai.sanad.agent.plist"
fail() { echo "FAIL: $*" >&2; exit 1; }
printf '#!/bin/bash\ncase "$*" in *-dv*) echo TeamIdentifier=UC2824B99G ;; esac\nexit 0\n' > "$S/codesign"
printf '#!/bin/bash\nexit 0\n' > "$S/osascript"; cp "$S/osascript" "$S/open"
printf '#!/bin/bash\necho "$*" >> "%s"\n' "$C" > "$S/curl"
chmod +x "$S"/*
old_bin() { printf '#!/bin/bash\necho "Version: 0.9.0"\necho "%s $*" >> "%s"\n' "$1" "$L" > "$BIN"; chmod +x "$BIN"; }
build() {
  mkdir -p "$OUT"
  printf '#!/bin/bash\necho "new $*" >> "%s"\n' "$L" > "$OUT/sanad"; chmod +x "$OUT/sanad"
  mkdir -p "$OUT/Sanad.app"
  printf 'version=1.0.29\ncommit=%s\nsha256=%s\n' "$SHA" "$(shasum -a 256 "$OUT/sanad" | cut -d' ' -f1)" > "$OUT/manifest"
}
reset() { rm -rf "$H/local-build" "$APP" "$BIN" "$H/Library"; : > "$L"; : > "$C"; }
install() { "$SUT" install --home "$H" --port "$PORT" 2>"$T/err" || true; }
fails() { install; [ -s "$T/err" ] || fail "$1: install did not fail"; }

# 1. First install over an unused old binary: files restored, service left uninstalled.
reset; old_bin old; build; fails 1
grep -q old "$BIN" || fail "1: the old binary was not restored"
grep -q "old service install" "$L" && fail "1: the old binary was installed as a service"
grep -q "old service uninstall" "$L" || fail "1: the new plist was not removed"

# 2. Failure after the swap restores the previous pair and starts its service.
reset; old_bin old; mkdir -p "$APP" "$(dirname "$PLIST")"; echo old > "$APP/marker"; : > "$PLIST"; build; fails 2
grep -q old "$BIN" || fail "2: the binary was not restored"
grep -q old "$APP/marker" || fail "2: the app was not restored"
grep -q "old service start" "$L" || fail "2: the service was not started again"

# 3. Kill between the two renames: the next run recovers the old pair first.
reset; old_bin old; mkdir -p "$(dirname "$PLIST")"; : > "$PLIST"; build
# shellcheck disable=SC2016 # the stub's own variables expand when it runs
printf '#!/bin/bash\n/bin/mv "$@"\ncase "$*" in *backup/sanad*) kill -9 $PPID ;; esac\n' > "$S/mv"; chmod +x "$S/mv"
install; rm "$S/mv"; install
grep -q old "$BIN" || fail "3: the old binary was lost after the kill"

# 4. An incomplete build is refused before anything changes.
reset; old_bin old; mkdir -p "$OUT"; echo x > "$OUT/sanad"; chmod +x "$OUT/sanad"; fails 4
grep -q "No complete build" "$T/err" || fail "4: wrong refusal"
grep -q old "$BIN" || fail "4: the binary changed"
[ ! -s "$L" ] || fail "4: the old binary was called"

# 5. A process that only mentions the path is not the Agent.
reset; build
printf '#!/bin/bash\nsleep 30\n' > "$T/decoy"; chmod +x "$T/decoy"
"$T/decoy" "$BIN daemon --child-process" & DECOY=$!
sleep 1; fails 5
grep -q restart "$C" && fail "5: the decoy was checkpointed"
kill -0 "$DECOY" || fail "5: the decoy was stopped"
echo "OK: 5 scenarios"
