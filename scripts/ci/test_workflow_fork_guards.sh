#!/usr/bin/env bash
# Fixture test for scripts/ci/check_workflow_fork_guards.rb.
#
# The negative cases are the point. The lint must fail when the guard is only a
# comment, when it sits on a job the timer does not start, and when the schedule
# is written in flow style, so it cannot pass by grepping text. It must also
# leave a file that is not a workflow alone, so the check never reports a path
# a maintainer cannot fix.
#
# Usage: test_workflow_fork_guards.sh
# Exit:  0 every case passed, 1 a case failed.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$script_dir/../.." && pwd)"
checker="$script_dir/check_workflow_fork_guards.rb"

temp="$(mktemp -d "${TMPDIR:-/tmp}/sanad-fork-guard.XXXXXX")"
trap 'rm -rf "$temp"' EXIT

fail() {
  echo "fork-guard test: $*" >&2
  exit 1
}

# The real tree is the case CI enforces on every pull request.
"$checker" "$root/.github/workflows" || fail "the current workflows should pass"

# A directory of workflows the lint must accept.
expect_pass() {
  local directory="$1" description="$2"
  if ! "$checker" "$directory" >/dev/null 2>&1; then
    fail "$description should pass"
  fi
}

# A directory the lint must reject, with a runner annotation naming the file.
expect_fail() {
  local directory="$1" description="$2" named="$3" output
  if output="$("$checker" "$directory" 2>&1)"; then
    fail "$description should fail"
  fi
  grep -Fq '::error' <<<"$output" || fail "$description should emit a runner annotation"
  grep -Fq "$named" <<<"$output" || fail "$description should name $named"
}

mkdir -p "$temp/guarded"
cat >"$temp/guarded/guarded.yml" <<'YAML'
name: Guarded
on:
  schedule:
    - cron: '*/30 * * * *'
jobs:
  check:
    if: github.repository == 'EastStarAI/sanad-agent'
    runs-on: ubuntu-24.04
    steps:
      - run: echo ok
YAML
expect_pass "$temp/guarded" "a guarded scheduled workflow"

mkdir -p "$temp/unguarded"
cat >"$temp/unguarded/unguarded.yml" <<'YAML'
name: Unguarded
on:
  schedule:
    - cron: '*/30 * * * *'
jobs:
  check:
    runs-on: ubuntu-24.04
    steps:
      - run: echo ok
YAML
expect_fail "$temp/unguarded" "an unguarded scheduled workflow" "unguarded.yml"

# A guard mentioned in a comment satisfies a text search but guards nothing.
mkdir -p "$temp/comment"
cat >"$temp/comment/comment.yml" <<'YAML'
name: Comment only
on:
  schedule:
    - cron: '*/30 * * * *'
# TODO: github.repository == 'EastStarAI/sanad-agent'
jobs:
  check:
    runs-on: ubuntu-24.04
    steps:
      - run: echo ok
YAML
expect_fail "$temp/comment" "a guard that is only a comment" "comment.yml"

# One guarded job does not protect the job the timer actually starts.
mkdir -p "$temp/partial"
cat >"$temp/partial/partial.yml" <<'YAML'
name: Partially guarded
on:
  schedule:
    - cron: '*/30 * * * *'
jobs:
  timer:
    runs-on: ubuntu-24.04
    steps:
      - run: echo unguarded-timer
  helper:
    if: github.repository == 'EastStarAI/sanad-agent'
    runs-on: ubuntu-24.04
    steps:
      - run: echo ok
YAML
expect_fail "$temp/partial" "a workflow whose timer job is unguarded" "timer"

# A flow-style trigger is a schedule even though it has no indented cron line.
mkdir -p "$temp/flow"
cat >"$temp/flow/flow.yml" <<'YAML'
name: Flow style
on: {schedule: [{cron: '*/30 * * * *'}]}
jobs:
  check:
    runs-on: ubuntu-24.04
    steps:
      - run: echo ok
YAML
expect_fail "$temp/flow" "a flow-style schedule" "flow.yml"

# A trigger list is a schedule too.
mkdir -p "$temp/trigger-list"
cat >"$temp/trigger-list/list.yml" <<'YAML'
name: Trigger list
on: [push, schedule]
jobs:
  check:
    runs-on: ubuntu-24.04
    steps:
      - run: echo ok
YAML
expect_fail "$temp/trigger-list" "a schedule inside a trigger list" "list.yml"

mkdir -p "$temp/manual"
cat >"$temp/manual/manual.yml" <<'YAML'
name: Manual
on:
  workflow_dispatch:
jobs:
  check:
    runs-on: ubuntu-24.04
    steps:
      - run: echo ok
YAML
expect_pass "$temp/manual" "a workflow without a schedule"

# Only workflow documents are read, so a note that mentions cron is not a finding.
mkdir -p "$temp/notes"
cat >"$temp/notes/NOTES.md" <<'MARKDOWN'
# Workflows

Nothing scheduled here.

    - cron: '*/30 * * * *'
MARKDOWN
expect_pass "$temp/notes" "a directory whose only cron mention is not a workflow"

# A missing directory is a usage error, not a pass.
status=0
"$checker" "$temp/missing" >/dev/null 2>&1 || status=$?
[[ "$status" -eq 2 ]] || fail "a missing workflows directory should exit 2, got $status"

echo 'Scheduled-workflow fork guard checks passed.'
