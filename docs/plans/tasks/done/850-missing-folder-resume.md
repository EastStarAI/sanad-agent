---
base_branch: plan/252-background-tools
merge_into: plan/252-background-tools
size: S
weight: 2
estimate_lines: 450
estimate_time: 45m
estimate_rationale: "One refusal guard and settlement helper in SuspendedResumeService plus red restart/integration tests and two documentation contracts; one runtime owner and existing message paths, low risk."
---

# 850 - A suspended answer with a missing folder settles idle (card 487)

## Goal

After a permission, question, secret, or background request answers while its
working folder (execution root or registered workspace) was deleted, the answer
settles once with the existing missing-folder failure message, the conversation
returns idle and stoppable/retryable, and no command or model request runs,
including after another daemon restart.

## Locked Decisions and Scope

1. **Existing target and failure owners.** `ExecutionTargetResolver` performs
   the root check and `LocalRuntimeOrchestrator.buildSessionMetadata` owns the
   missing registered-workspace failure; no new message path is introduced.
2. **One refusal point before run adoption.** Check the target after the durable
   claim/answer authorization and runtime request construction, before adopting
   a persisted run or building tools. Do not touch resumed permission
   authorization or answer texts.
3. **One terminal settlement.** Cancel the owned work item or delete the
   background record, delete the checkpoint, emit one terminal assistant
   `Error: <existing missing-folder text>` response with
   `error_code: turn_failed`, and reconcile the suspended/busy projection so
   Stop, Retry, and the next turn work and a second restart reclaims nothing.
4. **Out of scope.** No runtime/environment/app copy start, no push, no
   tracker edits.

## Gates

### G0 - Red tests first
- [x] Suspended permission/question/secret/background answers with a deleted execution root are refused once, cancel/delete their durable owners, remove the checkpoint, and stay no-ops on a second answer.
- [x] Integration test covers deleted execution root and deleted registered workspace: idle orchestrator, Stop, next turn, no model call, one `turn_failed` response, and no replay after a second restore.

### G1 - Implementation
- [x] `SuspendedResumeService` checks the target with `ExecutionTargetResolver` and the existing `LocalRuntimeOrchestrator.buildSessionMetadata` owner before adopting a run or building tools.
- [x] Refusal settlement cancels the work item or deletes the background record, removes the checkpoint, clears the recovery notice, emits one terminal assistant failure, and invokes the terminal-committed reconciliation.

### G2 - Documentation
- [x] Owning contracts updated: `agent/lib/interfaces/runtime/AGENTS.md` and `docs/technical/agent_interface_runtime.md`.
- [x] `docs/llms.txt` updated with the archived task entry.

### G3 - Verification and delivery
- [x] Focused tests pass with durations recorded; analyzer, `agent/test/guards`, and landing checks pass.
- [x] Task plan archived in `docs/plans/tasks/done/`, local commit only, report written.

## Acceptance Criteria
- [x] Given a suspended permission, question, secret, or background answer whose execution root or registered workspace folder is deleted, then exactly one terminal assistant response carries the existing missing-folder text with `error_code: turn_failed`.
- [x] Given that refusal, then the work item is terminal/cancelled or the background record is deleted, active work is null, the checkpoint is deleted, no tool or model runs, and the orchestrator is idle.
- [x] Given the idle conversation, then Stop is a no-op, the next turn executes, and a second resume or daemon restart replays nothing.
- [x] Existing affected tests stay green, analyzers are clean, and guards/landing checks pass.

## Definition of Done
- [x] Red tests observed failing first; focused tests and analyzers pass.
- [x] Documentation updated in owning contracts and `docs/llms.txt`.
- [x] Task plan moved to `docs/plans/tasks/done/` and committed locally.
