#!/bin/bash
# Stub test for build_and_install_macos.sh: temp Sanad Home, user home and App, no signing, no service.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; SUT="$HERE/build_and_install_macos.sh"
T="$(mktemp -d)"; DECOY=""; trap 'kill $DECOY 2>/dev/null || true; rm -rf "$T"' EXIT
H="$T/home"; U="$T/user-home"; A="$T/app"; S="$T/stubs"; L="$T/log"; C="$T/curl"
mkdir -p "$H/bin" "$U" "$A" "$S"; : > "$L"
export HOME="$U" SANAD_LOCAL_HOME="$H" SANAD_LOCAL_APP_DIR="$A" SANAD_WAIT_TIMEOUT=2 PATH="$S:$PATH"
export SANAD_SIGNING_IDENTITY="Developer ID Application: NanoSoft LY LLC (UC2824B99G)"
SHA="$(git -C "$HERE" rev-parse HEAD)"; OUT="$H/local-build/$SHA"; BIN="$H/bin/sanad"; APP="$A/Sanad.app"
PORT=$((20000 + $$ % 20000)); PLIST="$U/Library/LaunchAgents/com.eaststarai.sanad.agent.plist"
fail() { echo "FAIL: $*" >&2; exit 1; }
printf '#!/bin/bash\ncase "$*" in *-dv*) echo TeamIdentifier=UC2824B99G ;; esac\nexit 0\n' > "$S/codesign"
printf '#!/bin/bash\nexit 0\n' > "$S/osascript"
printf '#!/bin/bash\necho "$*" >> "%s"\n' "$T/open" > "$S/open"
printf '#!/bin/bash\necho "$*" >> "%s"\n' "$C" > "$S/curl"
printf '#!/bin/bash\nif [[ "$*" == *" worktree "* ]]; then echo "$*" >> "%s"; exit 99; fi\nexec /usr/bin/git "$@"\n' "$T/git-writes" > "$S/git"
chmod +x "$S"/*
old_bin() { printf '#!/bin/bash\necho "Version: 0.9.0"\necho "%s $*" >> "%s"\n' "$1" "$L" > "$BIN"; chmod +x "$BIN"; }
build() {
  mkdir -p "$OUT"
  printf '#!/bin/bash\necho "new $*" >> "%s"\n' "$L" > "$OUT/sanad"; chmod +x "$OUT/sanad"
  mkdir -p "$OUT/Sanad.app"
  printf 'version=1.0.29\ncommit=%s\nsha256=%s\n' "$SHA" "$(shasum -a 256 "$OUT/sanad" | cut -d' ' -f1)" > "$OUT/manifest"
}
plist() { mkdir -p "$(dirname "$PLIST")"; : > "$PLIST"; }
reset() { rm -rf "$H/local-build" "$APP" "$BIN" "$U/Library"; : > "$L"; : > "$C"; : > "$T/open"; }
install() { "$SUT" install --home "$H" --port "$PORT" 2>"$T/err"; }
fails() { if install; then fail "$1: install did not fail"; fi; }

# 1. A failed first install leaves nothing behind.
reset; build; fails 1
[ ! -f "$BIN" ] || fail "1: the new binary stayed"
[ ! -d "$APP" ] || fail "1: the new app stayed"
grep -q "new service uninstall" "$L" || fail "1: the new plist was not removed"

# 2. A failed update restores the pair and starts its service (plist in the user home).
reset; old_bin old; mkdir -p "$APP"; echo old > "$APP/marker"; plist; build; fails 2
grep -q old "$BIN" || fail "2: the binary was not restored"
grep -q old "$APP/marker" || fail "2: the app was not restored"
grep -q "old service start" "$L" || fail "2: the service was not started again"

# 3. A retry has a complete build, and tracing must not expose the token.
reset; build; fails 3; fails 3
[ -x "$OUT/sanad" ] && [ -f "$OUT/manifest" ] || fail "3: the build was consumed"
grep -q "No complete build" "$T/err" && fail "3: the second install was refused"
: > "$C"
printf '%s\n' stub-private-token > "$H/.local_token"
printf '#!/bin/bash\n[[ "$*" != *--child-process ]] || echo 222\n' > "$S/pgrep"
printf '#!/bin/bash\nexit 1\n' > "$S/ps"; chmod +x "$S/pgrep" "$S/ps"
if bash -x "$SUT" install --home "$H" --port "$PORT" 2>"$T/err"; then fail "3: traced install should fail"; fi
rm "$S/pgrep" "$S/ps"
grep -q '^-q .*--noproxy \* .*\/restart' "$C" || fail "3: restart did not bypass curl config and proxies"
if grep -q stub-private-token "$T/err"; then fail "3: tracing exposed the token"; fi

# 4. A kill between the two renames: the next run recovers the old pair first.
reset; old_bin old; plist; build
# shellcheck disable=SC2016 # the stub's own variables expand when it runs
printf '#!/bin/bash\n/bin/mv "$@"\ncase "$*" in *backup/sanad*) kill -9 $PPID ;; esac\n' > "$S/mv"; chmod +x "$S/mv"
fails 4; rm "$S/mv"; fails 4
grep -q old "$BIN" || fail "4: the old binary was lost after the kill"

# 5. An incomplete build is refused before anything changes.
reset; old_bin old; mkdir -p "$OUT"; echo x > "$OUT/sanad"; chmod +x "$OUT/sanad"; fails 5
grep -q "No complete build" "$T/err" || fail "5: wrong refusal"
[ ! -s "$L" ] || fail "5: the old binary was called"

# 6. A process that only mentions the path is not the Agent.
reset; build
printf '#!/bin/bash\nsleep 30\n' > "$T/decoy"; chmod +x "$T/decoy"
"$T/decoy" "$BIN daemon --child-process" & DECOY=$!
sleep 1; fails 6
grep -q restart "$C" && fail "6: the decoy was checkpointed"
kill -0 "$DECOY" || fail "6: the decoy was stopped"
[ ! -s "$T/git-writes" ] || fail "install touched Git worktree metadata"
echo "OK: 6 scenarios"
