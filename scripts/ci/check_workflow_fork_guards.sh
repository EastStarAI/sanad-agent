#!/usr/bin/env bash
# Fail when a scheduled workflow can run in a fork.
#
# A `schedule:` trigger fires in every fork, where the repository-bound release
# checks cannot succeed and the run fails forever. Every workflow that declares
# a cron entry must therefore guard its jobs with the canonical repository
# identity, so this lint keeps a new timer from reintroducing the failure after
# merge.
#
# Usage: check_workflow_fork_guards.sh [workflows-dir]
# Exit:  0 every scheduled workflow is guarded, 1 an unguarded one was found,
#        2 the argument is not a directory.
set -euo pipefail

workflows_dir="${1:-.github/workflows}"
guard="github.repository == 'EastStarAI/sanad-agent'"

if [[ ! -d "$workflows_dir" ]]; then
  echo "Not a workflows directory: $workflows_dir" >&2
  exit 2
fi

status=0
while IFS= read -r workflow; do
  if ! grep -Fq "$guard" "$workflow"; then
    echo "::error file=$workflow::Scheduled workflows must guard $guard so forks skip them."
    status=1
  fi
done < <(grep -rlE '^[[:space:]]+(-[[:space:]]+)?cron:' "$workflows_dir" || true)

exit "$status"
