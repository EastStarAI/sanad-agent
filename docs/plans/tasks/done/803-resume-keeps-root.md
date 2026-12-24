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

1. **One resolution owner.** `ExecutionTargetResolver` resolves a turn's
   execution target once (`execution_root`, `exec_root:` identity, registered
   workspace path, then the session's persisted `execution_root` /
   `workspace_path` fallback). `LocalRuntimeCatalog` tools and
   `LocalRuntimeOrchestrator.buildRuntimeContext` both call it, so tools and the
   prompt, project instructions, and root skills always name the same root.
2. **No metadata spread on reconstruction.** `_reconstructTurnRequest` returns
   to the stored canonical payload shape; a restored row without a nested root
   is right through the shared session fallback, and nested platform tools or
   attachment ids cannot override live precedence.
3. **Row shapes covered.** Send Now, queue promotion, provider wait, interrupted
   request, and suspended permission/question answers each assert the prompt
   names the same root the tools use; a normal workspace session and a session
   that truly has no workspace stay as they are.
4. **Out of scope: finding 2 (a deleted root when a suspended answer resumes).**
   That pre-existing defect lives in `suspended_resume_service.dart`, which the
   `plan/252-background-tools` branch is rewriting now; it gets its own card
   and is not touched here.
5. **Out of scope.** No runtime, no test Home, no push, no PR, no tracker.

## Gates

### G0 - Red tests first
- [x] Restart-recovery rows (interrupted request, provider wait, queued promotion, Send Now, suspended permission and question answers) each assert the resumed system prompt names the same root the tools use and that the no-workspace text is never built for a rooted turn.
- [x] Normal workspace and truly no-workspace sessions keep their behavior.

### G1 - Implementation
- [x] Shared `ExecutionTargetResolver` extracted and called from `LocalRuntimeCatalog` and `LocalRuntimeOrchestrator.buildRuntimeContext`.
- [x] Metadata spread removed from `SessionRecoveryRestorer._reconstructTurnRequest`.

### G2 - Documentation
- [x] Owning contracts updated: `agent/lib/capabilities/runtime/AGENTS.md`, `agent/lib/interfaces/runtime/AGENTS.md`, and `docs/technical/agent_interface_runtime.md`.
- [x] `docs/llms.txt` updated with the archived task entry.

### G3 - Verification and delivery
- [x] Focused tests pass with durations recorded; analyzer and `agent/test/guards` pass; landing checks pass.
- [x] Task plan archived in `docs/plans/tasks/done/`, local commit only, report written.

## Acceptance Criteria
- [x] Given a stored `--execution-root` work item, when the Agent restarts and resumes the turn, then the resumed system prompt contains the root working directory and root instructions and never builds the no-workspace text.
- [x] Given Send Now, queue promotion, provider wait, or interrupted-request rows, when they run, then the prompt names the same root the registered tools use.
- [x] Given a suspended permission or question answered after restart, then the prompt names the same root the tools use and the no-workspace text is never built.
- [x] Given a normal workspace or a genuinely workspace-less session, then its prompt and tools are unchanged.
- [x] Given a restored row without a nested root, then the prompt and tools resolve the session's persisted root.

## Definition of Done
- [x] Tests written first and observed failing before the fix; analyzer and focused tests pass.
- [x] Documentation updated in the owning contracts and `docs/llms.txt`.
- [x] Task plan moved to `docs/plans/tasks/done/` and committed locally.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 24.1 | 51.2 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-803-resume-keeps-root] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.1 | 0.0 | - | route terminal-only |
| reviewer r1 [review-803-resume-keeps-root-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 8.3 | 0.0 | - | route terminal-only |

Estimate vs actual: time 30m vs 84m wall; lines 120 vs 1029; weight 2 vs -; review rounds 2
