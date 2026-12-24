#!/usr/bin/env bash
# Print the e2e test files assigned to one deterministic shard of the Agent's
# `e2e_test` directory.
#
# The directory is the source of truth: every `*_test.dart` file under
# <agent-root>/e2e_test is assigned to exactly one shard by round-robin over the
# sorted file list, so a new e2e file runs in CI without editing the workflow,
# and the shards never overlap and never drop a file. It mirrors the round-robin
# of `list_test_shard.sh`, which does the same for <root>/test.
#
# Usage: list_e2e_shard.sh <agent-root> <shard-index> <total-shards>
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: $0 <agent-root> <shard-index> <total-shards>" >&2
  exit 2
fi

root="$1"
index="$2"
total="$3"

if ! [[ "$index" =~ ^[0-9]+$ && "$total" =~ ^[1-9][0-9]*$ ]]; then
  echo "shard index and total shards must be integers" >&2
  exit 2
fi
if (( index >= total )); then
  echo "shard index $index is outside 0..$((total - 1))" >&2
  exit 2
fi

files=()
while IFS= read -r file; do
  files+=("$file")
done < <(cd "$root" && find e2e_test -name '*_test.dart' | sort)

if (( ${#files[@]} == 0 )); then
  exit 0
fi

for position in "${!files[@]}"; do
  if (( position % total == index )); then
    printf '%s\n' "${files[$position]}"
  fi
done
