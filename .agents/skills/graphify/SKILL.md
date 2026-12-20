---
name: graphify
description: "Query or maintain a project's Graphify knowledge graph for codebase architecture, symbol relationships, impact analysis, and corpus exploration. Use for codebase questions when graphify-out/graph.json exists, or when the user explicitly asks to build, update, explain, or navigate a graph."
---

# Graphify (Sanad wrapper)

## Start here

This is a discovery stub, not the usage guide. The usage guide is the unmodified
upstream skill installed from the `graphify` row of `agent/external_skills.json`
in the role's Sanad Home:

- Guide: `${SANAD_HOME:-$HOME/.sanad}/skills/graphify/SKILL.md`
- References: the `references/` directory beside that guide

Read the guide and its `references/` before running any `graphify` command.
Never edit or copy the Home guide or run `graphify install`.

If the Home guide is missing, record the missing prerequisite with its install
recipe pointer
(`docs/agent_engine/capability_runtime.md#external-least-effort-skill-manifest`),
do not use another checkout's copy, and continue with direct source search. This
wrapper alone is not loaded upstream usage.

## Sanad rules

### Pinned tool

`graphify --version` must print exactly `graphify 0.9.131`. When it does, do
nothing. Otherwise install the pinned version:

```bash
uv tool install --force "graphifyy==0.9.131"
```

When `uv` is absent, use `pipx install --force "graphifyy==0.9.131"`. Re-check
`graphify --version` and proceed only on an exact match. Never upgrade unpinned,
never run the upstream Step 1 installer, and never run `graphify install`. On
install failure, a still-wrong version, or a missing `graphify` after install,
record the reason and install hint, mark the prerequisite missing, and continue
with direct source search — do not query the graph.

### Start-of-task graph readiness

Resolve the worktree root with `git rev-parse --show-toplevel`; refuse writes
when `graphify-out` resolves outside it, and unset any inherited `GRAPHIFY_OUT`.
When this checkout has no graph and the base-branch checkout has one, copy only
its artifacts (`graph.json`, `manifest.json`, `.graphify_labels.json`,
`.graphify_root`, `GRAPH_REPORT.md`, `cache/`) into this checkout's gitignored
`graphify-out/` with `cp -cRp` on macOS APFS, otherwise `cp -Rp`. Run
`GRAPHIFY_NO_BACKUP=1 GRAPHIFY_NO_AUTO_REFRESH=1 graphify update .` at task entry
and after code edits; time-box each invocation to two minutes, and never
force-overwrite. With no parent graph or a failed update, run
`graphify extract . --code-only`. Never write another checkout's graph, and keep
`graphify-out/` untracked.

### Freshness before query

Query only after the update succeeds and a lookup reflects the current tree.
When the update exits nonzero, the shrink guard refuses, the time-box expires,
or freshness cannot be established, record the reason and use direct source
search — never query the copied, failed, or stale graph.

### Code-only

Task graphs stay code-only: no semantic or document build, no LLM pipeline, no
backend or API key. Read docs directly; an existing document layer inherited with
a parent graph is an unverified byproduct.

### Roles

Roles come only from the `graphify` row's `roles` record in
`agent/external_skills.json` (D35); do not invent or repeat a role list.

### Authority

Source and tests decide; direct `rg` remains authoritative for exact text.
