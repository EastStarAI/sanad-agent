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
TIMEOUT=90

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

WORK=""
cleanup() {
  [ -n "$WORK" ] || return 0
  git -C "$ROOT" worktree remove --force "$WORK/src" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
usage: build_and_install_macos.sh <build|install|restart|logs|rollback> [options]

  --commit <sha>    commit to build (default: this checkout's HEAD)
  --identity <id>   codesign identity (or SANAD_SIGNING_IDENTITY)
  --home <dir>      Home to manage (default: ~/.sanad)
  --dry-run         print every step without changing anything

install refuses while another runtime serves the port; restart uses the
checkpoint and never a hard stop.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --commit) COMMIT="$2"; shift 2 ;;
    --identity) IDENTITY="$2"; shift 2 ;;
    --home) HOME_DIR="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h | --help) usage; exit 0 ;;
    build | install | restart | logs | rollback) CMD="$1"; shift ;;
    *) die "Unknown argument: $1" ;;
  esac
done
[ -n "$CMD" ] || { usage; exit 2; }

BUILDS="$HOME_DIR/local-build"
SANAD_BIN="$HOME_DIR/bin/sanad"
APP="$APP_DIR/Sanad.app"
PORT="$(sed -n 's/^LOCAL_GATEWAY_PORT=//p' "$HOME_DIR/.env" 2>/dev/null | tail -1)"
# The Agent's documented default when the Home does not set LOCAL_GATEWAY_PORT.
PORT="${PORT:-58085}"
BASE="http://127.0.0.1:$PORT"
SHA="${COMMIT:-$(git -C "$ROOT" rev-parse HEAD)}"
VERSION="$(git -C "$ROOT" show "$SHA:agent/pubspec.yaml" 2>/dev/null |
  sed -n 's/^version: \([^+]*\).*/\1/p' || true)"
[ -n "$VERSION" ] || die "No Agent version at $SHA; check --commit."
OUT="$BUILDS/$SHA"
PREVIOUS="$BUILDS/.previous"

need_identity() {
  [ -n "$IDENTITY" ] ||
    die "No signing identity: pass --identity or set SANAD_SIGNING_IDENTITY."
}

check_team() {
  local team
  [ "$DRY_RUN" = 1 ] && return 0
  team="$(sed -n 's/.*(\([A-Z0-9]*\))$/\1/p' <<< "$IDENTITY")"
  [ -z "$team" ] && return 0
  [ "$(codesign -dv --verbose=2 "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p')" = "$team" ] ||
    die "The signed team of $1 is not $team."
}

health() {
  [ -f "$HOME_DIR/.local_token" ] || return 1
  printf 'header = "x-sanad-local-token: %s"\n' "$(cat "$HOME_DIR/.local_token")" |
    curl -fsS --max-time 2 --config - "$BASE/health"
}

wait_health() {
  local i
  if [ "$DRY_RUN" = 1 ]; then echo "+ wait for $BASE/health"; return 0; fi
  for ((i = 0; i < TIMEOUT; i++)); do
    health >/dev/null 2>&1 && return 0
    sleep 1
  done
  return 1
}

daemon_pid() { pgrep -f "^$SANAD_BIN daemon$" || true; }

preflight() {
  local pid owner
  pid="$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1 || true)"
  [ -z "$pid" ] && return 0
  owner="$(ps -o command= -p "$pid")"
  case "$owner" in
    "$SANAD_BIN daemon"*) ;;
    *) die "Port $PORT is served by another runtime ($owner); run 'sanad-dev stop' first." ;;
  esac
}

checkpoint_exit() {
  local pid body i
  [ -f "$HOME_DIR/.local_token" ] || die "No local token in $HOME_DIR."
  if [ "$DRY_RUN" = 1 ]; then
    echo "+ POST $BASE/restart?timeout_seconds=$TIMEOUT with the local token, then wait for exit"
    return 0
  fi
  pid="$(daemon_pid)"
  body="$(printf 'header = "x-sanad-local-token: %s"\n' "$(cat "$HOME_DIR/.local_token")" |
    curl -sS --config - -X POST "$BASE/restart?timeout_seconds=$TIMEOUT")" ||
    die "The restart request failed; the daemon keeps running."
  case "$body" in
    *'"success":true'*) ;;
    *) die "The daemon refused the restart ($body); it keeps running, nothing was stopped." ;;
  esac
  for ((i = 0; i < TIMEOUT; i++)); do
    if [ -n "$pid" ]; then
      kill -0 "$pid" 2>/dev/null || return 0
    elif ! health >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  die "The daemon did not exit after the checkpoint; it was not force-stopped."
}

backup_previous() {
  run rm -rf "$PREVIOUS"
  run mkdir -p "$PREVIOUS"
  [ -f "$SANAD_BIN" ] && run cp -a "$SANAD_BIN" "$PREVIOUS/sanad"
  [ -d "$APP" ] && run cp -a "$APP" "$PREVIOUS/Sanad.app"
  return 0
}

restore_previous() {
  [ -f "$PREVIOUS/sanad" ] && run cp -a "$PREVIOUS/sanad" "$SANAD_BIN"
  [ -d "$PREVIOUS/Sanad.app" ] && { run rm -rf "$APP"; run cp -a "$PREVIOUS/Sanad.app" "$APP_DIR/"; }
  [ -f "$SANAD_BIN" ] && run "$SANAD_BIN" service install
  return 0
}

build() {
  local app_path
  need_identity
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/sanad-local-build.XXXXXX")"
  run git -C "$ROOT" worktree add --detach "$WORK/src" "$SHA"
  run mkdir -p "$OUT"
  run_in "$WORK/src/agent" fvm dart pub get
  run_in "$WORK/src/agent" fvm dart compile exe -DSANAD_AGENT_VERSION="$VERSION" \
    -DSANAD_AGENT_COMMIT="$SHA" bin/sanad_agent.dart -o "$OUT/sanad"
  run codesign --force --options runtime "$TIMESTAMP" --identifier com.eaststarai.sanad.agent \
    --entitlements "$WORK/src/.github/release/macos_agent.entitlements" --sign "$IDENTITY" "$OUT/sanad"
  check_team "$OUT/sanad"
  run_in "$WORK/src/client" env SANAD_SIGNING_IDENTITY="$IDENTITY" release/macos/build_macos_dmg.sh
  app_path="$WORK/src/client/build/macos/Build/Products/Release/Sanad.app"
  run /usr/libexec/PlistBuddy -c 'Set :SUEnableAutomaticChecks false' "$app_path/Contents/Info.plist"
  run /usr/libexec/PlistBuddy -c 'Set :SUAutomaticallyUpdate false' "$app_path/Contents/Info.plist"
  run codesign --force --sign "$IDENTITY" --options runtime "$TIMESTAMP" \
    --entitlements "$WORK/src/client/macos/Runner/Release.entitlements" "$app_path"
  run codesign --verify --deep --strict "$app_path"
  check_team "$app_path"
  run cp -a "$app_path" "$OUT/Sanad.app"
}

install_pair() {
  [ -x "$OUT/sanad" ] && [ -d "$OUT/Sanad.app" ] ||
    die "No build for $SHA under $OUT; run 'build --commit $SHA' first."
  preflight
  backup_previous
  run cp "$OUT/sanad" "$SANAD_BIN"
  run rm -rf "$APP"
  run cp -a "$OUT/Sanad.app" "$APP_DIR/"
  if ! run "$SANAD_BIN" service install --expected-version "$VERSION" --health-timeout 60 ||
    ! wait_health; then
    echo "Install failed; restoring the previous pair." >&2
    restore_previous
    exit 1
  fi
}

restart_agent() {
  if [ "$DRY_RUN" = 1 ] || [ -n "$(daemon_pid)" ]; then checkpoint_exit; fi
  run "$SANAD_BIN" service start
  wait_health || die "The Agent did not become healthy on $BASE/health."
}

logs() { run tail -n 50 -F "$HOME_DIR/logs/daemon.log" "$HOME_DIR/logs/daemon.error.log"; }

rollback() {
  [ -d "$PREVIOUS" ] || die "No previous pair under $PREVIOUS."
  restore_previous
  wait_health || die "The previous pair was restored but did not become healthy."
}

case "$CMD" in
  build) build ;;
  install) install_pair ;;
  restart) restart_agent ;;
  logs) logs ;;
  rollback) rollback ;;
esac
