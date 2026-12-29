#!/usr/bin/env bash
# Shared rule for the complete macOS full-suite proof in `release.yml`.
#
# Accepts an external `macOS full suite` run on the exact commit only when the
# run concluded `success` and its actual macOS test jobs passed: both test
# families are present and every macOS job's last attempt is green, with the
# matrix-placeholder rule included. Used by the preflight decision step (tag
# releases skip the reusable suite only on proof) and by `validate` (which
# re-verifies the external proof for a publishing dispatch and for a tag whose
# suite job was skipped).
#
# Usage: scripts/ci/check_macos_suite_proof.sh <head_sha> | --run-id <run_id>
# --run-id checks only jobs; validate already requires the same-run suite job
# to have succeeded, but the enclosing release run is still in progress.
# External lookup: 0 proof found, 1 no qualifying run, 2 unreadable run list.
# --run-id: 0 qualifying jobs, nonzero otherwise.
set -uo pipefail

# Require the actual macOS test jobs, not only the workflow conclusion:
# both test families must contain at least one successful job and no
# skipped/failed job. A gate-only run has neither test family.
run_has_macos_jobs() {
  local run_id="$1" pages jobs_err
  jobs_err="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/macos-jobs.err"
  if ! pages="$(gh api --paginate \
    "repos/$GITHUB_REPOSITORY/actions/runs/$run_id/jobs?filter=all&per_page=100" \
    2>"$jobs_err")"; then
    cat "$jobs_err" >&2 || true
    return 1
  fi
  # Slurp all pages before selecting attempts; gh --jq runs per page.
  # Keep names in JSON and compare decimal IDs by length then digits
  # so delimiter characters and floating-point rounding cannot change the winner.
  jq -es '
    def positive_integer: type == "number" and (tostring | test("^[1-9][0-9]*$"));
    def job_name: .name | split(" / ") | last;
    # Escape the opener so Actions cannot interpolate it.
    def placeholder($family):
      "\\$\\{\\{ matrix\\.[A-Za-z_][A-Za-z0-9_-]* \\}\\}" as $expr
      | job_name | ltrimstr($family)
      | test("\\A" + $expr + "( " + $expr + "/[0-9]+)?\\)\\z");
    def green($family):
      map(select(job_name | startswith($family))) as $jobs
      | $jobs
      | map(select(. as $job | (
          .conclusion != "success" and placeholder($family) and
          any($jobs[]; (placeholder($family) | not) and .run_attempt > $job.run_attempt)
        ) | not))
      | length > 0 and all(.[]; .conclusion == "success");
    . as $pages
    | if all(.[]; (.jobs | type == "array")) then [.[].jobs[]]
      else error("Unreadable macOS job page") end
    | length as $count
    | if all($pages[]; .total_count == $count) and all(.[];
        (.name | type == "string" and length > 0) and
        (.run_attempt | positive_integer) and (.id | positive_integer))
      then . else error("Incomplete macOS job list") end
    | if (unique_by(.id | tostring) | length) == $count then .
      else error("Duplicate macOS job ID") end
    | group_by(.name)
    | map(max_by([.run_attempt, (.id | tostring | [length, .])]))
    | green("Test agent macOS (") and green("Test CWD-sensitive suites macOS (")
  ' >/dev/null <<< "$pages"
}

if [[ $# == 2 && "$1" == --run-id && "$2" =~ ^[1-9][0-9]*$ ]]; then
  run_has_macos_jobs "$2"
  exit $?
fi
if [[ $# != 1 || ! "$1" =~ ^[0-9a-f]{40}$ ]]; then
  echo "usage: check_macos_suite_proof.sh <head_sha> | --run-id <run_id>" >&2
  exit 2
fi
sha="$1"
runs_url="repos/$GITHUB_REPOSITORY/actions/workflows/macos-full-suite.yml/runs?head_sha=$sha&per_page=100"
# A missing, truncated, or duplicate run list is not proof. Do not poll.
if ! run_pages="$(gh api --paginate "$runs_url")" ||
  ! runs_json="$(jq -ces '
    . as $pages
    | if length > 0 and all(.[]; (.workflow_runs | type == "array"))
      then [.[].workflow_runs[]] else error("Unreadable macOS run page") end
    | length as $count
    | if all($pages[]; .total_count == $count) and
        all(.[]; .id | type == "number" and (tostring | test("^[1-9][0-9]*$"))) and
        (unique_by(.id | tostring) | length) == $count
      then . else error("Incomplete or duplicate macOS run list") end
  ' <<< "$run_pages")"; then
  exit 2
fi
# Push and dispatch check out the reported head. A pull_request run reports
# the PR head SHA but checks out the synthetic merge commit instead.
green=""
while IFS=$'\t' read -r run_id url; do
  [[ -n "$run_id" ]] || continue
  if run_has_macos_jobs "$run_id"; then
    green="$url"
    break
  fi
done < <(jq -r --arg sha "$sha" '
  [.[] | select(.head_sha == $sha and .status == "completed" and .conclusion == "success" and
    (.event == "push" or .event == "workflow_dispatch"))]
  | sort_by(.created_at) | reverse
  | .[] | "\(.id)\t\(.html_url // empty)"' <<< "$runs_json")
if [[ -n "$green" ]]; then
  echo "macOS full suite is green on $sha: $green"
  exit 0
fi
read -r status conclusion url event <<< "$(jq -r --arg sha "$sha" '
  [.[] | select(.head_sha == $sha)]
  | sort_by(.created_at) | reverse | (.[0] // {})
  | "\(.status // "missing") \(.conclusion // "none") \(.html_url // "none") \(.event // "none")"' <<< "$runs_json")"
if [[ "$status" == missing ]]; then
  reason="no macOS full suite run exists for $sha"
elif [[ "$status" != completed ]]; then
  reason="the macOS full suite run for $sha is still $status ($event, $url)"
elif [[ "$conclusion" == success ]]; then
  reason="the newest successful macOS full suite run for $sha has no successful macOS test jobs proven on that exact commit ($event, $url)"
else
  reason="the newest macOS full suite run for $sha concluded $conclusion ($event, $url)"
fi
echo "$reason"
exit 1
