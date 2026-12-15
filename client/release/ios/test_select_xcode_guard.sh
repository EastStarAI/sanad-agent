#!/bin/bash
#
# Offline guards for select_xcode.sh.
#
# Stub xcodebuild/xcrun/uname fixtures prove that the selector chooses the
# highest installed Xcode meeting the numeric minimum (including a future
# Xcode 28.0) and fails closed when no installed Xcode meets it or the selected
# iOS SDK is below the minimum. Runs on Linux CI with no Xcode, network, or
# credentials.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
selector="$script_dir/select_xcode.sh"
test -f "$selector" || { echo "Missing $selector" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/bin" "$work/apps"
cat > "$work/bin/uname" <<'STUB'
#!/bin/bash
if [ "${1:-}" = "-s" ]; then
  echo Darwin
  exit 0
fi
exec /usr/bin/uname "$@"
STUB
cat > "$work/bin/xcodebuild" <<'STUB'
#!/bin/bash
if [ "${1:-}" = "-version" ]; then
  case "${DEVELOPER_DIR:-}" in
    *Xcode_26.5.app*) printf 'Xcode 26.5\nBuild version 26F1\n' ;;
    *Xcode_27.1.app*) printf 'Xcode 27.1\nBuild version 27A9275\n' ;;
    *Xcode_27.2.app*) printf 'Xcode 27.2\nBuild version 27B52\n' ;;
    *Xcode_28.0.app*) printf 'Xcode 28.0\nBuild version 28A1\n' ;;
    *Xcode_29.0.app*) printf 'Xcode 29.0\nBuild version 29A1\n' ;;
    *) exit 1 ;;
  esac
fi
STUB
cat > "$work/bin/xcrun" <<'STUB'
#!/bin/bash
if [ "${1:-}" = "--sdk" ] && [ "${3:-}" = "--show-sdk-version" ]; then
  case "${DEVELOPER_DIR:-}" in
    *Xcode_26.5.app*) echo 26.5 ;;
    *Xcode_27.1.app*) echo 27.1 ;;
    *Xcode_27.2.app*) echo 27.2 ;;
    *Xcode_28.0.app*) echo 28.0 ;;
    *Xcode_29.0.app*) echo 26.5 ;;
    *) exit 1 ;;
  esac
fi
STUB
chmod +x "$work/bin/uname" "$work/bin/xcodebuild" "$work/bin/xcrun"

install_app() {
  local version="$1"
  mkdir -p "$work/apps/Xcode_${version}.app/Contents/Developer"
}

run_selector() {
  local apps="$1" env_file="$2" output status=0
  output="$(
    PATH="$work/bin:$PATH" \
      XCODE_APPLICATIONS_DIR="$apps" \
      GITHUB_ENV="$env_file" \
      bash "$selector" 2>&1
  )" || status=$?
  printf '%s\n' "$output"
  return "$status"
}

expect_refusal() {
  local label="$1" apps="$2"; shift 2
  local output status=0 expected
  output="$(run_selector "$apps" "$work/refused.env")" || status=$?
  if [ "$status" -eq 0 ]; then
    echo "::error::$label: the selector accepted an invalid toolchain: $output" >&2
    exit 1
  fi
  for expected in "$@"; do
    if ! grep -Fq -- "$expected" <<<"$output"; then
      echo "::error::$label: expected '$expected', but the selector said: $output" >&2
      exit 1
    fi
  done
}

expect_selection() {
  local label="$1" apps="$2" expected_version="$3" expected_app="$4" expected_sdk="$5"
  local output env_file="$work/selected.env" status=0
  : > "$env_file"
  output="$(run_selector "$apps" "$env_file")" || status=$?
  if [ "$status" -ne 0 ]; then
    echo "::error::$label: expected the selector to succeed, but it failed: $output" >&2
    exit 1
  fi
  if ! grep -Fq "Selected Xcode $expected_version" <<<"$output"; then
    echo "::error::$label: expected Xcode $expected_version, got: $output" >&2
    exit 1
  fi
  if ! grep -Fq "with iOS SDK $expected_sdk" <<<"$output"; then
    echo "::error::$label: expected iOS SDK $expected_sdk, got: $output" >&2
    exit 1
  fi
  for line in \
    "DEVELOPER_DIR=$expected_app/Contents/Developer" \
    "XCODE_VERSION=$expected_version" \
    "IOS_SDK_VERSION=$expected_sdk"; do
    if ! grep -Fxq -- "$line" "$env_file"; then
      echo "::error::$label: missing GITHUB_ENV line '$line'; got: $(cat "$env_file")" >&2
      exit 1
    fi
  done
}

# 1. No installed Xcode meets the minimum: fail closed rather than inheriting
#    a default image toolchain.
mkdir -p "$work/apps-only-old"
install_app "26.5"
mv "$work/apps/Xcode_26.5.app" "$work/apps-only-old/"
expect_refusal "only Xcode 26.5 installed" "$work/apps-only-old" \
  "No installed Xcode satisfies MIN_XCODE_MAJOR=27"

# 2. Highest installed Xcode meeting the minimum wins: 27.2 over default 27.1.
install_app "27.1"
install_app "27.2"
expect_selection "27.1 and 27.2 installed" "$work/apps" \
  "27.2" "$work/apps/Xcode_27.2.app" "27.2"

# 3. A future Xcode 28.0 is selected when it satisfies the numeric minimum.
install_app "28.0"
expect_selection "27.x and 28.0 installed" "$work/apps" \
  "28.0" "$work/apps/Xcode_28.0.app" "28.0"

# 4. Highest Xcode whose iOS SDK is below the minimum fails closed.
mkdir -p "$work/apps-old-sdk"
install_app "29.0"
mv "$work/apps/Xcode_29.0.app" "$work/apps-old-sdk/"
expect_refusal "Xcode 29.0 with iOS 26.5 SDK" "$work/apps-old-sdk" \
  "carries iOS SDK '26.5', below MIN_IOS_SDK_MAJOR=27"

echo "select-xcode guard tests passed"
