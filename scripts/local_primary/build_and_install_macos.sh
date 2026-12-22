#!/bin/bash
# One local production pair: build it atomically, install it as a guarded transaction.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOME_DIR="${SANAD_LOCAL_HOME:-$HOME/.sanad}"
APP_DIR="${SANAD_LOCAL_APP_DIR:-/Applications}" IDENTITY="${SANAD_SIGNING_IDENTITY:-}"
TIMESTAMP="${SANAD_CODESIGN_TIMESTAMP:---timestamp}" TIMEOUT="${SANAD_WAIT_TIMEOUT:-90}"
COMMIT="" CMD="" PORT=58085 STAGE="" CLIENT_RUNNING=0

die() { echo "$*" >&2; exit 1; }
usage() { echo "usage: build_and_install_macos.sh <build|install> [--commit <sha>] [--identity <id>] [--port <n>] [--home <dir>]"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --commit) COMMIT="$2"; shift 2 ;;
    --identity) IDENTITY="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --home) HOME_DIR="$2"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    build | install) CMD="$1"; shift ;;
    *) die "Unknown argument: $1" ;;
  esac
done
[ -n "$CMD" ] || { usage; exit 2; }
[[ "$HOME_DIR" == /* && "$HOME_DIR" != / && "$HOME_DIR" != */../* && "$HOME_DIR" != */.. ]] || die "Home must be an absolute path without '..'."
if ! [[ "$PORT" =~ ^[0-9]{1,5}$ ]] || ((10#$PORT < 1 || 10#$PORT > 65535)); then die "Port must be 1-65535."; fi

export SANAD_HOME="$HOME_DIR"
BUILDS="$HOME_DIR/local-build" TXN="$HOME_DIR/local-build/.txn" BASE="http://127.0.0.1:$PORT"
SANAD_BIN="$HOME_DIR/bin/sanad" TOKEN="$HOME_DIR/.local_token"
APP="$APP_DIR/Sanad.app" PLIST="$HOME_DIR/Library/LaunchAgents/com.eaststarai.sanad.agent.plist"
SHA="$(git -C "$ROOT" rev-parse --verify "${COMMIT:-HEAD}^{commit}" 2>/dev/null)" || die "No commit at ${COMMIT:-HEAD}."
VERSION="$(git -C "$ROOT" show "$SHA:agent/pubspec.yaml" 2>/dev/null | sed -n 's/^version: \([^+]*\).*/\1/p' || true)"
[ -n "$VERSION" ] || die "No Agent version at $SHA; check --commit."
OUT="$BUILDS/$SHA"

cleanup() { local status=$?; [ -z "$STAGE" ] || { git -C "$ROOT" worktree remove --force "$STAGE/src" 2>/dev/null || true; rm -rf "$STAGE"; }; return "$status"; }
trap cleanup EXIT

need_identity() { [ -n "$IDENTITY" ] || die "No signing identity: pass --identity or set SANAD_SIGNING_IDENTITY."; }
check_team() {
  local team; team="$(sed -n 's/.*(\([A-Z0-9]*\))$/\1/p' <<< "$IDENTITY")"
  [ -n "$team" ] && [ "$(codesign -dv --verbose=2 "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p')" = "$team" ] || die "The signed team of $1 is not ${team:-unknown}."
}
file_sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
# -x: the whole command line must match, so a process that only mentions the path is never the Agent.
daemon_pid() { pgrep -fx -- "${SANAD_BIN//./\\.} daemon --child-process" || true; }
client_pid() { pgrep -fx -- "${APP//./\\.}/Contents/MacOS/Sanad" || true; }
listener_pid() { lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1 || true; }
preflight() { [ -z "$(listener_pid)" ] || [ "$(listener_pid)" = "$(daemon_pid)" ] || die "Port $PORT is served by another runtime; run 'sanad-dev stop' first."; }
# The token goes to curl on stdin so it never appears in a process argument.
token() { printf 'header = "x-sanad-local-token: %s"\n' "$(cat "$TOKEN")"; }
health() { token | curl -fsS --max-time 2 --config - "$BASE/health"; }
wait_served() { # version sha256 old-pid old-start
  local i h
  for ((i = 0; i < TIMEOUT; i++)); do
    h="$(health 2>/dev/null || true)"
    if [[ "$h" == *"\"version\":\"$1\""* && "$h" == *'"is_source":false'* ]] && { [ -z "$3" ] || ! ps -p "$3" >/dev/null 2>&1; } &&
      [ -n "$(daemon_pid)" ] && [ "$(ps -o lstart= -p "$(daemon_pid)")" != "$4" ] && [ "$(file_sha "$SANAD_BIN")" = "$2" ]; then return 0; fi
    sleep 1
  done
  return 1
}
# The checkpoint restart: the child exits and the supervisor starts the renamed file.
checkpoint_exit() {
  local pid
  pid="$(daemon_pid)" && [ -n "$pid" ] || return 0
  body="$(token | curl -sS --config - -X POST "$BASE/restart?timeout_seconds=$TIMEOUT")" || body="the request failed"
  [[ "$body" == *'"success":true'* ]] || { echo "The restart was not accepted ($body); the daemon keeps running." >&2; return 1; }
  for ((i = 0; i < TIMEOUT; i++)); do ps -p "$pid" >/dev/null 2>&1 || return 0; sleep 1; done
  echo "The daemon did not exit at the checkpoint; it was not force-stopped." >&2
  return 1
}
# The running app is asked to quit by exact path; it is never killed.
quiet_client() {
  local pid i
  pid="$(client_pid)" && [ -n "$pid" ] || return 0
  osascript -e "quit application \"$APP\"" || true
  for ((i = 0; i < TIMEOUT; i++)); do ps -p "$pid" >/dev/null 2>&1 || { CLIENT_RUNNING=1; return 0; }; sleep 1; done
  die "Sanad.app did not quit; quit it yourself and rerun. Nothing was changed."
}
# Pre-state, then renames only: the backup is never erased before the restore.
txn_begin() {
  rm -rf "$TXN"; mkdir -p "$TXN/backup"; : > "$TXN/state"
  [ -f "$PLIST" ] && echo plist >> "$TXN/state"
  [ -f "$SANAD_BIN" ] && echo bin >> "$TXN/state"
  [ -d "$APP" ] && echo app >> "$TXN/state"
  [ ! -f "$SANAD_BIN" ] || "$SANAD_BIN" version > "$TXN/version" 2>/dev/null || true
  return 0
}
txn_swap() {
  [ ! -f "$SANAD_BIN" ] || mv "$SANAD_BIN" "$TXN/backup/sanad"
  mv "$OUT/sanad" "$SANAD_BIN"
  [ ! -d "$APP" ] || mv "$APP" "$TXN/backup/Sanad.app"
  mv "$OUT/Sanad.app" "$APP"
}
txn_restore() {
  local version
  [ -d "$TXN" ] || return 0
  [ ! -f "$TXN/backup/sanad" ] || { [ ! -f "$SANAD_BIN" ] || mv "$SANAD_BIN" "$TXN/new-sanad"; mv "$TXN/backup/sanad" "$SANAD_BIN"; }
  [ ! -d "$TXN/backup/Sanad.app" ] || { [ ! -d "$APP" ] || mv "$APP" "$TXN/new-app"; mv "$TXN/backup/Sanad.app" "$APP"; }
  if grep -q plist "$TXN/state"; then [ -z "$(daemon_pid)" ] || checkpoint_exit || echo "warning: the Agent did not stop at the checkpoint" >&2; "$SANAD_BIN" service start || true; else "$SANAD_BIN" service uninstall || true; fi
  version="$(sed -n 's/^Version: //p' "$TXN/version" 2>/dev/null || true)"
  [ -z "$version" ] || wait_served "$version" "$(file_sha "$SANAD_BIN")" "" "" || echo "warning: the previous Agent did not answer with $version" >&2
  rm -rf "$TXN"
}
start_agent() { if [ -n "$1" ]; then checkpoint_exit; elif grep -q plist "$TXN/state"; then "$SANAD_BIN" service start; else "$SANAD_BIN" service install; fi; }
prune_builds() {
  local dir prev=""
  for dir in "$BUILDS"/*/; do
    [ "$dir" = "$OUT/" ] && continue
    if [ -z "$prev" ] || [ "$dir" -nt "$prev" ]; then [ -z "$prev" ] || rm -rf "$prev"; prev="$dir"; else rm -rf "$dir"; fi
  done
}

build() {
  local app_path
  need_identity
  STAGE="$BUILDS/.stage.$$"; rm -rf "$STAGE"
  git -C "$ROOT" worktree add --detach "$STAGE/src" "$SHA"
  (cd "$STAGE/src/agent" && fvm dart pub get)
  (cd "$STAGE/src/agent" && fvm dart compile exe -DSANAD_AGENT_VERSION="$VERSION" -DSANAD_AGENT_COMMIT="$SHA" bin/sanad_agent.dart -o "$STAGE/sanad")
  codesign --force --options runtime "$TIMESTAMP" --identifier com.eaststarai.sanad.agent --entitlements "$STAGE/src/.github/release/macos_agent.entitlements" --sign "$IDENTITY" "$STAGE/sanad"
  check_team "$STAGE/sanad"
  (cd "$STAGE/src/client" && MACOS_SIGNING_IDENTITY="$IDENTITY" release/macos/build_macos_dmg.sh)
  app_path="$STAGE/src/client/build/macos/Build/Products/Release/Sanad.app"
  /usr/libexec/PlistBuddy -c 'Set :SUEnableAutomaticChecks false' -c 'Set :SUAutomaticallyUpdate false' -c 'Set :SUAllowsAutomaticUpdates false' "$app_path/Contents/Info.plist"
  codesign --force --sign "$IDENTITY" --options runtime "$TIMESTAMP" --entitlements "$STAGE/src/client/macos/Runner/Release.entitlements" "$app_path"
  codesign --verify --deep --strict "$app_path"
  check_team "$app_path"
  cp -a "$app_path" "$STAGE/Sanad.app"
  printf 'version=%s\ncommit=%s\nsha256=%s\n' "$VERSION" "$SHA" "$(file_sha "$STAGE/sanad")" > "$STAGE/manifest"
  git -C "$ROOT" worktree remove --force "$STAGE/src"
  rm -rf "$OUT"
  mv "$STAGE" "$OUT"
}

install_pair() {
  local version sha old start
  version="$(sed -n 's/^version=//p' "$OUT/manifest" 2>/dev/null || true)" sha="$(sed -n 's/^sha256=//p' "$OUT/manifest" 2>/dev/null || true)"
  [ -n "$version" ] && [ -n "$sha" ] && [ "$(sed -n 's/^commit=//p' "$OUT/manifest" 2>/dev/null)" = "$SHA" ] &&
    [ -x "$OUT/sanad" ] && [ -d "$OUT/Sanad.app" ] || die "No complete build for $SHA; run 'build --commit $SHA' first."
  for target in "$OUT/sanad" "$OUT/Sanad.app"; do codesign --verify --deep --strict "$target" || die "The built signature of $target is invalid."; check_team "$target"; done
  [ ! -d "$TXN" ] || txn_restore
  preflight
  quiet_client
  old="$(daemon_pid)"
  start="$(ps -o lstart= -p "$old" 2>/dev/null || true)"
  txn_begin
  # Rename first: a running process keeps its file, and the supervisor starts
  # the new build after the checkpoint.
  if ! txn_swap || ! start_agent "$old" || ! wait_served "$version" "$sha" "$old" "$start"; then
    txn_restore || die "The install failed and the restore did not finish; the backup is under $TXN."
    die "The install failed; the previous state was restored."
  fi
  rm -rf "$TXN"
  prune_builds
  [ "$CLIENT_RUNNING" = 0 ] || open "$APP"
}

case "$CMD" in build) build ;; install) install_pair ;; esac
