#!/bin/bash
#
# Select the newest installed Xcode that meets the centralized minimum in
# sdk-requirement.txt and export DEVELOPER_DIR for later job steps.
#
# The selection is numeric and fail-closed: the runner image's default Xcode is
# never trusted, an Xcode major below MIN_XCODE_MAJOR or an iOS SDK major below
# MIN_IOS_SDK_MAJOR is refused, and a future image carrying Xcode 28+ is selected
# when it meets the same minimum. `XCODE_APPLICATIONS_DIR` exists only so the
# offline fixture test can supply candidate bundles; production uses /Applications.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
requirement_file="$script_dir/sdk-requirement.txt"
applications_dir="${XCODE_APPLICATIONS_DIR:-/Applications}"

test -f "$requirement_file" || {
  echo "::error::Missing Xcode requirement file: $requirement_file" >&2
  exit 1
}

requirement() {
  local key="$1" value
  value="$(sed -n "s/^${key}=//p" "$requirement_file" | tail -n 1)"
  if [ -z "$value" ]; then
    echo "::error::$requirement_file does not declare $key" >&2
    exit 1
  fi
  printf '%s\n' "$value"
}

min_xcode_major="$(requirement MIN_XCODE_MAJOR)"
min_ios_sdk_major="$(requirement MIN_IOS_SDK_MAJOR)"
for value in "$min_xcode_major" "$min_ios_sdk_major"; do
  [[ "$value" =~ ^[0-9]+$ ]] || {
    echo "::error::$requirement_file declares a non-numeric minimum: '$value'" >&2
    exit 1
  }
done

if [ "$(uname -s)" != Darwin ]; then
  echo "::error::The pinned Xcode selection requires a macOS runner, got $(uname -s)." >&2
  exit 1
fi
command -v xcodebuild >/dev/null || {
  echo "::error::xcodebuild is not available on this runner." >&2
  exit 1
}
command -v xcrun >/dev/null || {
  echo "::error::xcrun is not available on this runner." >&2
  exit 1
}

version_gt() {
  local left="$1" right="$2"
  local IFS=.
  local left_parts right_parts i max l r
  read -r -a left_parts <<<"$left"
  read -r -a right_parts <<<"$right"
  max="${#left_parts[@]}"
  if [ "${#right_parts[@]}" -gt "$max" ]; then max="${#right_parts[@]}"; fi
  for ((i = 0; i < max; i++)); do
    l="${left_parts[i]:-0}"
    r="${right_parts[i]:-0}"
    l=$((10#$l))
    r=$((10#$r))
    if [ "$l" -gt "$r" ]; then return 0; fi
    if [ "$l" -lt "$r" ]; then return 1; fi
  done
  return 1
}

best_app=""
best_version=""
best_developer_dir=""
for app in "$applications_dir"/Xcode*.app; do
  [ -d "$app/Contents/Developer" ] || continue
  developer_dir="$app/Contents/Developer"
  first_line="$(DEVELOPER_DIR="$developer_dir" xcodebuild -version 2>/dev/null | head -n 1 || true)"
  [[ "$first_line" =~ ^Xcode[[:space:]]+([0-9]+(\.[0-9]+)*)$ ]] || continue
  version="${BASH_REMATCH[1]}"
  major="${version%%.*}"
  if (( 10#$major < 10#$min_xcode_major )); then continue; fi
  if [ -z "$best_version" ] || version_gt "$version" "$best_version"; then
    best_app="$app"
    best_version="$version"
    best_developer_dir="$developer_dir"
  fi
done

if [ -z "$best_developer_dir" ]; then
  echo "::error::No installed Xcode satisfies MIN_XCODE_MAJOR=$min_xcode_major under $applications_dir; this runner image does not carry the pinned toolchain." >&2
  ls -d "$applications_dir"/Xcode*.app 2>/dev/null || true
  exit 1
fi

export DEVELOPER_DIR="$best_developer_dir"
ios_sdk_version="$(DEVELOPER_DIR="$best_developer_dir" xcrun --sdk iphoneos --show-sdk-version)"
if ! [[ "$ios_sdk_version" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "::error::Selected Xcode $best_version reported malformed iOS SDK version '$ios_sdk_version'." >&2
  exit 1
fi
ios_sdk_major="${ios_sdk_version%%.*}"
if (( 10#$ios_sdk_major < 10#$min_ios_sdk_major )); then
  echo "::error::Selected Xcode $best_version carries iOS SDK '$ios_sdk_version', below MIN_IOS_SDK_MAJOR=$min_ios_sdk_major." >&2
  exit 1
fi

build_version="$(DEVELOPER_DIR="$best_developer_dir" xcodebuild -version | sed -n 's/^Build version //p' | head -n 1)"
{
  echo "DEVELOPER_DIR=$best_developer_dir"
  echo "XCODE_VERSION=$best_version"
  echo "IOS_SDK_VERSION=$ios_sdk_version"
} >> "$GITHUB_ENV"
echo "Selected Xcode $best_version (build ${build_version:-unknown}) from $best_app with iOS SDK $ios_sdk_version"
