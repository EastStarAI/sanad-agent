#!/usr/bin/env bash
# Fixture test for the per-platform native compile lane selector.
#
# `classify` in `.github/workflows/ci.yml` decides which native compile lane a
# changed path selects through `select_client_compile_lane`. That decision is
# the only trigger for the three compile lanes, so it is exercised here against
# the real function extracted from the workflow: each platform tree, including
# a local plugin under `client/third_party/*/<platform>/`, the Client dependency
# manifests, and the Windows and Linux trees that no compile lane covers.
#
# Usage: scripts/ci/test_compile_lane_paths.sh
# Exit:  0 every case passed, 1 a case failed, 2 the workflow shape changed.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$script_dir/../.." && pwd)"
workflow="$root/.github/workflows/ci.yml"

if [[ ! -r "$workflow" ]]; then
  echo "compile lane test: missing ${workflow#"$root"/}" >&2
  exit 2
fi

start="$(grep -n '^          select_client_compile_lane() {$' "$workflow" | head -1 | cut -d: -f1)"
if [[ -z "$start" ]]; then
  echo "compile lane test: select_client_compile_lane() is missing from .github/workflows/ci.yml" >&2
  exit 2
fi
end="$(awk -v s="$start" 'NR > s && $0 == "          }" { print NR; exit }' "$workflow")"
if [[ -z "$end" ]] || (( end <= start )); then
  echo "compile lane test: select_client_compile_lane() has an unexpected shape." >&2
  exit 2
fi

temp="$(mktemp "${TMPDIR:-/tmp}/compile-lane.XXXXXX")"
trap 'rm -f "$temp"' EXIT
sed -n "${start},${end}p" "$workflow" | sed 's/^          //' >"$temp"
# shellcheck disable=SC1090  # the extracted function is the code under test
source "$temp"

failed=0
run_case() {
  local path="$1" want_ios="$2" want_macos="$3" want_android="$4"
  client_ios=false; client_macos=false; client_android=false
  select_client_compile_lane "$path"
  if [[ "$client_ios" != "$want_ios" || "$client_macos" != "$want_macos" || "$client_android" != "$want_android" ]]; then
    echo "FAIL $path: ios=$client_ios macos=$client_macos android=$client_android (want $want_ios/$want_macos/$want_android)" >&2
    failed=1
  fi
}

run_case client/ios/Runner/AppDelegate.swift true false false
run_case client/macos/Runner/AppDelegate.swift false true false
run_case client/android/app/build.gradle false false true
run_case client/third_party/interactive_keyboard_dismiss/ios/interactive_keyboard_dismiss/Sources/interactive_keyboard_dismiss/InteractiveKeyboardDismissPlugin.swift true false false
run_case client/third_party/interactive_keyboard_dismiss/android/src/main/kotlin/com/manishpanday/interactive_keyboard_dismiss/InteractiveKeyboardDismissPlugin.kt false false true
run_case client/third_party/some_plugin/macos/Runner/SomePlugin.swift false true false
run_case client/pubspec.yaml true true true
run_case client/pubspec.lock true true true
run_case client/lib/src/app.dart false false false
run_case client/linux/runner/my_application.cc false false false
run_case client/windows/runner/flutter_window.cpp false false false

if (( failed )); then
  exit 1
fi
echo "compile lane paths: 11 cases passed"
