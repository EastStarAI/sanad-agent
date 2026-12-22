#!/bin/bash
# Builds one immutable local production pair for a full SHA; installing is a runbook.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IDENTITY="${SANAD_SIGNING_IDENTITY:-}"; COMMIT=""; BUILD=""; STAGE=""
die() { echo "$*" >&2; exit 1; }
while [ $# -gt 0 ]; do
  case "$1" in
    --commit) COMMIT="${2:?--commit needs a SHA}"; shift 2 ;;
    --identity) IDENTITY="${2:?--identity needs a value}"; shift 2 ;;
    *) die "Unknown argument: $1" ;;
  esac
done
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "Pass the full 40-character SHA, not a branch or short name."
SHA="$(git -C "$ROOT" rev-parse --verify "$COMMIT^{commit}")" || die "No commit at $COMMIT."
[ "$SHA" = "$COMMIT" ] || die "$COMMIT is not a commit; it resolves to $SHA."
TEAM=UC2824B99G
[ "$IDENTITY" = "Developer ID Application: NanoSoft LY LLC ($TEAM)" ] || die "Pass the expected Developer ID Application identity for team $TEAM via --identity or SANAD_SIGNING_IDENTITY."
BUILDS="$HOME/.sanad/local-build"; OUT="$BUILDS/$SHA"; LOCK="$BUILDS/.publish"
check_destination() { [[ ! -e "$OUT" && ! -L "$OUT" ]] || die "A build for $SHA already exists at $OUT and is never replaced."; }
check_destination
cleanup() {
  if [ -n "$BUILD" ]; then
    git -C "$ROOT" worktree remove --force "$BUILD/src" 2>/dev/null || true
    rm -rf "$BUILD" || true
  fi
  [ -z "$STAGE" ] || rm -rf "$STAGE" || true
  rmdir "$LOCK"
}
mkdir -p "$BUILDS"
mkdir "$LOCK" 2>/dev/null || die "Another build is publishing; retry when it is done."
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
check_destination
BUILD="$(mktemp -d "${TMPDIR:-/tmp}/sanad-build.XXXXXXXX")"
git -C "$ROOT" worktree add --detach "$BUILD/src" "$SHA" >/dev/null
version() { awk '/^version:/ {split($2, parts, "+"); print parts[1]}' "$BUILD/src/$1/pubspec.yaml"; }
VERSION="$(version agent)"; CLIENT_VERSION="$(version client)"
[ -n "$VERSION" ] && [ -n "$CLIENT_VERSION" ] || die "No Agent or Client version at $SHA."
file_sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
check_team() {
  local signed_team
  signed_team="$(codesign -dv --verbose=2 "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  [ "$signed_team" = "$TEAM" ] || die "The signed team of $1 is not $TEAM."
}
(cd "$BUILD/src/agent" && fvm dart pub get && fvm dart compile exe -DSANAD_AGENT_VERSION="$VERSION" -DSANAD_AGENT_COMMIT="$SHA" bin/sanad_agent.dart -o "$BUILD/sanad")
codesign --force --options runtime --timestamp --identifier com.eaststarai.sanad.agent --entitlements "$BUILD/src/.github/release/macos_agent.entitlements" --sign "$IDENTITY" "$BUILD/sanad"
(cd "$BUILD/src/client" && unset SANAD_SKIP_BUILD SANAD_ENV_CONFIG KEYCHAIN_PATH && MACOS_SIGNING_IDENTITY="$IDENTITY" release/macos/build_macos_dmg.sh)
APP="$BUILD/src/client/build/macos/Build/Products/Release/Sanad.app"
/usr/libexec/PlistBuddy -c 'Set :SUEnableAutomaticChecks false' -c 'Set :SUAutomaticallyUpdate false' -c 'Set :SUAllowsAutomaticUpdates false' "$APP/Contents/Info.plist"
codesign --force --sign "$IDENTITY" --options runtime --timestamp --entitlements "$BUILD/src/client/macos/Runner/Release.entitlements" "$APP"
STAGE="$(mktemp -d "$BUILDS/.stage.XXXXXXXX")"
cp -p "$BUILD/sanad" "$STAGE/sanad"; cp -a "$APP" "$STAGE/Sanad.app"
codesign --verify --strict "$STAGE/sanad" || die 'bad signature: /sanad'
codesign --verify --deep --strict "$STAGE/Sanad.app" || die 'bad signature: /Sanad.app'
check_team "$STAGE/sanad"; check_team "$STAGE/Sanad.app"
EMBEDDED="$("$STAGE/sanad" version)"
grep -Fxq "Version: $VERSION" <<< "$EMBEDDED" || die "The staged Agent does not report version $VERSION."
grep -Fxq "Commit: $SHA" <<< "$EMBEDDED" || die "The staged Agent does not report commit $SHA."
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$STAGE/Sanad.app/Contents/Info.plist")" = "$CLIENT_VERSION" ] || die "The staged app does not report $CLIENT_VERSION."
DIGEST="$(file_sha "$BUILD/sanad")"; STAGED_DIGEST="$(file_sha "$STAGE/sanad")"
[ -n "$DIGEST" ] && [ "$DIGEST" = "$STAGED_DIGEST" ] || die "The staged Agent digest does not match."
printf 'version=%s\ncommit=%s\nsha256=%s\nclient_version=%s\n' "$VERSION" "$SHA" "$DIGEST" "$CLIENT_VERSION" > "$STAGE/manifest"
git -C "$ROOT" worktree remove --force "$BUILD/src"; rm -rf "$BUILD"; BUILD=""
mv "$STAGE" "$OUT"; printf 'Built %s\n' "$OUT"
