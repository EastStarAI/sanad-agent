#!/usr/bin/env bash
# Read a pull-request label at run time from GET /pulls/{number} .labels.
#
# Public CI and the macOS full suite share this check so both read the current
# label set from the same endpoint and fail visibly when the API cannot answer.
# The event payload is never used: a workflow re-run keeps the payload captured
# when the run started, so only the live endpoint sees a label applied later.
#
# Usage: scripts/ci/pr_label_check.sh <pull-request-number> <label>
# Exit:  0 the pull request carries the label,
#        1 the pull request does not carry the label,
#        2 the lookup failed (usage, API, or malformed response); an
#          `::error::` annotation is printed.
set -uo pipefail

if (( $# != 2 )); then
  echo "::error::pr_label_check.sh requires a pull request number and a label name." >&2
  exit 2
fi

number="$1"
label="$2"

if [[ ! "$number" =~ ^[1-9][0-9]*$ ]]; then
  echo "::error::Invalid pull request number '$number' for label lookup." >&2
  exit 2
fi
if [[ -z "$label" ]]; then
  echo "::error::A label name is required for label lookup." >&2
  exit 2
fi
if [[ -z "${GITHUB_REPOSITORY:-}" ]]; then
  echo "::error::GITHUB_REPOSITORY is unset; cannot read pull request labels." >&2
  exit 2
fi

stderr_file="$(mktemp "${TMPDIR:-/tmp}/sanad-pr-label.XXXXXX")" || {
  echo "::error::Could not create a temporary file for label lookup." >&2
  exit 2
}
trap 'rm -f "$stderr_file"' EXIT

if ! payload="$(gh api "repos/$GITHUB_REPOSITORY/pulls/$number" \
  --jq '[.labels[].name]' 2>"$stderr_file")"; then
  echo "::error::Could not read labels for pull request #$number from GET /pulls/$number." >&2
  cat "$stderr_file" >&2 || true
  exit 2
fi

if ! jq -e 'type == "array"' >/dev/null 2>"$stderr_file" <<< "$payload"; then
  echo "::error::The label response for pull request #$number is not a label list." >&2
  cat "$stderr_file" >&2 || true
  exit 2
fi

if jq -e --arg label "$label" 'index($label) != null' >/dev/null 2>>"$stderr_file" <<< "$payload"; then
  exit 0
fi
exit 1
