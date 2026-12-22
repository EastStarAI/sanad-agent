#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home" TMPDIR="$T/build tmp" PATH="$T/stubs:$PATH"
export SANAD_SIGNING_IDENTITY='Developer ID Application: NanoSoft LY LLC (UC2824B99G)'
R="$T/repo"; B="$HOME/.sanad/local-build"
mkdir -p "$TMPDIR" "$T/stubs" "$R"/{scripts/local_primary,agent,client/release/macos} "$B/.publish"
cp "$HERE/build_macos.sh" "$R/scripts/local_primary/"
printf 'version: 1.2.3+4\n' > "$R/agent/pubspec.yaml"
printf 'version: 4.5.6+7\n' > "$R/client/pubspec.yaml"
# shellcheck disable=SC2016 # variables belong to the stubs
{
  printf '#!/bin/bash\n[[ $PWD == "$TMPDIR/"* ]] || exit 1\nif [ "$2" = compile ]; then { echo "#!/bin/bash"; echo "echo Version: ${4#*=}"; echo "echo Commit: ${5#*=}"; } > "${@: -1}"; chmod +x "${@: -1}"; fi\n' > "$T/stubs/fvm"
  printf '#!/bin/bash\ncase "$*" in *--verify*"$BAD") exit 1 ;; *-dv*) echo TeamIdentifier=UC2824B99G ;; esac\n' > "$T/stubs/codesign"
  printf '#!/bin/bash\nset -eu\n[[ $PWD == "$TMPDIR/"* && -z ${SANAD_SKIP_BUILD+x}${SANAD_ENV_CONFIG+x} ]]\napp=build/macos/Build/Products/Release/Sanad.app/Contents\nmkdir -p "$app"\n/usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string 4.5.6" -c "Add :SUEnableAutomaticChecks bool true" -c "Add :SUAutomaticallyUpdate bool true" -c "Add :SUAllowsAutomaticUpdates bool true" "$app/Info.plist"\n' > "$R/client/release/macos/build_macos_dmg.sh"
}
chmod +x "$T/stubs/"* "$R/client/release/macos/build_macos_dmg.sh"
git -C "$R" init -q; git -C "$R" add .; git -C "$R" -c user.name=Stub -c user.email=stub@example.invalid commit -qm fixture
SHA="$(git -C "$R" rev-parse HEAD)"; OUT="$B/$SHA"
git -C "$R" worktree add -qd "$T/unrelated" "$SHA"; rm -rf "$T/unrelated"
BEFORE="$(git -C "$R" worktree list --porcelain)"
fail() { echo "FAIL: $*" >&2; cat "$T/log" >&2; exit 1; }
reject() { if "$R/scripts/local_primary/build_macos.sh" --commit "$1" >"$T/log" 2>&1; then fail "accepted $1"; fi; grep -q "$2" "$T/log" || fail "$2"; }
export BAD=/sanad SANAD_SKIP_BUILD=1 SANAD_ENV_CONFIG=wrong.json
reject main 'full 40-character SHA'
reject "$SHA" 'Another build'
[ -d "$B/.publish" ] || fail 'removed a lock owned by another publisher'
rmdir "$B/.publish"
for BAD in /sanad /Sanad.app; do
  reject "$SHA" "bad signature: $BAD"
  [ ! -e "$OUT" ] && [ ! -e "$B/.publish" ] && [ -z "$(find "$TMPDIR" "$B" -mindepth 1 -print -quit)" ] || fail 'left output, lock or staging'
  [ "$(git -C "$R" worktree list --porcelain)" = "$BEFORE" ] || fail 'worktree leak or unrelated prune'
done
BAD=none "$R/scripts/local_primary/build_macos.sh" --commit "$SHA" >"$T/log" 2>&1 || fail 'valid build failed'
MANIFEST="$(cat "$OUT/manifest")"; DIGEST="$(shasum -a 256 "$OUT/sanad" | cut -d' ' -f1)"
[ "$MANIFEST" = "$(printf 'version=1.2.3\ncommit=%s\nsha256=%s\nclient_version=4.5.6' "$SHA" "$DIGEST")" ] || fail 'wrong manifest'
reject "$SHA" 'already exists'
[ "$(cat "$OUT/manifest")" = "$MANIFEST" ] && [ -d "$OUT/Sanad.app" ] || fail 'changed existing build'
echo 'OK: ref, lock, Agent and Client failures, worktree cleanup, immutable output'
