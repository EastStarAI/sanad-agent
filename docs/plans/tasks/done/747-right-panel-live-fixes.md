---
title: "747: right panel live fixes"
status: "done"
current_gate: "complete"
remaining_estimate: "0%"
priority: "normal"
parent_plan: "../308-right-panel.md"
base_branch: "plan/308-right-panel"
merge_into: "plan/308-right-panel"
size: M
weight: 3
estimate_time: "3h"
estimate_lines: 250
estimate_rationale: "M by two feature areas plus one review note; weight 3 because the path fix touches a security boundary and each gate carries its own focused tests."
---

# 747 - Right panel live fixes

## Goal

The right panel's live run of card 308 leaves no refused file, no unreadable
detail, and no per-build callback: the Files tree names a file exactly as the
reader and the conversation tool rows do, the Details tab names the model route
and exposes its values, and the home screen keeps one stable open-file callback.

## Locked decisions and scope

- The workspace tree is the one owner of tree-relative names: it resolves the
  registered workspace root to its canonical folder and names every entry from
  that root. A tree row, the reader, and a tool row then carry one
  workspace-relative string, so one file is one tab. A tool row's identity is
  resolved by the Agent, the only side that knows the file system, and carried
  additively on the wire; the Client never re-derives it from path text.
- Containment stays fail-closed: an entry resolving outside the root is omitted,
  and the reader still refuses every `..`, absolute, or drive-prefixed path.
- Details keeps the approved look. The model row uses the composer's provider
  naming, the workspace path stays two lines with an ellipsis but is readable in
  full, and each value carries a key the UI driver can read.
- The home screen passes one stable open-file callback instead of a new closure
  per build.
- Not in scope: the permission card (card 341), the open action appearing only
  on an expanded row, divider drag and window size in the test tool.

## Gates

### G1 - Symlinked workspace tree names

- [x] **Red:** with a real symlinked workspace root in a temporary folder, the tree's `relative_path` for a file equals the path the workspace file reader accepts; no row carries a `..` path.
- [x] **Implement:** canonicalize the registered root once in the tree owner and derive every relative path from it; omit an entry that resolves outside.
- [x] **Green:** coordinator test with the real symlink and the reader; client test that the tree and a tool row open one tab. Round 2: unticked because the tool-row test used the registered root and missed the live symlink case; re-ticked after the Agent resolves the file's workspace identity and the Client prefers it. Round 3: unticked because history recomputed an old row against today's links; re-ticked after the identity is stored with the tool result and replayed by workspace id.
- [x] **Commit:** `fix(747): name workspace tree entries from the canonical root`.

### G2 - Details names the route and exposes its values

- [x] **Red:** the model row shows the provider as the composer does; the workspace value is keyed and its full path is readable; every value has a driver-readable key.
- [x] **Implement:** share the composer's model-label resolution with Details, key each value, and add a tooltip carrying the full workspace path.
- [x] **Green:** details widget test.
- [x] **Commit:** `fix(747): name the model route and key details values`.

### G3 - Stable panel callback

- [x] **Red:** not applicable (review note on 725; the inherited callback is rebuilt every build).
- [x] **Implement:** pass one stable callback from the home screen state.
- [x] **Green:** existing right-panel and home tests.
- [x] **Commit:** `fix(747): keep one open-file callback`.

### G4 - Verification and archive

- [x] Analyzer for both packages, affected test files in one command, landing guards.
- [x] Owning docs updated.
- [x] Move this task to `docs/plans/tasks/done/` and record it in `docs/llms.txt`.
- [x] **Commit:** `docs(747): archive the task`.

## Acceptance criteria

- [x] A workspace registered through a symbolic link lists files with workspace-relative names that the reader accepts.
- [x] The same file opened from the tree and from a tool row is one tab. Round 2: unticked while the Client still guessed from path text with the registered root; re-ticked after the additively carried Agent identity. Round 3: unticked while history re-resolved old rows after a workspace move, deletion, or link change; re-ticked after replay of the stored identity.
- [x] Details shows the provider-qualified model, a keyed and fully readable workspace path, and keyed values.
- [x] The home screen keeps one stable open-file callback.

## Definition of Done

- [x] `fvm dart analyze` in `agent/` and `fvm flutter analyze` in `client/` are clean.
- [x] Affected test files pass in one run per package.
- [x] `test/guards` of every changed package and the plan-number and done-gate checks pass.
- [x] Owning documentation is updated and this task file is archived.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds 3
