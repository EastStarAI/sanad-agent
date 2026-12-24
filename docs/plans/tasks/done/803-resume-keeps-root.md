---
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 120
estimate_time: 30m
estimate_rationale: "Small fix in one reconstruction helper plus restart-recovery tests and one docs contract update; weight 2 by one affected owner and low risk."
---

# 803 - A resumed turn keeps its execution root (card 447)

## Goal

After an Agent restart, a turn of a session started with `--execution-root` is
rebuilt with the same execution root and workspace as the live request, so the
system prompt, project instructions, root skills, and tools all agree and the
model never receives the false "No workspace is attached" text.

## Locked Decisions and Scope

1. **One owner for the lost facts.** `SessionRecoveryRestorer._reconstructTurnRequest`
   flattens stored `payload.session_metadata` into the turn metadata exactly as
   live ingress (`CanonicalToAgent._turnMetadata`) does.
2. **Shared by every storage rebuild.** The restored active/suspended turn, a
   provider wait woken after restart, and a queued message promoted after
   restart all use the same reconstructed request; a suspended permission or
   question answered after restart already builds from persisted session
   metadata and stays unchanged.
3. **No per-reader fallbacks.** Runtime context and tool builders keep their
   single contract; a normal workspace session and a session that truly has no
   workspace behave as before.
4. **Out of scope.** No runtime, no test Home, no push, no PR, no tracker.

## Gates

### G0 - Red tests first
- [x] A restart-recovery test with the real stored work-item shape (`workspace_id` NULL, nested `session_metadata.execution_root`) asserts the resumed system prompt names the root and that the no-workspace text is never built.
- [x] One test each for a provider wait woken after restart and a queued message promoted after restart; the existing suspended-decision restart test also proves no-workspace text is never built.
- [x] Normal workspace and truly no-workspace sessions keep their behavior.

### G1 - Implementation
- [x] `_reconstructTurnRequest` flattens `payload.session_metadata` before stamping turn metadata, preserving the daemon-owned promoted marker removal.

### G2 - Documentation
- [x] Owning contracts updated: `agent/lib/interfaces/runtime/AGENTS.md` and `docs/technical/agent_interface_runtime.md`.
- [x] `docs/llms.txt` updated with the archived task entry.

### G3 - Verification and delivery
- [x] Focused tests pass with durations recorded; analyzer and `agent/test/guards` pass; landing checks pass.
- [x] Task plan moved to `docs/plans/tasks/done/`, local commit only, report written.

## Acceptance Criteria
- [x] Given a stored `--execution-root` work item, when the Agent restarts and resumes the turn, then the resumed system prompt contains the root working directory and root instructions and never builds the no-workspace text.
- [x] Given a provider wait woken after restart, when the turn resumes, then the system prompt names the root.
- [x] Given a queued message promoted after restart, when the turn starts, then the system prompt names the root.
- [x] Given a suspended permission or question answered after restart, then the existing restored-session metadata path builds the root context and does not build the no-workspace text.
- [x] Given a normal workspace or a genuinely workspace-less session, then its resumed prompt is unchanged.

## Definition of Done
- [x] Tests written first and observed failing before the fix; analyzer and focused tests pass.
- [x] Documentation updated in the owning contracts and `docs/llms.txt`.
- [x] Task plan moved to `docs/plans/tasks/done/` and committed locally.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---:|---|---|

Estimate vs actual: time -; lines -; weight -; review rounds -
