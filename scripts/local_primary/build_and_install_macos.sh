#!/bin/bash
# Build, sign, install, restart and roll back the owner's local Sanad pair.
# The owner's live steps are recorded in docs/plans/tasks/708-local-production-build.md.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HOME_DIR="${SANAD_LOCAL_HOME:-$HOME/.sanad}"
APP_DIR="${SANAD_LOCAL_APP_DIR:-/Applications}"
IDENTITY="${SANAD_SIGNING_IDENTITY:-}"
TIMESTAMP="${SANAD_CODESIGN_TIMESTAMP:---timestamp}"
DRY_RUN="${DRY_RUN:-0}"
COMMIT=""
CMD=""
PORT=58085
# How long one checkpoint or health wait may take; a test lowers it.
TIMEOUT="${SANAD_WAIT_TIMEOUT:-90}"
CLIENT_RUNNING=0
CLIENT_REOPENED=0
WORK=""

die() { echo "$*" >&2; exit 1; }
run() {
  printf '+ %s\n' "$*"
  [ "$DRY_RUN" = 1 ] || "$@"
}
run_in() {
  local dir="$1"
  shift
  printf '+ (cd %s && %s)\n' "$dir" "$*"
  [ "$DRY_RUN" = 1 ] || (cd "$dir" && "$@")
}
reopen_client() {
  [ "$CLIENT_RUNNING" = 1 ] && [ "$CLIENT_REOPENED" = 0 ] || return 0
  CLIENT_REOPENED=1
  run open "$APP" || true
}
cleanup() {
  local status=$?
  reopen_client
  [ -z "$WORK" ] || { git -C "$ROOT" worktree remove --force "$WORK/src" 2>/dev/null || true; rm -rf "$WORK"; }
  return "$status"
}
trap cleanup EXIT
usage() {
  cat <<'EOF'
usage: build_and_install_macos.sh <build|install|restart|logs|rollback> [options]
  --commit <sha>   --identity <id>   --port <n>   --home <dir>   --dry-run
install refuses while another runtime serves the port; restart uses the
checkpoint and never a hard stop.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --commit) COMMIT="$2"; shift 2 ;;
    --identity) IDENTITY="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    --home) HOME_DIR="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h | --help) usage; exit 0 ;;
    build | install | restart | logs | rollback) CMD="$1"; shift ;;
    *) die "Unknown argument: $1" ;;
  esac
done
[ -n "$CMD" ] || { usage; exit 2; }

[[ -n "$HOME_DIR" && "$HOME_DIR" == /* && "$HOME_DIR" != / && "$HOME_DIR" != */../* && "$HOME_DIR" != */.. ]] ||
  die "Home must be an absolute path without '..'."
if ! [[ "$PORT" =~ ^[0-9]{1,5}$ ]] || (( 10#$PORT < 1 || 10#$PORT > 65535 )); then die "Port must be 1-65535."; fi
export SANAD_HOME="$HOME_DIR"
BUILDS="$HOME_DIR/local-build"
SANAD_BIN="$HOME_DIR/bin/sanad"
APP="$APP_DIR/Sanad.app"
BASE="http://127.0.0.1:$PORT"
SHA="$(git -C "$ROOT" rev-parse --verify "${COMMIT:-HEAD}^{commit}" 2>/dev/null)" ||
  die "No commit at ${COMMIT:-HEAD}."
VERSION="$(git -C "$ROOT" show "$SHA:agent/pubspec.yaml" 2>/dev/null |
  sed -n 's/^version: \([^+]*\).*/\1/p' || true)"
[ -n "$VERSION" ] || die "No Agent version at $SHA; check --commit."
OUT="$BUILDS/$SHA"
PREVIOUS="$BUILDS/.previous"
FAILED="$BUILDS/failed"

need_identity() {
  [ -n "$IDENTITY" ] ||
    die "No signing identity: pass --identity or set SANAD_SIGNING_IDENTITY."
}
check_team() {
  local team
  [ "$DRY_RUN" = 1 ] && return 0
  team="$(sed -n 's/.*(\([A-Z0-9]*\))$/\1/p' <<< "$IDENTITY")"
  [ -n "$team" ] || die "The signing identity does not name a team: $IDENTITY."
  [ "$(codesign -dv --verbose=2 "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p')" = "$team" ] ||
    die "The signed team of $1 is not $team."
}
# The token goes to curl on stdin so it never appears in a process argument.
token_header() { printf 'header = "x-sanad-local-token: %s"\n' "$(cat "$HOME_DIR/.local_token")"; }
health() {
  [ -f "$HOME_DIR/.local_token" ] || return 1
  token_header | curl -fsS --max-time 2 --config - "$BASE/health"
}
served_version() { health 2>/dev/null | sed -n 's/.*"version":"\([^"]*\)".*/\1/p'; }
installed_field() { "$SANAD_BIN" version 2>/dev/null | sed -n "s/^$1: //p" || true; }
# /health names the served version; it has no commit field, so the commit is
# read from the installed binary. An Agent of another version fails the wait.
wait_served() {
  local want="$1" commit="${2:-}" i
  [ -n "$want" ] || return 1
  if [ "$DRY_RUN" = 1 ]; then
    echo "+ wait until /health reports $want and $SANAD_BIN reports ${commit:-any commit}"
    return 0
  fi
  for ((i = 0; i < TIMEOUT; i++)); do
    if [ "$(served_version)" = "$want" ] &&
      { [ -z "$commit" ] || installed_field Commit | grep -q "^$commit"; }; then
      return 0
    fi
    sleep 1
  done
  return 1
}
daemon_pid() { pgrep -f "$SANAD_BIN daemon" || true; }
preflight() {
  local pid owner
  pid="$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1 || true)"
  [ -z "$pid" ] && return 0
  owner="$(ps -o command= -p "$pid")"
  # The Agent may be wrapped (interpreter first in the command line), so the
  # installed invocation is matched anywhere in it; another runtime never has it.
  [[ "$owner" == *"$SANAD_BIN daemon"* ]] ||
    die "Port $PORT is served by another runtime ($owner); run 'sanad-dev stop' first."
}
# Asks the daemon for the checkpoint restart and waits for its exit. A refusal
# or a timeout leaves the daemon running: it never falls back to a hard stop.
checkpoint_exit() {
  local pid body i
  [ -f "$HOME_DIR/.local_token" ] || die "No local token in $HOME_DIR."
  if [ "$DRY_RUN" = 1 ]; then
    echo "+ POST $BASE/restart?timeout_seconds=$TIMEOUT with the local token, then wait for exit"
    return 0
  fi
  pid="$(daemon_pid)"
  body="$(token_header | curl -sS --config - -X POST "$BASE/restart?timeout_seconds=$TIMEOUT")" ||
    die "The restart request failed; the daemon keeps running."
  [[ "$body" == *'"success":true'* ]] ||
    die "The daemon refused the restart ($body); it keeps running, nothing was stopped."
  for ((i = 0; i < TIMEOUT; i++)); do
    if [ -n "$pid" ]; then
      ps -p "$pid" >/dev/null 2>&1 || return 0
    elif ! health >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  die "The daemon did not exit after the checkpoint; it was not force-stopped."
}
client_pid() { pgrep -f "$APP/Contents/MacOS/Sanad" || true; }
# A running app bundle is never replaced: it is asked to quit and, if it does
# not, the script stops before changing anything.
quiet_client() {
  local pid i
  pid="$(client_pid)"
  [ -z "$pid" ] && return 0
  run osascript -e "tell application id \"com.eaststarai.sanad\" to quit"
  if [ "$DRY_RUN" = 1 ]; then CLIENT_RUNNING=1; echo "+ wait for Sanad.app to quit"; return 0; fi
  for ((i = 0; i < TIMEOUT; i++)); do
    if ! ps -p "$pid" >/dev/null 2>&1; then CLIENT_RUNNING=1; return 0; fi
    sleep 1
  done
  die "Sanad.app did not quit; quit it yourself and rerun. Nothing was changed."
}
swap_in() {
  run rm -rf "$PREVIOUS"
  run mkdir -p "$PREVIOUS"
  if [ -f "$SANAD_BIN" ]; then
    [ "$DRY_RUN" = 1 ] && echo "+ record the running pair's version in $PREVIOUS/identity"
    [ "$DRY_RUN" = 1 ] || "$SANAD_BIN" version >"$PREVIOUS/identity" 2>/dev/null || true
    run mv "$SANAD_BIN" "$PREVIOUS/sanad"
  fi
  run mv "$OUT/sanad" "$SANAD_BIN"
  [ -d "$APP" ] && run mv "$APP" "$PREVIOUS/Sanad.app"
  run mv "$OUT/Sanad.app" "$APP"
  return 0
}
# Puts the previous pair back and proves its own version is the one served.
restore_pair() {
  local version commit
  [ -f "$PREVIOUS/sanad" ] || return 1
  version="$(sed -n 's/^Version: //p' "$PREVIOUS/identity" 2>/dev/null || true)"
  commit="$(sed -n 's/^Commit: //p' "$PREVIOUS/identity" 2>/dev/null || true)"
  if [ -n "$(daemon_pid)" ]; then checkpoint_exit; fi
  run rm -rf "$FAILED"
  run mkdir -p "$FAILED"
  [ -f "$SANAD_BIN" ] && run mv "$SANAD_BIN" "$FAILED/sanad"
  [ -d "$APP" ] && run mv "$APP" "$FAILED/Sanad.app"
  run mv "$PREVIOUS/sanad" "$SANAD_BIN"
  [ -d "$PREVIOUS/Sanad.app" ] && run mv "$PREVIOUS/Sanad.app" "$APP"
  if [ -n "$version" ]; then
    run "$SANAD_BIN" service install --expected-version "$version" --health-timeout 60
  else
    run "$SANAD_BIN" service install
  fi
  [ -z "$version" ] || wait_served "$version" "$commit"
}
prune_builds() {
  run find "$BUILDS" -mindepth 1 -maxdepth 1 ! -name "$SHA" ! -name .previous -exec rm -rf {} +
}

install_pair() {
  [ -x "$OUT/sanad" ] && [ -d "$OUT/Sanad.app" ] ||
    die "No build for $SHA under $OUT; run 'build --commit $SHA' first."
  preflight
  quiet_client
  if [ -n "$(daemon_pid)" ]; then checkpoint_exit; fi
  swap_in
  if ! run "$SANAD_BIN" service install --expected-version "$VERSION" --health-timeout 60 ||
    ! wait_served "$VERSION" "$SHA"; then
    if [ -f "$PREVIOUS/sanad" ]; then
      restore_pair || die "The new pair failed and the previous pair was not restored; it is kept under $PREVIOUS."
      die "The new pair failed; the previous pair was restored."
    fi
    run "$SANAD_BIN" service uninstall || true
    [ -f "$SANAD_BIN" ] && run mv "$SANAD_BIN" "$OUT/sanad"
    [ -d "$APP" ] && run mv "$APP" "$OUT/Sanad.app"
    die "The first install failed and was removed. Start the source pair again with: sanad-dev run"
  fi
  reopen_client
  prune_builds
}
restart_agent() {
  if [ "$DRY_RUN" = 1 ] || [ -n "$(daemon_pid)" ]; then checkpoint_exit; fi
  run "$SANAD_BIN" service start
  wait_served "$(installed_field Version)" "$(installed_field Commit)" ||
    die "The Agent did not come back with its own version on $BASE/health."
}
logs() { run tail -n 50 -F "$HOME_DIR/logs/daemon.log" "$HOME_DIR/logs/daemon.error.log"; }
rollback() {
  [ -f "$PREVIOUS/sanad" ] || die "No previous pair under $PREVIOUS."
  restore_pair || die "The previous pair was restored but did not become healthy."
}

build() {
  local app_path
  need_identity
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/sanad-local-build.XXXXXX")"
  run git -C "$ROOT" worktree add --detach "$WORK/src" "$SHA"
  run rm -rf "$OUT"
  run mkdir -p "$OUT"
  run_in "$WORK/src/agent" fvm dart pub get
  run_in "$WORK/src/agent" fvm dart compile exe -DSANAD_AGENT_VERSION="$VERSION" \
    -DSANAD_AGENT_COMMIT="$SHA" bin/sanad_agent.dart -o "$OUT/sanad"
  run codesign --force --options runtime "$TIMESTAMP" --identifier com.eaststarai.sanad.agent \
    --entitlements "$WORK/src/.github/release/macos_agent.entitlements" --sign "$IDENTITY" "$OUT/sanad"
  check_team "$OUT/sanad"
  run_in "$WORK/src/client" env MACOS_SIGNING_IDENTITY="$IDENTITY" release/macos/build_macos_dmg.sh
  app_path="$WORK/src/client/build/macos/Build/Products/Release/Sanad.app"
  run /usr/libexec/PlistBuddy -c 'Set :SUEnableAutomaticChecks false' "$app_path/Contents/Info.plist"
  run /usr/libexec/PlistBuddy -c 'Set :SUAutomaticallyUpdate false' "$app_path/Contents/Info.plist"
  run codesign --force --sign "$IDENTITY" --options runtime "$TIMESTAMP" \
    --entitlements "$WORK/src/client/macos/Runner/Release.entitlements" "$app_path"
  run codesign --verify --deep --strict "$app_path"
  check_team "$app_path"
  run cp -a "$app_path" "$OUT/Sanad.app"
}

case "$CMD" in
  build) build ;;
  install) install_pair ;;
  restart) restart_agent ;;
  logs) logs ;;
  rollback) rollback ;;
esac
