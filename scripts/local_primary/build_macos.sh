#!/bin/bash
# Builds one immutable local production pair for a full SHA; installing is a runbook.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IDENTITY="${SANAD_SIGNING_IDENTITY:-}"
TIMESTAMP="${SANAD_CODESIGN_TIMESTAMP:---timestamp}"
COMMIT=""
STAGE=""

die() { echo "$*" >&2; exit 1; }
while [ $# -gt 0 ]; do
  case "$1" in
    --commit) COMMIT="$2"; shift 2 ;;
    --identity) IDENTITY="$2"; shift 2 ;;
    *) die "Unknown argument: $1" ;;
  esac
done
[ -n "$COMMIT" ] || { echo "usage: build_macos.sh --commit <full-sha> [--identity <id>]" >&2; exit 2; }
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "Pass the full 40-character SHA, not a branch or short name."
SHA="$(git -C "$ROOT" rev-parse --verify "$COMMIT^{commit}")" || die "No commit at $COMMIT."
[ "$SHA" = "$COMMIT" ] || die "$COMMIT is not a commit; it resolves to $SHA."
[ -n "$IDENTITY" ] || die "No signing identity: pass --identity or set SANAD_SIGNING_IDENTITY."
TEAM="$(sed -n 's/.*(\([A-Z0-9]*\))$/\1/p' <<< "$IDENTITY")"
[ -n "$TEAM" ] || die "The signing identity does not name a team: $IDENTITY."

BUILDS="$HOME/.sanad/local-build"
OUT="$BUILDS/$SHA"
[ ! -e "$OUT" ] || die "A complete build for $SHA already exists at $OUT and is never replaced."
VERSION="$(git -C "$ROOT" show "$SHA:agent/pubspec.yaml" | sed -n 's/^version: \([^+]*\).*/\1/p')"
[ -n "$VERSION" ] || die "No Agent version at $SHA."
file_sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
check_team() { [ "$(codesign -dv --verbose=2 "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p')" = "$TEAM" ] || die "The signed team of $1 is not $TEAM."; }

cleanup() {
  rm -rf "$STAGE"
  git -C "$ROOT" worktree prune
  rmdir "$BUILDS/.publish" 2>/dev/null || true
}
trap cleanup EXIT

mkdir -p "$BUILDS"
mkdir "$BUILDS/.publish" 2>/dev/null || die "Another build is publishing; retry when it is done."
STAGE="$BUILDS/.stage.$$"
git -C "$ROOT" worktree add --detach "$STAGE/src" "$SHA" >/dev/null
(cd "$STAGE/src/agent" && fvm dart pub get)
(cd "$STAGE/src/agent" && fvm dart compile exe -DSANAD_AGENT_VERSION="$VERSION" -DSANAD_AGENT_COMMIT="$SHA" bin/sanad_agent.dart -o "$STAGE/sanad")
codesign --force --options runtime "$TIMESTAMP" --identifier com.eaststarai.sanad.agent --entitlements "$STAGE/src/.github/release/macos_agent.entitlements" --sign "$IDENTITY" "$STAGE/sanad"
check_team "$STAGE/sanad"
codesign --verify --strict "$STAGE/sanad"
(cd "$STAGE/src/client" && MACOS_SIGNING_IDENTITY="$IDENTITY" release/macos/build_macos_dmg.sh)
APP="$STAGE/src/client/build/macos/Build/Products/Release/Sanad.app"
/usr/libexec/PlistBuddy -c 'Set :SUEnableAutomaticChecks false' -c 'Set :SUAutomaticallyUpdate false' -c 'Set :SUAllowsAutomaticUpdates false' "$APP/Contents/Info.plist"
codesign --force --sign "$IDENTITY" --options runtime "$TIMESTAMP" --entitlements "$STAGE/src/client/macos/Runner/Release.entitlements" "$APP"
cp -a "$APP" "$STAGE/Sanad.app"
codesign --verify --deep --strict "$STAGE/Sanad.app"
check_team "$STAGE/Sanad.app"
INSTALLED="$("$STAGE/sanad" version)"
[[ "$INSTALLED" == *"Version: $VERSION"* && "$INSTALLED" == *"Commit: $SHA"* ]] || die "The staged Agent does not report $VERSION at $SHA."
printf 'version=%s\ncommit=%s\nsha256=%s\n' "$VERSION" "$SHA" "$(file_sha "$STAGE/sanad")" > "$STAGE/manifest"
[ "$(sed -n 's/^sha256=//p' "$STAGE/manifest")" = "$(file_sha "$STAGE/sanad")" ] || die "The manifest digest does not match the staged Agent."
git -C "$ROOT" worktree remove --force "$STAGE/src"
mv "$STAGE" "$OUT"
echo "Built $OUT"
