#!/bin/bash
#
# Offline guards for the App Store SDK assertion in ios_sdk_assertion.sh.
#
# The fixtures are Info.plist shapes, including the build-28 negative proof:
# iOS 26.5 SDK / DTXcode below 2700 must be refused with the ::error:: message.
# The test uses only python3 plistlib, so the release-security CI lane can run it
# on Linux with no Xcode, network, or credentials.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
helper="$script_dir/ios_sdk_assertion.sh"
test -f "$helper" || { echo "Missing $helper" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

make_app() {
  local name="$1" dtxcode="$2" dtsdk="$3" minos="${4:-15.0}"
  local app="$work/$name.app"
  mkdir -p "$app"
  python3 - "$app/Info.plist" "$dtxcode" "$dtsdk" "$minos" <<'PY'
import plistlib
import sys

path, dtxcode, dtsdk, minos = sys.argv[1:5]
info = {
    "CFBundleIdentifier": "com.eaststarai.sanad",
    "CFBundleShortVersionString": "1.0.28",
    "CFBundleVersion": "28",
    "MinimumOSVersion": minos,
}
if dtxcode != "-":
    info["DTXcode"] = dtxcode
if dtsdk != "-":
    info["DTSDKName"] = dtsdk
with open(path, "wb") as handle:
    plistlib.dump(info, handle)
PY
  printf '%s\n' "$app"
}

run_guard() {
  local output status=0
  output="$(
    bash -c 'set -euo pipefail; source "$1"; verify_ios_sdk "$2"' \
      _ "$helper" "$1" 2>&1
  )" || status=$?
  printf '%s\n' "$output"
  return "$status"
}

expect_accept() {
  local label="$1" app="$2" output status=0
  output="$(run_guard "$app")" || status=$?
  if [ "$status" -ne 0 ]; then
    echo "::error::$label: the SDK guard accepted should pass, but failed: $output" >&2
    exit 1
  fi
  if ! grep -Fq 'Verified iOS SDK:' <<<"$output"; then
    echo "::error::$label: expected the verification summary, got: $output" >&2
    exit 1
  fi
}

expect_refusal() {
  local label="$1" app="$2"; shift 2
  local output status=0 expected
  output="$(run_guard "$app")" || status=$?
  if [ "$status" -eq 0 ]; then
    echo "::error::$label: the SDK guard accepted an invalid build" >&2
    exit 1
  fi
  for expected in "$@"; do
    if ! grep -Fq -- "$expected" <<<"$output"; then
      echo "::error::$label: expected '$expected', but the guard said: $output" >&2
      exit 1
    fi
  done
}

# 1. Pin Xcode 27 / iOS 27 SDK fixtures with the unchanged deployment target.
expect_accept "Xcode 27.0 with iOS 27.0 SDK" \
  "$(make_app "xcode-27.0" "2700" "iphoneos27.0")"
expect_accept "Xcode 27.2 with iOS 27.2 SDK" \
  "$(make_app "xcode-27.2" "2720" "iphoneos27.2")"

# 2. Negative proof: the build-28 delivery shape (iOS 26.5 SDK, DTXcode below
#    2700, MinimumOSVersion 15.0) is refused on both fields before upload.
expect_refusal "build-28 iOS 26.5 SDK shape" \
  "$(make_app "build-28" "2650" "iphoneos26.5")" \
  "DTXcode 2650 is below required 2700" \
  "DTSDKName 'iphoneos26.5' does not start with required 'iphoneos27'"

# 3. Each SDK field is enforced independently.
expect_refusal "new SDK with old DTXcode" \
  "$(make_app "old-dtxcode" "2650" "iphoneos27.0")" \
  "DTXcode 2650 is below required 2700"
expect_refusal "new DTXcode with old SDK" \
  "$(make_app "old-sdk" "2700" "iphoneos26.5")" \
  "DTSDKName 'iphoneos26.5' does not start with required 'iphoneos27'"

# 4. Missing or malformed fields fail closed, including a prefix lookalike.
expect_refusal "missing SDK keys" \
  "$(make_app "missing" "-" "-")" \
  "DTXcode is missing" \
  "DTSDKName is missing"
expect_refusal "non-numeric DTXcode" \
  "$(make_app "bad-dtxcode" "27x0" "iphoneos27.0")" \
  "DTXcode '27x0' is not an integer"
expect_refusal "SDK prefix lookalike" \
  "$(make_app "lookalike" "2700" "iphoneos270.0")" \
  "DTSDKName 'iphoneos270.0' does not start with required 'iphoneos27'"

echo "iOS SDK guard tests passed"
