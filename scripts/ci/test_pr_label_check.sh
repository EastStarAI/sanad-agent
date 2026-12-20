#!/usr/bin/env bash
# Fixture test for the shared pull-request label lookup.
#
# Exercises `scripts/ci/pr_label_check.sh` against the case fixtures with a fake
# `gh`, then asserts that both workflows that read the `ci-full` opt-in label
# call the shared helper instead of the invalid `/labels` endpoint or a silent
# `|| true`. A labeled pull request must select the full matrix, an unlabeled
# one must not, and an API error must fail visibly.
#
# Usage: scripts/ci/test_pr_label_check.sh
# Exit:  0 every case passed, 1 a case or wiring check failed, 2 harness error.
set -uo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$script_dir/../.." && pwd)"
checker="$script_dir/pr_label_check.sh"
fixtures="$script_dir/fixtures/pr_label_check/cases.json"

for tool in jq gh; do
  if [[ "$tool" == "jq" ]]; then
    command -v "$tool" >/dev/null 2>&1 || {
      echo "pr-label test: jq is required" >&2
      exit 2
    }
  fi
done

temp="$(mktemp -d "${TMPDIR:-/tmp}/sanad-pr-label-test.XXXXXX")" || exit 2
trap 'rm -rf "$temp"' EXIT

if [[ ! -x "$checker" ]]; then
  echo "pr-label test: $checker is not executable" >&2
  exit 2
fi
if [[ ! -r "$fixtures" ]]; then
  echo "pr-label test: missing fixtures at ${fixtures#"$root"/}" >&2
  exit 2
fi

for workflow in ci.yml macos-full-suite.yml; do
  path="$root/.github/workflows/$workflow"
  # shellcheck disable=SC2016  # the literal workflow call is the pattern
  if ! grep -Fq 'scripts/ci/pr_label_check.sh "$PR_NUMBER" ci-full' "$path"; then
    echo "pr-label test: $workflow does not call the shared label check" >&2
    exit 1
  fi
  # shellcheck disable=SC2016  # the literal invalid endpoint is the pattern
  if grep -Fq 'pulls/$PR_NUMBER/labels' "$path"; then
    echo "pr-label test: $workflow still reads the invalid /labels endpoint" >&2
    exit 1
  fi
done

# Fake `gh` answers `api repos/<owner>/<repo>/pulls/<number> --jq <filter>`
# from the active case fixture. Only the pull-request endpoint is routed.
mkdir -p "$temp/bin"
cat >"$temp/bin/gh" <<'FAKE_GH'
#!/usr/bin/env bash
set -uo pipefail
url=""
jq_filter=""
while (( $# > 0 )); do
  case "$1" in
    api) shift ;;
    --jq) jq_filter="${2:-}"; shift 2 ;;
    --jq=*) jq_filter="${1#--jq=}"; shift ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
if [[ -z "${SANAD_LABEL_FIXTURE:-}" || -z "$url" ]]; then
  echo "fake gh: fixture or url is missing" >&2
  exit 2
fi
route="$(jq -c --arg u "$url" '[.routes[] | select(.match as $m | $u | test($m))] | first // empty' \
  "$SANAD_LABEL_FIXTURE")"
if [[ -z "$route" ]]; then
  echo "fake gh: no fixture route for '$url'" >&2
  exit 1
fi
if [[ "$(jq -r '.error // false' <<<"$route")" == "true" ]]; then
  echo "gh: Not Found (HTTP 404)" >&2
  exit 1
fi
body="$(jq -c '.body' <<<"$route")"
if [[ -n "$jq_filter" ]]; then
  jq -r "$jq_filter" <<<"$body"
else
  jq -c . <<<"$body"
fi
FAKE_GH
chmod +x "$temp/bin/gh"

total_cases="$(jq '.cases | length' "$fixtures")"
if (( total_cases == 0 )); then
  echo "pr-label test: no cases in fixtures" >&2
  exit 2
fi

passed=0
failed=0
for (( i = 0; i < total_cases; i++ )); do
  case_file="$temp/case.json"
  jq -c ".cases[$i]" "$fixtures" >"$case_file"

  name="$(jq -r '.name' "$case_file")"
  number="$(jq -r '.number' "$case_file")"
  label="$(jq -r '.label' "$case_file")"
  expected_status="$(jq -r '.expect.status' "$case_file")"

  status=0
  stderr="$(
    PATH="$temp/bin:$PATH" \
      SANAD_LABEL_FIXTURE="$case_file" \
      GITHUB_REPOSITORY="EastStarAI/sanad-agent" \
      "$checker" "$number" "$label" 2>&1 >/dev/null
  )" || status=$?

  reason=""
  if [[ "$status" != "$expected_status" ]]; then
    reason="exit $status, expected $expected_status"
  else
    while IFS= read -r needle; do
      [[ -z "$needle" ]] && continue
      if [[ "$stderr" != *"$needle"* ]]; then
        reason="stderr is missing '$needle'"
        break
      fi
    done < <(jq -r '.expect.stderr_contains // [] | .[]' "$case_file")
  fi

  if [[ -z "$reason" ]]; then
    passed=$((passed + 1))
    echo "ok    $name — $(jq -r '.description' "$case_file")"
  else
    failed=$((failed + 1))
    echo "FAIL  $name — $reason"
    if [[ -n "$stderr" ]]; then
      while IFS= read -r line; do
        printf '        %s\n' "$line"
      done <<<"$stderr"
    fi
  fi
done

total=$((passed + failed))
if (( failed > 0 )); then
  echo "pr-label check: $passed/$total cases passed" >&2
  exit 1
fi
echo "pr-label check: $passed/$total cases passed"
