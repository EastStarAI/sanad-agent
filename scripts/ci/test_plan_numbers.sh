#!/usr/bin/env bash
# Fixture test for scripts/ci/check_plan_numbers.rb.
#
# The negative cases are the point. The lint must reject two active plans that
# claim the same bare number, name both files in runner annotations, accept
# letter-suffixed siblings as distinct plans, and leave non-numeric names and
# the historical done/ archive alone.
#
# Usage: test_plan_numbers.sh
# Exit:  0 every case passed, 1 a case failed.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$script_dir/../.." && pwd)"
checker="$script_dir/check_plan_numbers.rb"

temp="$(mktemp -d "${TMPDIR:-/tmp}/sanad-plan-numbers.XXXXXX")"
trap 'rm -rf "$temp"' EXIT

fail() {
  echo "plan-number test: $*" >&2
  exit 1
}

# The real tree is the case CI enforces on every pull request, and a passing
# run stays silent so the lane log carries no noise.
real_output="$("$checker" "$root/docs/plans/tasks" 2>&1)" ||
  fail "the current active plans should pass"
[[ -z "$real_output" ]] || fail "a passing run should print nothing"

# A directory the lint must accept.
expect_pass() {
  local directory="$1" description="$2"
  if ! "$checker" "$directory" >/dev/null 2>&1; then
    fail "$description should pass"
  fi
}

# A directory the lint must reject, with one annotation per conflicting file
# naming the duplicate number and every file in the group.
expect_duplicate() {
  local directory="$1" description="$2" number="$3" output errors
  shift 3
  if output="$("$checker" "$directory" 2>&1)"; then
    fail "$description should fail"
  fi
  errors="$(grep -c '^::error ' <<<"$output" || true)"
  [[ "$errors" -eq "$#" ]] ||
    fail "$description should emit one annotation per file, got $errors"
  grep -Fq "duplicate plan number $number" <<<"$output" ||
    fail "$description should name duplicate plan number $number"
  local name
  for name in "$@"; do
    grep -Fq "$name" <<<"$output" || fail "$description should name $name"
  done
}

# Two active plans claiming the same bare number fail.
mkdir -p "$temp/duplicate"
: >"$temp/duplicate/170-first-plan.md"
: >"$temp/duplicate/170-second-plan.md"
expect_duplicate "$temp/duplicate" "two active plans numbered 170" 170 \
  170-first-plan.md 170-second-plan.md

# Letter-suffixed siblings are distinct plans, and neither duplicates a bare
# plan with the same leading digits.
mkdir -p "$temp/letter-suffixed"
: >"$temp/letter-suffixed/54a-first.md"
: >"$temp/letter-suffixed/54b-second.md"
: >"$temp/letter-suffixed/460a-third.md"
: >"$temp/letter-suffixed/460b-fourth.md"
: >"$temp/letter-suffixed/102-bare.md"
: >"$temp/letter-suffixed/102a-letter.md"
: >"$temp/letter-suffixed/102b-letter.md"
expect_pass "$temp/letter-suffixed" \
  "letter-suffixed siblings beside one bare plan"

# Non-numeric names do not claim a plan number.
mkdir -p "$temp/non-numeric"
: >"$temp/non-numeric/README.md"
: >"$temp/non-numeric/notes.md"
: >"$temp/non-numeric/plan-notes.md"
: >"$temp/non-numeric/123abc.md"
expect_pass "$temp/non-numeric" "non-numeric plan filenames"

# The done/ archive keeps historical numbers: nested duplicates are exempt and
# do not collide with an active plan.
mkdir -p "$temp/archive/done"
: >"$temp/archive/170-active.md"
: >"$temp/archive/done/170-first.md"
: >"$temp/archive/done/170-second.md"
: >"$temp/archive/done/54a-old.md"
: >"$temp/archive/done/54a-older.md"
expect_pass "$temp/archive" "duplicate numbers inside the done archive"

# A missing directory is a usage error, not a pass.
status=0
"$checker" "$temp/missing" >/dev/null 2>&1 || status=$?
[[ "$status" -eq 2 ]] || fail "a missing tasks directory should exit 2, got $status"

echo 'Active plan-number guard checks passed.'
