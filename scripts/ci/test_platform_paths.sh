#!/usr/bin/env bash
# Fixture test for the shared platform-path definition.
#
# `classify` reads `scripts/ci/platform_paths.txt`; the macOS workflow mirrors
# the same groups in its `on.push.paths` filter because trigger filters cannot
# read a repository file. This test runs representative platform and
# non-platform paths through both definitions, so adding a release build input
# to only one of them fails here.
#
# Usage: scripts/ci/test_platform_paths.sh
# Exit:  0 every case passed, 1 a case or wiring check failed, 2 harness error.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$script_dir/../.." && pwd)"
patterns_file="$script_dir/platform_paths.txt"
ci_workflow="$root/.github/workflows/ci.yml"
macos_workflow="$root/.github/workflows/macos-full-suite.yml"

[[ -r "$patterns_file" ]] || {
  echo "platform-path test: missing ${patterns_file#"$root"/}" >&2
  exit 2
}
for tool in ruby; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "platform-path test: $tool is required" >&2
    exit 2
  }
done

if ! grep -Fq 'scripts/ci/platform_paths.txt' "$ci_workflow"; then
  echo "platform-path test: ci.yml does not read the shared platform path file" >&2
  exit 1
fi

platform_patterns=()
while IFS= read -r pattern; do
  [[ -z "$pattern" || "$pattern" == '#'* ]] && continue
  platform_patterns+=("$pattern")
done <"$patterns_file"
[[ ${#platform_patterns[@]} -gt 0 ]] || {
  echo "platform-path test: platform_paths.txt is empty" >&2
  exit 1
}

matches_canonical() {
  local path="$1" pattern
  for pattern in "${platform_patterns[@]}"; do
    # shellcheck disable=SC2254
    case "$path" in $pattern) return 0 ;; esac
  done
  return 1
}

platform_cases=(
  client/third_party/interactive_keyboard_dismiss/android/src/main/AndroidManifest.xml
  client/third_party/interactive_keyboard_dismiss/ios/interactive_keyboard_dismiss.podspec
  client/config/prod.json
  agent/tool/pubspec_overrides.no_sherpa.yaml
  agent/tool/pubspec_overrides.yaml
  agent/tool/release_tool.dart
  agent/tool/release_preparation.dart
  .github/release/macos_agent.entitlements
  .github/workflows/ci.yml
  scripts/ci/list_test_shard.sh
  scripts/ci/dart_sdk_version.txt
  client/android/app/build.gradle.kts
  client/macos/Runner.xcodeproj/project.pbxproj
  agent/native/whispercpp/src/whisper.cpp
  release/release-contract.json
  scripts/install.sh
)
non_platform_cases=(
  agent/lib/features/chat/chat_service.dart
  docs/operations/continuous_integration.md
  client/lib/src/app.dart
  scripts/community/validate_governance.rb
)

failed=0
for path in "${platform_cases[@]}"; do
  if ! matches_canonical "$path"; then
    echo "FAIL  platform_paths.txt does not match platform path $path"
    failed=$((failed + 1))
  fi
done
for path in "${non_platform_cases[@]}"; do
  if matches_canonical "$path"; then
    echo "FAIL  platform_paths.txt matches non-platform path $path"
    failed=$((failed + 1))
  fi
done

# Check the macOS trigger filter with the same representative paths. GitHub's
# path filters use `**` for any depth; convert each glob to a regex anchored at
# both ends.
if ! ruby - "$macos_workflow" "${platform_cases[@]}" "$" "${non_platform_cases[@]}" <<'RUBY'
require 'yaml'

workflow_path = ARGV.shift
separator = ARGV.index('$')
abort 'platform-path test: missing fixture separator' unless separator
platform_cases = ARGV[0...separator]
non_platform_cases = ARGV[(separator + 1)..]

document = YAML.safe_load(File.read(workflow_path), aliases: true)
on_key = document.key?('on') ? 'on' : true
push = document.fetch(on_key).fetch('push')
paths = push.fetch('paths')
abort 'platform-path test: macos push.paths is empty' unless paths.is_a?(Array) && !paths.empty?

def glob_regex(glob)
  escaped = Regexp.escape(glob)
  escaped = escaped.gsub('\*\*/', '(?:.*/)?')
  escaped = escaped.gsub('\*\*', '.*')
  escaped = escaped.gsub('\*', '[^/]*')
  Regexp.new("\\A#{escaped}\\z")
end

regexes = paths.map { |glob| glob_regex(glob) }
matches = ->(path) { regexes.any? { |regex| regex.match?(path) } }

failures = []
platform_cases.each do |path|
  failures << "macos push.paths does not match platform path #{path}" unless matches.call(path)
end
non_platform_cases.each do |path|
  failures << "macos push.paths matches non-platform path #{path}" if matches.call(path)
end
failures.each { |message| puts "FAIL  #{message}" }
exit(failures.empty? ? 0 : 1)
RUBY
then
  failed=$((failed + 1))
fi

if (( failed > 0 )); then
  echo "platform paths: $failed check(s) failed" >&2
  exit 1
fi
echo "platform paths: ${#platform_cases[@]} platform and ${#non_platform_cases[@]} non-platform paths matched by both definitions"
