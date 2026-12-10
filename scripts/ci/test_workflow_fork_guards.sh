#!/usr/bin/env bash
# Fixture test for scripts/ci/check_workflow_fork_guards.sh.
#
# Exercises the lint against the real workflow tree and against temporary
# fixtures, so the check cannot pass vacuously: a guarded timer passes, an
# unguarded timer fails with an annotation naming its file, and a workflow
# without a schedule needs no guard.
#
# Usage: test_workflow_fork_guards.sh
# Exit:  0 every case passed, 1 a case failed.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$script_dir/../.." && pwd)"
checker="$script_dir/check_workflow_fork_guards.sh"

temp="$(mktemp -d "${TMPDIR:-/tmp}/sanad-fork-guard.XXXXXX")"
trap 'rm -rf "$temp"' EXIT

fail() {
  echo "fork-guard test: $*" >&2
  exit 1
}

# The real tree is the case CI enforces on every pull request.
"$checker" "$root/.github/workflows" || fail "the current workflows should pass"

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
"$checker" "$temp/guarded" || fail "a guarded scheduled workflow should pass"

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
if output="$("$checker" "$temp/unguarded" 2>&1)"; then
  fail "an unguarded scheduled workflow should fail"
fi
grep -Fq 'unguarded.yml' <<<"$output" || fail "the failure should name the workflow"
grep -Fq '::error' <<<"$output" || fail "the failure should be a runner annotation"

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
"$checker" "$temp/manual" || fail "a workflow without a schedule should need no guard"

if "$checker" "$temp/missing" >/dev/null 2>&1; then
  fail "a missing workflows directory should fail"
fi

echo 'Scheduled-workflow fork guard checks passed.'
