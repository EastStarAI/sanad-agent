#!/usr/bin/env bash
# Fixture test for the macOS release gate in `release.yml`.
#
# Extracts the real `Require a green macOS full suite on this commit` step and
# runs it against the case fixtures with a fake `gh`. The tag path must verify
# the current run's actual macOS test jobs, and the dispatch path must reject a
# successful run that only ran the gate. Rerun fixtures check when a newer
# expansion supersedes a matrix placeholder. Also checks the reusable workflow
# wiring that sequences a tag release behind the suite.
#
# Usage: scripts/ci/test_release_macos_gate.sh
# Exit:  0 every case passed, 1 a case or wiring check failed, 2 harness error.
set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$script_dir/../.." && pwd)"
release_workflow="$root/.github/workflows/release.yml"
macos_workflow="$root/.github/workflows/macos-full-suite.yml"
fixtures="$script_dir/fixtures/release_macos_gate/cases.json"
step_name="Require a green macOS full suite on this commit"

for tool in jq ruby; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "release macOS gate test: $tool is required" >&2
    exit 2
  }
done

temp="$(mktemp -d "${TMPDIR:-/tmp}/sanad-release-macos.XXXXXX")" || exit 2
trap 'rm -rf "$temp"' EXIT

if [[ ! -r "$fixtures" ]]; then
  echo "release macOS gate test: missing fixtures at ${fixtures#"$root"/}" >&2
  exit 2
fi

# Structural wiring: the tag release calls the macOS workflow and validate
# waits for it; the called workflow forces its suite to execute.
ruby - "$release_workflow" "$macos_workflow" "$step_name" "$temp/gate.sh" <<'RUBY' || exit 2
require 'yaml'

release_path, macos_path, step_name, output_path = ARGV
release = YAML.safe_load(File.read(release_path), aliases: true)
macos = YAML.safe_load(File.read(macos_path), aliases: true)
jobs = release.fetch('jobs')
preflight = jobs.fetch('preflight')
call = jobs.fetch('macos-full-suite')
validate = jobs.fetch('validate')
problems = []
problems << 'release.yml does not call macos-full-suite.yml' unless call['uses'] == './.github/workflows/macos-full-suite.yml'
problems << 'macos-full-suite call is not tag-only' unless call['if'].to_s.include?("github.ref_type == 'tag'")
call_needs = Array(call['needs'])
problems << 'macos-full-suite does not wait for the cheap preflight' unless call_needs.include?('preflight')
needs = Array(validate['needs'])
problems << 'validate does not wait for preflight' unless needs.include?('preflight')
problems << 'validate does not wait for macos-full-suite' unless needs.include?('macos-full-suite')
problems << 'validate condition does not accept a skipped macOS call for dispatch' unless validate['if'].to_s.include?("needs.macos-full-suite.result == 'skipped'")
problems << 'validate condition does not require a successful macOS call on a tag' unless validate['if'].to_s.include?("needs.macos-full-suite.result == 'success'")
preflight_steps = Array(preflight['steps'])
contract = preflight_steps.find { |entry| entry['id'] == 'contract' }
problems << 'preflight is missing the release contract check' unless contract && contract['run']
problems << 'preflight is missing the existing immutable/Draft release rejection' unless preflight_steps.any? { |entry| entry['name'].to_s.start_with?('Refuse an existing immutable') }
validate_steps = Array(validate['steps'])
problems << 'release contract check moved back out of preflight' if validate_steps.any? { |entry| entry['id'] == 'contract' }
on_key = macos.key?('on') ? 'on' : true
triggers = macos[on_key]
problems << 'macos-full-suite.yml has no workflow_call trigger' unless triggers.is_a?(Hash) && triggers.key?('workflow_call')
step = Array(validate['steps']).find { |entry| entry['name'] == step_name }
problems << "release.yml is missing the '#{step_name}' step" unless step && step['run']
unless problems.empty?
  problems.each { |problem| warn "release macOS gate test: #{problem}" }
  exit 2
end
File.write(output_path, step['run'])
RUBY

gate_script="$temp/gate.sh"
[[ -s "$gate_script" ]] || {
  echo "release macOS gate test: extracted gate script is empty" >&2
  exit 2
}

# Fake `gh` answers URLs from the active case fixture.
mkdir -p "$temp/bin"
cat >"$temp/bin/gh" <<'FAKE_GH'
#!/usr/bin/env bash
set -uo pipefail
url=""
jq_filter=""
paginate=false
while (( $# > 0 )); do
  case "$1" in
    api) shift ;;
    --paginate) paginate=true; shift ;;
    --jq) jq_filter="${2:-}"; shift 2 ;;
    --jq=*) jq_filter="${1#--jq=}"; shift ;;
    --method | --header | -H | --hostname) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
if [[ -z "${SANAD_GATE_FIXTURE:-}" || -z "$url" ]]; then
  echo "fake gh: fixture or url is missing" >&2
  exit 2
fi
route="$(jq -c --arg u "$url" '[.routes[] | select(.match as $m | $u | test($m))] | first // empty' \
  "$SANAD_GATE_FIXTURE")"
if [[ -z "$route" ]]; then
  echo "fake gh: no fixture route for '$url'" >&2
  exit 1
fi
if [[ "$(jq -r '.error // false' <<<"$route")" == "true" ]]; then
  echo "gh: Not Found (HTTP 404)" >&2
  exit 1
fi
# A route carries one `body` or several `pages`. Like the real CLI,
# `--paginate` walks every page and applies `--jq` to each page separately.
page_count="$(jq '.pages // [.body] | length' <<<"$route")"
for (( p = 0; p < page_count; p++ )); do
  [[ "$paginate" == true || $p -eq 0 ]] || break
  if [[ "$p" == "$(jq -r '.error_at_page // empty' <<<"$route")" ]]; then
    echo "gh: Not Found (HTTP 404)" >&2
    exit 1
  fi
  body="$(jq -c "(.pages // [.body])[$p]" <<<"$route")" || exit 1
  if [[ -n "$jq_filter" ]]; then
    jq -r "$jq_filter" <<<"$body" || exit 1
  else
    jq -c . <<<"$body" || exit 1
  fi
done
FAKE_GH
chmod +x "$temp/bin/gh"

total_cases="$(jq '.cases | length' "$fixtures")"
if (( total_cases == 0 )); then
  echo "release macOS gate test: no cases in fixtures" >&2
  exit 2
fi

passed=0
failed=0
for (( i = 0; i < total_cases; i++ )); do
  case_file="$temp/case.json"
  jq -c ".cases[$i]" "$fixtures" >"$case_file"

  name="$(jq -r '.name' "$case_file")"
  event_name="$(jq -r '.event' "$case_file")"
  run_id="$(jq -r '.run_id' "$case_file")"
  head_sha="$(jq -r '.head_sha' "$case_file")"
  suite_result="$(jq -r '.macos_suite_result' "$case_file")"
  validation_only="$(jq -r '.validation_only' "$case_file")"
  expected_status="$(jq -r '.expect.status' "$case_file")"

  mkdir -p "$temp/runner"
  status=0
  output="$(
    PATH="$temp/bin:$PATH" \
      SANAD_GATE_FIXTURE="$case_file" \
      GH_TOKEN="test-token" \
      GITHUB_REPOSITORY="EastStarAI/sanad-agent" \
      HEAD_SHA="$head_sha" \
      EVENT_NAME="$event_name" \
      RUN_ID="$run_id" \
      MACOS_SUITE_RESULT="$suite_result" \
      VALIDATION_ONLY="$validation_only" \
      RUNNER_TEMP="$temp/runner" \
      bash "$gate_script" 2>&1
  )" || status=$?

  reason=""
  if [[ "$status" != "$expected_status" ]]; then
    reason="exit $status, expected $expected_status"
  else
    while IFS= read -r needle; do
      [[ -z "$needle" ]] && continue
      if [[ "$output" != *"$needle"* ]]; then
        reason="output is missing '$needle'"
        break
      fi
    done < <(jq -r '.expect.stdout_contains // [] | .[]' "$case_file")
    if [[ -z "$reason" ]]; then
      while IFS= read -r needle; do
        [[ -z "$needle" ]] && continue
        if [[ "$output" != *"$needle"* ]]; then
          reason="output is missing '$needle'"
          break
        fi
      done < <(jq -r '.expect.stderr_contains // [] | .[]' "$case_file")
    fi
  fi

  if [[ -z "$reason" ]]; then
    passed=$((passed + 1))
    echo "ok    $name — $(jq -r '.description' "$case_file")"
  else
    failed=$((failed + 1))
    echo "FAIL  $name — $reason"
    if [[ -n "$output" ]]; then
      while IFS= read -r line; do
        printf '        %s\n' "$line"
      done <<<"$output"
    fi
  fi
done

total=$((passed + failed))
if (( failed > 0 )); then
  echo "release macOS gate: $passed/$total cases passed" >&2
  exit 1
fi
echo "release macOS gate: $passed/$total cases passed"
