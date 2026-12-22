#!/bin/bash
# One local production pair: build it atomically, install it as a guarded transaction.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOME_DIR="${SANAD_LOCAL_HOME:-$HOME/.sanad}"
APP_DIR="${SANAD_LOCAL_APP_DIR:-/Applications}"
IDENTITY="${SANAD_SIGNING_IDENTITY:-}"
TIMESTAMP="${SANAD_CODESIGN_TIMESTAMP:---timestamp}"
TIMEOUT="${SANAD_WAIT_TIMEOUT:-90}"
COMMIT=""
CMD=""
PORT=58085
PREV=""
STAGE=""
CLIENT_RUNNING=0

die() { echo "$*" >&2; exit 1; }
usage() { echo "usage: build_and_install_macos.sh <build|install> [--commit <sha>] [--identity <id>] [--port <n>] [--home <dir>]"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --commit) COMMIT="$2"; shift 2 ;;
    --identity) IDENTITY="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --home) HOME_DIR="$2"; shift 2 ;;
    build | install) CMD="$1"; shift ;;
    *) die "Unknown argument: $1" ;;
  esac
done
[ -n "$CMD" ] || { usage; exit 2; }
[[ "$HOME_DIR" == /* && "$HOME_DIR" != / && "$HOME_DIR" != */../* && "$HOME_DIR" != */.. ]] || die "Home must be an absolute path without '..'."
[[ "$PORT" =~ ^[0-9]{1,5}$ ]] || die "Port must be 1-65535."
((10#$PORT >= 1 && 10#$PORT <= 65535)) || die "Port must be 1-65535."

export SANAD_HOME="$HOME_DIR"
BUILDS="$HOME_DIR/local-build"
TXN="$BUILDS/.txn"
SANAD_BIN="$HOME_DIR/bin/sanad"
TOKEN="$HOME_DIR/.local_token"
APP="$APP_DIR/Sanad.app"
PLIST="$HOME/Library/LaunchAgents/com.eaststarai.sanad.agent.plist"
BASE="http://127.0.0.1:$PORT"
SHA="$(git -C "$ROOT" rev-parse --verify "${COMMIT:-HEAD}^{commit}" 2>/dev/null)" || die "No commit at ${COMMIT:-HEAD}."
VERSION="$(git -C "$ROOT" show "$SHA:agent/pubspec.yaml" 2>/dev/null | sed -n 's/^version: \([^+]*\).*/\1/p' || true)"
[ -n "$VERSION" ] || die "No Agent version at $SHA; check --commit."
OUT="$BUILDS/$SHA"
cleanup() { rm -rf "$STAGE"; git -C "$ROOT" worktree prune; }
trap cleanup EXIT

check_team() {
  local team
  team="$(sed -n 's/.*(\([A-Z0-9]*\))$/\1/p' <<< "$IDENTITY")"
  [ -n "$team" ] || die "The signing identity does not name a team: $IDENTITY."
  [ "$(codesign -dv --verbose=2 "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p')" = "$team" ] || die "The signed team of $1 is not $team."
}
file_sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
# -x: the whole command line must match, so a process that only mentions the path is never the Agent.
daemon_pid() { pgrep -fx -- "${SANAD_BIN//./\\.} daemon --child-process" || true; }
client_pid() { pgrep -fx -- "${APP//./\\.}/Contents/MacOS/Sanad" || true; }
listener_pid() { lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1 || true; }
preflight() {
  if [ -n "$(listener_pid)" ] && [ "$(listener_pid)" != "$(daemon_pid)" ]; then
    die "Port $PORT is served by another runtime; run 'sanad-dev stop' first."
  fi
}
# The token goes to curl on stdin so it never appears in a process argument.
token() { printf 'header = "x-sanad-local-token: %s"\n' "$(cat "$TOKEN")"; }
health() { token | curl -fsS --max-time 2 --config - "$BASE/health"; }
wait_served() { # version sha256 old-start
  local i body
  for ((i = 0; i < TIMEOUT; i++)); do
    body="$(health 2>/dev/null || true)"
    if [[ "$body" == *"\"version\":\"$1\""* ]] && [[ "$body" == *'"is_source":false'* ]] &&
      [ -n "$(daemon_pid)" ] && [ "$(ps -o lstart= -p "$(daemon_pid)")" != "$3" ] &&
      [ "$(file_sha "$SANAD_BIN")" = "$2" ]; then
      return 0
    fi
    sleep 1
  done
  return 1
}
# The checkpoint restart: the child exits and the supervisor starts the renamed file.
checkpoint_exit() {
  local body
  [ -n "$(daemon_pid)" ] || return 0
  body="$(token | curl -sS --config - -X POST "$BASE/restart?timeout_seconds=$TIMEOUT")" || return 1
  [[ "$body" == *'"success":true'* ]]
}
# The running app is asked to quit by exact path; it is never killed.
quiet_client() {
  local pid i
  pid="$(client_pid)"
  [ -n "$pid" ] || return 0
  osascript -e "quit application \"$APP\"" || true
  for ((i = 0; i < TIMEOUT; i++)); do
    if ! ps -p "$pid" >/dev/null 2>&1; then
      CLIENT_RUNNING=1
      return 0
    fi
    sleep 1
  done
  die "Sanad.app did not quit; quit it yourself and rerun. Nothing was changed."
}
# Pre-state, then renames only: the backup is never erased before the restore.
# The build stays immutable: only a copy beside the target is renamed in.
txn_swap() {
  rm -rf "$TXN"
  rm -rf "$SANAD_BIN.new" "$APP.new"
  mkdir -p "$TXN/backup"
  : > "$TXN/state"
  if [ -f "$PLIST" ]; then echo plist >> "$TXN/state"; fi
  if [ -f "$SANAD_BIN" ]; then echo bin >> "$TXN/state"; fi
  if [ -d "$APP" ]; then echo app >> "$TXN/state"; fi
  if [ -f "$SANAD_BIN" ]; then
    mv "$SANAD_BIN" "$TXN/backup/sanad" || return 1
  fi
  cp -c "$OUT/sanad" "$SANAD_BIN.new" 2>/dev/null || cp -a "$OUT/sanad" "$SANAD_BIN.new" || return 1
  mv "$SANAD_BIN.new" "$SANAD_BIN" || return 1
  if [ -d "$APP" ]; then
    mv "$APP" "$TXN/backup/Sanad.app" || return 1
  fi
  cp -cR "$OUT/Sanad.app" "$APP.new" 2>/dev/null || cp -a "$OUT/Sanad.app" "$APP.new" || return 1
  mv "$APP.new" "$APP" || return 1
}
restore_one() { # backup name, target
  [ -e "$TXN/backup/$1" ] || return 0
  rm -rf "$2"
  mv "$TXN/backup/$1" "$2"
}
# Any failed step keeps the transaction, so the next run can restore it again.
txn_restore() {
  [ -d "$TXN" ] || return 0
  if grep -q plist "$TXN/state"; then
    restore_one sanad "$SANAD_BIN" || return 1
    restore_one Sanad.app "$APP" || return 1
    if [ -n "$(daemon_pid)" ]; then checkpoint_exit || echo "warning: the Agent did not stop at the checkpoint" >&2; fi
    "$SANAD_BIN" service start || true
  else
    "$SANAD_BIN" service uninstall || true
    rm -f "$SANAD_BIN"
    rm -rf "$APP"
  fi
  [ "$CLIENT_RUNNING" = 0 ] || open "$APP"
  rm -rf "$TXN"
}
start_agent() {
  if [ -n "$1" ]; then
    checkpoint_exit
  elif grep -q plist "$TXN/state"; then
    "$SANAD_BIN" service start
  else
    "$SANAD_BIN" service install
  fi
}
prune_builds() {
  local dir
  for dir in "$BUILDS"/*/; do
    if [ "$dir" != "$OUT/" ] && [ "$dir" != "$PREV" ]; then
      rm -rf "$dir"
    fi
  done
}

build() {
  local app_path
  [ -n "$IDENTITY" ] || die "No signing identity: pass --identity or set SANAD_SIGNING_IDENTITY."
  STAGE="$BUILDS/.stage.$$"
  rm -rf "$STAGE"
  git -C "$ROOT" worktree add --detach "$STAGE/src" "$SHA"
  (cd "$STAGE/src/agent" && fvm dart pub get)
  (cd "$STAGE/src/agent" && fvm dart compile exe -DSANAD_AGENT_VERSION="$VERSION" -DSANAD_AGENT_COMMIT="$SHA" bin/sanad_agent.dart -o "$STAGE/sanad")
  codesign --force --options runtime "$TIMESTAMP" --identifier com.eaststarai.sanad.agent --entitlements "$STAGE/src/.github/release/macos_agent.entitlements" --sign "$IDENTITY" "$STAGE/sanad"
  check_team "$STAGE/sanad"
  (cd "$STAGE/src/client" && MACOS_SIGNING_IDENTITY="$IDENTITY" release/macos/build_macos_dmg.sh)
  app_path="$STAGE/src/client/build/macos/Build/Products/Release/Sanad.app"
  /usr/libexec/PlistBuddy -c 'Set :SUEnableAutomaticChecks false' -c 'Set :SUAutomaticallyUpdate false' -c 'Set :SUAllowsAutomaticUpdates false' "$app_path/Contents/Info.plist"
  codesign --force --sign "$IDENTITY" --options runtime "$TIMESTAMP" --entitlements "$STAGE/src/client/macos/Runner/Release.entitlements" "$app_path"
  check_team "$app_path"
  cp -a "$app_path" "$STAGE/Sanad.app"
  printf 'version=%s\ncommit=%s\nsha256=%s\n' "$VERSION" "$SHA" "$(file_sha "$STAGE/sanad")" > "$STAGE/manifest"
  git -C "$ROOT" worktree remove --force "$STAGE/src"
  rm -rf "$OUT"
  mv "$STAGE" "$OUT"
}

install_pair() {
  local version sha old start
  version="$(sed -n 's/^version=//p' "$OUT/manifest" 2>/dev/null || true)"
  sha="$(sed -n 's/^sha256=//p' "$OUT/manifest" 2>/dev/null || true)"
  if [ -z "$version" ] || [ -z "$sha" ] || [ "$(sed -n 's/^commit=//p' "$OUT/manifest" 2>/dev/null)" != "$SHA" ] || [ ! -x "$OUT/sanad" ] || [ ! -d "$OUT/Sanad.app" ]; then
    die "No complete build for $SHA; run 'build --commit $SHA' first."
  fi
  codesign --verify --strict "$OUT/sanad" || die "The built Agent signature is invalid."
  codesign --verify --deep --strict "$OUT/Sanad.app" || die "The built Client signature is invalid."
  check_team "$OUT/sanad"
  check_team "$OUT/Sanad.app"
  [ ! -d "$TXN" ] || txn_restore
  preflight
  quiet_client
  old="$(daemon_pid)"
  start="$(ps -o lstart= -p "$old" 2>/dev/null || true)"
  PREV="$(grep -l "^sha256=$(file_sha "$SANAD_BIN")" "$BUILDS"/*/manifest 2>/dev/null | head -1 || true)"
  PREV="${PREV:+${PREV%/manifest}/}"
  if ! txn_swap || ! start_agent "$old" || ! wait_served "$version" "$sha" "$start"; then
    if ! txn_restore; then
      die "The install failed and the restore did not finish; the backup is under $TXN."
    fi
    die "The install failed; the previous state was restored."
  fi
  rm -rf "$TXN"
  prune_builds
  [ "$CLIENT_RUNNING" = 0 ] || open "$APP"
}

case "$CMD" in
  build) build ;;
  install) install_pair ;;
esac
