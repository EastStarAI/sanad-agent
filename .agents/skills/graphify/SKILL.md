---
name: graphify
description: "Sanad wrapper for the pinned Graphify CLI: verifies graphify 0.9.131, prepares a worktree-local code graph from the parent branch, and points to the project-local untracked usage guide."
---

# Graphify (Sanad wrapper)

## Start here

This is a discovery stub, not the usage guide. The usage guide is the
unmodified upstream skill installed from the pinned commit into the project's
untracked tools directory beside the pinned CLI:

- Tools root: `<sanad root>/refrence_projects/.tools`, where `<sanad root>` is
  printed by `.agents/skills/sanad-reference-grounding/scripts/resolve_sanad_root.sh`
  (shared by all worktrees of this checkout)
- Guide: `<tools root>/graphify-home/skills/graphify/SKILL.md`
- References: `<tools root>/graphify-home/skills/graphify/references/`
- Legal files: `<tools root>/graphify-home/skills/graphify.LICENSE`,
  `graphify.NOTICE`, and `graphify.LICENSE-MIT`
- Pinned CLI: `<tools root>/graphify-venv/bin/graphify`

Read the guide and its `references/` before running any `graphify` command.
Never edit or copy the guide, and never run `graphify install`.

Never create Graphify files under the user's home. If the guide is missing,
record the missing prerequisite with its install recipe pointer
(`docs/agent_engine/capability_runtime.md#external-least-effort-skill-manifest`),
do not use another checkout's copy, and continue with direct source search. This
wrapper alone is not loaded upstream usage.

## Sanad rules

### Resolve the project tools root

Run this once from the task root (a worktree uses the primary checkout's shared
tools root):

```bash
SANAD_ROOT="$(.agents/skills/sanad-reference-grounding/scripts/resolve_sanad_root.sh)" || ...
GRAPHIFY_TOOLS="$SANAD_ROOT/refrence_projects/.tools"
GRAPHIFY_VENV="$GRAPHIFY_TOOLS/graphify-venv"
GRAPHIFY_BIN="$GRAPHIFY_VENV/bin/graphify"
```

If resolution fails, record it and continue with direct source search. Do not
substitute the user's Sanad Home.

### Pinned tool

`graphify --version` must print exactly `graphify 0.9.131`. Use an executable
only after its own `--version` prints that exact line:

1. If `$GRAPHIFY_BIN` exists and `"$GRAPHIFY_BIN" --version` prints the exact
   line, use `$GRAPHIFY_BIN` with no install.
2. Otherwise, if `command -v graphify` finds one whose `--version` prints the
   exact line, resolve that executable's path and use it with no install.
3. Otherwise build the isolated pinned venv atomically. Choose a Python
   interpreter supported by `graphifyy==0.9.131` (3.11.5–3.14): select an
   installed supported `python3.1x` first (`python3.14`, `python3.13`,
   `python3.12`, `python3.11`), and use plain `python3` only when its version is
   in range; never use a `python3` outside that range (on this host `python3`
   is 3.15, while `python3.13` is available). Verify with
   `"$PY" -c 'import sys; sys.exit(0 if (3, 11, 5) <= sys.version_info[:3] < (3, 15) else 1)'`.
   Build in a fresh temp directory beside the target
   (for example `tmp="$GRAPHIFY_TOOLS/.graphify-venv.tmp.$$"`):

   ```bash
   mkdir -p "$GRAPHIFY_TOOLS"
   "$PY" -m venv "$tmp"
   "$tmp/bin/python" -m pip install --disable-pip-version-check --no-input "graphifyy==0.9.131"
   "$tmp/bin/graphify" --version   # must print exactly: graphify 0.9.131
   ```

   Pip bakes the temp venv's absolute path into the `$tmp/bin/*` script
   shebangs (or, for paths over pip/distlib's 127-character limit, into the
   `/bin/sh` `'''exec' ...` wrapper's interpreter line), so a venv renamed
   without repair fails with a bad interpreter. After that check passes,
   replace the temp interpreter path in every script under `$tmp/bin` with the
   final path before publishing:

   ```bash
   "$tmp/bin/python" - "$tmp/bin" "$GRAPHIFY_VENV/bin" <<'PY'
   import pathlib, sys
   src, dst = sys.argv[1], sys.argv[2]
   old = (src + "/python").encode()
   new = (dst + "/python").encode()
   for p in pathlib.Path(src).iterdir():
       if p.is_file() and not p.is_symlink():
           b = p.read_bytes()
           if old in b:
               p.write_bytes(b.replace(old, new))
   PY
   ```

   Publish only after that check passes: rename `$tmp` to `$GRAPHIFY_VENV`, or
   when an old `$GRAPHIFY_VENV` exists, move it aside to a unique
   `"$GRAPHIFY_TOOLS/.graphify-venv.old.$$"` first, rename `$tmp` into place,
   then remove the moved-aside old env; if the rename fails, restore the old env
   and remove `$tmp`. Between moving the old env aside and renaming the temp
   directory, a concurrent role sees no env and fails closed (or rebuilds),
   never a half-built env. Remove `$tmp` on any failure. Then re-check
   `"$GRAPHIFY_BIN" --version` and require the exact line before treating the
   install as verified. On install failure, a still-wrong version, or a
   missing binary after install, record the reason and install hint, mark the
   prerequisite missing, and continue with direct source search — do not query
   the graph.

Set `GRAPHIFY_BIN` to the executable verified above. Every later command in this
task calls `"$GRAPHIFY_BIN"`; where the usage guide writes `graphify`, run
`"$GRAPHIFY_BIN"`. Never upgrade unpinned.

### Start-of-task graph readiness

Run every graph write from the verified task root and unset `GRAPHIFY_OUT`:

```bash
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT" || exit 1
unset GRAPHIFY_OUT
DEST="$ROOT/graphify-out"
```

Fail closed to direct source search when `graphify-out` is a symlink, any
artifact or `cache/` entry is a symlink, or any realpath leaves `$ROOT`. Never
merge into a partial destination.

- Existing graph: if `$DEST/graph.json` is a real file inside `$ROOT`, skip the
  copy and refresh incrementally.
- No parent graph: when the exact parent checkout has no graph or its graph is not
  current for the parent commit, bootstrap with
  `GRAPHIFY_NO_BACKUP=1 GRAPHIFY_NO_AUTO_REFRESH=1 "$GRAPHIFY_BIN" extract . --code-only`
  from `$ROOT` (two-minute time-box). Before bootstrapping, `$DEST` must be
  absent or an empty real directory; reject a non-empty directory with no
  `graph.json`.
- Parent graph copy: pick only the exact checkout of the branch this worktree was
  cut from (the parent/base branch; primary checkout for `main`, or the plan-branch
  worktree for a plan task), and copy only when that parent graph is current for the
  parent's commit (verify `built_at_commit` in the parent graph's `graph.json` equals
  the parent commit, and/or the non-query freshness check); if the parent has no graph or its graph is not current, build this
  task's own graph with code-only `extract` instead — never copy another branch's or an
  older graph. Reject the copy if any of
  `graph.json`, `manifest.json`, `.graphify_labels.json`, `.graphify_root`,
  `GRAPH_REPORT.md`, or any nested `cache/` entry is a symlink or resolves
  outside that checkout. Copy only those artifacts into a fresh temp directory
  inside `$ROOT` (for example `dest_tmp="$ROOT/.graphify-out.tmp.$$"`) with
  `cp -cRp` on macOS APFS, otherwise `cp -Rp`; reject any symlink in the copy
  and verify its realpath is inside `$ROOT`. Before renaming, `$DEST` must be
  absent: remove an empty real `$DEST` first (re-check it is a non-symlink
  directory with no entries) and fail closed if `$DEST` is non-empty or is not
  a real directory. Then rename `dest_tmp` to `$DEST`, verify `$DEST` exists as
  a real directory inside `$ROOT`, and verify `dest_tmp` is absent — renaming
  onto an existing directory would nest the temp directory inside it instead
  of replacing it. If the copy or rename fails, delete `dest_tmp` and fail
  closed to direct source search. Never write another checkout's graph.

After a successful copy, refresh with:

```bash
GRAPHIFY_NO_BACKUP=1 GRAPHIFY_NO_AUTO_REFRESH=1 "$GRAPHIFY_BIN" update .
```

Run it from `$ROOT`, time-boxed to two minutes. Never force-overwrite. If an
update exits nonzero, the shrink guard refuses, the time-box expires, or the
freshness check below fails, record the reason and switch to direct source
search: do not run `extract` over a failed refresh and never query the copied,
failed, or stale graph. Extraction is only for the no-parent bootstrap; it is
not evidence that a refresh succeeded.

### Freshness before query

Query only after the update (or bootstrap) exits 0 and this non-query check
passes from `$ROOT`:

- `$DEST`, `$DEST/graph.json`, and `$DEST/manifest.json` are real files inside
  `$ROOT` (no symlinks, realpath inside `$ROOT`).
- For every code file edited in this task (repository-relative path),
  `manifest.json` has an entry whose `mtime` equals that file's current
  modification time and whose `ast_hash` is present. A docs-only change does not
  prove code freshness; do not claim it does.
- If any check fails, or the update exits nonzero, the shrink guard refuses, or
  the two-minute time-box expires, record the reason and use direct source
  search from then on; never query the copied, failed, or stale graph.

### Code-only

Task graphs stay code-only: no semantic or document build, no LLM pipeline, no
backend or API key. Read docs directly; an existing document layer inherited with
a parent graph is an unverified byproduct. Keep `graphify-out/` untracked.

### Roles

Load every skill your brief lists; this wrapper adds no role list of its own.
The readiness rules above (pinned CLI, tools root, fresh graph) are the part
this wrapper owns before code navigation.

### Authority

Source and tests decide; direct `rg` remains authoritative for exact text.
