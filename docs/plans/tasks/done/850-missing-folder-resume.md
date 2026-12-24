---
base_branch: plan/252-background-tools
merge_into: plan/252-background-tools
size: S
weight: 5
estimate_lines: 500
estimate_time: 60m
estimate_rationale: "Pre-claim folder check in SuspendedResumeService and PlatformRuntimeBridge, removal of the post-claim settlement helper, minimal Client correlated refusal display with en/ar copy, and focused Agent/Client tests."
---

# 850 - A suspended answer with a missing folder is refused before claim (card 487)

## Goal

After a permission, question, secret, or background answer whose working folder
(execution root or registered workspace) is missing, the Agent refuses before
claiming the answer, returning the existing missing-folder text through the
answer's existing refusal reply. Nothing is claimed, deleted, cancelled, or
drained: the request stays waiting, Stop closes it by the normal path, queued
messages stay queued, a foreign run's recovery notice stays, and once the
folder returns the same answer succeeds. When the Client would otherwise lose
the refusal, it keeps the card and shows the localized folder-missing message.

## Locked Decisions and Scope

1. **Shared pre-claim check.** `SuspendedResumeService` exposes the
   conversation folder check and only the exact missing-folder results from
   `ExecutionTargetResolver` and `LocalRuntimeOrchestrator.buildSessionMetadata`
   refuse; every other error returns to today's resume path.
2. **Refuse before consuming anything.** `PlatformRuntimeBridge` checks live
   permission/question/secret waits and restored checkpoints before admission,
   secret preparation, claim, or notice clearing. `_resumeFromDecision` checks
   before the durable claim. A refusal returns the existing error reply and
   leaves all waiting state untouched.
3. **Typed refusal through the post-claim gap.** Remove `_settleRefusedResume`
   and helpers or imports that only served it. One typed
   `FolderMissingReason` thrown by `WorkspacePathResolver` and
   `LocalRuntimeOrchestrator.buildSessionMetadata` replaces copied refusal
   literals, and the same reason is recorded when the folder vanishes between
   the checks or during post-claim tool/context setup so the bridge returns
   `folder_missing` rather than `already_resolved`. A post-claim setup failure
   closes the owning foreground work item through
   `FailedTurnCloser`/`FailedTurnCommitRepository`, releases the run and queue,
   and keeps the pending card for retry.
4. **Minimal Client display.** Correlate the permission answer so its refusal
   reply is observed, keep the pending card on failure, and show the refusal
   message through en/ar localization.
5. **Out of scope.** No runtime/environment/app copy start, no push, no
   tracker edits.

## Gates

### G0 - Red tests first
- [x] Permission, question, and secret answers, foreground and background, refuse before claim with the exact missing-folder text and emit no model or terminal row.
- [x] Folder restoration lets the same request answer succeed; Stop while missing closes the request by the normal path and leaves the conversation usable.
- [x] A queued message stays queued; a foreign run's recovery notice stays; bridge refusal returns the typed folder-missing failure.
- [x] Live pending permission/question/secret waits refuse without consuming the pending request; Client keeps the card and shows the localized refusal.

### G1 - Implementation
- [x] `SuspendedResumeService` performs the shared pre-claim folder check and
  removes the old post-claim settlement.
- [x] `PlatformRuntimeBridge` applies the check before claiming/preparing on
  live and restored paths, returning the existing refusal reply.
- [x] Client transport correlates the answer, decodes error envelopes, keeps
  the pending card, exposes a typed `SuspendedAnswerFailure`, and pending-card
  UI shows the localized en/ar message.

### G2 - Documentation
- [x] Owning contracts updated: `agent/lib/interfaces/runtime/AGENTS.md`, `client/lib/features/conversations/data/AGENTS.md`, `client/lib/features/conversations/presentation/AGENTS.md`, and `docs/technical/agent_interface_runtime.md`.
- [x] `docs/llms.txt` updated with the archived task entry.

### G3 - Verification and delivery
- [x] Focused Agent and Client tests pass with durations recorded; analyzers, guards, and landing checks pass.
- [x] Task plan archived in `docs/plans/tasks/done/`, local commit only, report written.

## Acceptance Criteria
- [x] Given a missing execution root or registered workspace, then every permission/question/secret answer, foreground or background, is refused through the existing error reply before claim with the existing missing-folder text.
- [x] Given the refusal, then no checkpoint, work item, background task, queue entry, or recovery notice is claimed, deleted, cancelled, drained, or cleared, and no tool/model runs.
- [x] Given the folder returns, then the same waiting answer succeeds.
- [x] Given a refusal while missing, then Stop closes the request by the normal path and leaves the conversation usable, queued messages stay queued, and foreign notices stay.
- [x] Given the Client receives the folder refusal, then the pending card stays and the localized en/ar message is shown.
- [x] No `_settleRefusedResume` remains; one typed `FolderMissingReason` covers between-checks and post-claim folder loss, post-claim setup failure closes the owning foreground turn through `FailedTurnCloser`, and affected tests, analyzers, guards, and landing checks pass.

## Definition of Done
- [x] Red tests observed failing first; focused tests and analyzers pass.
- [x] Documentation updated in owning contracts and `docs/llms.txt`.
- [x] Task plan moved to `docs/plans/tasks/done/` and committed locally.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 152.2 | 25.4 | rework round | 4 attempts; route terminal-only; rework round 25.4m |
| reviewer | - | - | - | - | no task record in this run |

Estimate vs actual: time 60m vs 177.6m wall; lines 500 vs 9837; weight 5 vs -; review rounds 0
