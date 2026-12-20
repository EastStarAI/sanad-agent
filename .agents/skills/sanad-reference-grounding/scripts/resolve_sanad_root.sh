#!/usr/bin/env bash
# Resolves the Sanad repository root for the current Git checkout or linked
# worktree. Source this file to call resolve_sanad_root (sets SANAD_ROOT_PATH
# and SANAD_ROOT_ERROR); execute it to print the resolved path or exit 2.
set -euo pipefail

resolve_sanad_root() {
  SANAD_ROOT_PATH=""
  SANAD_ROOT_ERROR=""
  local git_common_dir primary_root top_level
  if ! git_common_dir="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"; then
    SANAD_ROOT_ERROR="reason=not_in_git_checkout"
    return 2
  fi
  primary_root="$(dirname "$git_common_dir")"
  if [[ "$(git -C "$primary_root" rev-parse --is-inside-work-tree 2>/dev/null)" != "true" ]]; then
    if ! primary_root="$(git rev-parse --show-toplevel 2>/dev/null)"; then
      SANAD_ROOT_ERROR="reason=not_in_git_checkout"
      return 2
    fi
  fi

  if [[ -d "$primary_root/sanad-agent/.agents/skills" ]]; then
    SANAD_ROOT_PATH="$primary_root/sanad-agent"
  elif [[ -d "$primary_root/.agents/skills" ]]; then
    SANAD_ROOT_PATH="$primary_root"
  else
    top_level="$(git rev-parse --show-toplevel 2>/dev/null || true)"
    if [[ -n "$top_level" && -d "$top_level/.agents/skills" ]]; then
      SANAD_ROOT_PATH="$top_level"
    else
      SANAD_ROOT_ERROR="reason=sanad_root_not_found"
      return 2
    fi
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  if resolve_sanad_root; then
    printf '%s\n' "$SANAD_ROOT_PATH"
  else
    printf '%s\n' "${SANAD_ROOT_ERROR:-reason=sanad_root_not_found}" >&2
    exit 2
  fi
fi
