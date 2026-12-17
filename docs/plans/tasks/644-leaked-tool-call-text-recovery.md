---
id: 644
title: Leaked tool-call text recovery for chat and Codex routes
status: completed
gate: G5
created: 2026-12-17
parent_task: none (Issue #644)
depends_on: []
delivery: commits on fix/644-leaked-tool-call-text, push, PR
---

# Task 644 — Leaked Tool-Call Text Recovery

## Goal

A no-tool assistant response containing leaked execution-shaped tool markup must not be published, persisted, replayed, or completed as an answer. Chat completions and Codex Responses use one classifier and one bounded continuation decision. Re-elicit structured calls once per turn; on a further leak, fail with a typed, retryable reason. Only structured wire calls may execute.

## Locked Decisions and Scope

- One adapter owner owns the conservative leak patterns, quote/mention guard, and stream staging; both routes consume it without route-local pattern copies.
- Pattern set: the Codex/Harmony `to=functions.<name>` boundary pattern, a shell-JSON call shape only when preceded by an action lead-in line (a bare or explained JSON object stays a normal answer), and the incident's DeepSeek DSML `invoke`/`calls` shape with actual fullwidth delimiters. A lone marker is not a leak.
- Keep the existing unquoted Codex fixture's cleared-content/incomplete result and ordinary clean streaming behavior.
- Fenced, inline, and clearly quoted/explanatory markup passes unchanged.
- The shared continuation budget is one leak re-request per top-level turn, independent of the existing three ordinary incomplete continuations.
- A second leak in the same turn fails through the existing typed `turn_failed` path with a plain cause and manual retry guidance (e.g. "The provider returned tool markup instead of a structured call. Retry the turn."); no new UI and no extra automatic retry.
- The rejected assistant attempt is discarded as a unit, including its provider state, before history, plugins, and replay; the outbound-only retry instruction is never persisted.
- With genuine wire calls, the no-tool leak rule does not override them.
- No leaked-text-to-tool parser; no reference-project names in tracked files.
- Reasoning fields and unobserved markup variants are out of scope.
- Fenced/inline/quoted guard is kept beyond the shared pattern set because Issue #644 requires normal answers mentioning markup inside code fences not to be misclassified.
- Stream quarantine is kept beyond non-stream normalization because Sanad publishes runner stream deltas before terminal classification; ambiguous candidate text must not escape before the final wire call list is known.

## Gates

### G1 — Track plan and behavioral red-first fixture
- [x] Commit `docs/plans/tasks/644-leaked-tool-call-text-recovery.md`, push the branch, and open the Draft PR.
- [x] Store a sanitized incident fixture with provenance and actual fullwidth delimiters; if the full capture is unavailable, identify the issue-excerpt reconstruction honestly.
- [x] First reproduce the bug through existing public adapter/runner seams with `stop` and no wire calls. Record the behavioral red, not a missing-helper compile failure. (Red recorded: 4 adapter cases — non-stream DSML, streamed DSML, shell-JSON lead-in, streamed Codex leak — and 4 runner cases failed behaviorally on baseline.)

### G2 — Both routes through the shared owner
- [x] Keep the existing Codex syntax recognizer; add the incident's DSML shape, the action-lead-in shell-JSON shape, and a shared quote/mention rule.
- [x] Stage ambiguous visible stream text before emission (including split markers); finalize classification after stream end and the final wire call list, or after decoding the non-stream response.
- [x] Publish non-leaks unchanged; suppress leaked text, clear the assistant content, mark the response incomplete, and drop provider message items so leaked text is never replayed; report the shared typed leak cause. No candidate text may escape while ambiguous; previously published clean prose is not retractable.
- [x] Keep existing Codex normalization and add a Codex streaming regression. (Verified: `test/engine/adapters/deepseek_dsml_leak_recovery_test.dart` 7/7, `codex_responses_adapter_test.dart` 33/33.)

### G3 — Bounded continuation decision and typed failure
- [x] After terminal classification, both runner paths consume the same continuation decision before assistant persistence, plugins, steering/incomplete fallthrough, and success commit.
- [x] Discard the rejected assistant attempt and its replay state; re-request once from clean history with an outbound-only structured-call instruction.
- [x] On any further leak in the turn, take the existing typed turn-failure path with a cause and manual retry guidance, no raw markup, and no transport recovery or extra automatic retry. (Verified: `test/engine/tool_call_leak_runner_test.dart` 5/5, existing `agent_runner_test.dart` 81/81.)

### G4 — Contracts, docs, verification
- [x] Update the owning provider-protocol paragraph and the nearest contracts only where a durable invariant changes.
- [x] Run `fvm dart analyze` and focused tests with bounded output, preserving exit statuses; refresh the graph with `graphify update .`.
- [x] Commit implementation, fixture, tests, and docs. (Ratchet split: Chat payload reasoning extraction moved to `agent/lib/engine/adapters/chat_structured_reasoning.dart`; route-profile matching moved onto `RouteCapabilityProfile.matchesRoute`.)

### G5 — Delivery
- [x] Merge latest `origin/main` (never rebase), resolve conflicts, and rerun changed test files one per process plus ratchets and `fvm dart analyze`. (Merged `c83aeda1`; 8 focused test files pass one per process; ratchet passes; analyzer clean.)
- [x] Push and mark the PR ready.

## Acceptance Criteria

- [x] Incident fixture with no wire calls and `stop`: chat stream/non-stream both report leak-incomplete; no leaked bytes in deltas or final answer, no text-derived tool. Split the candidate across SSE deltas and include a clean lead-in to prove it is not published as the recovered final answer.
- [x] Fenced (including split fences), inline, and explanatory/quoted versions pass unchanged without retry. A bare or explained shell-JSON object is not a leak. A late real wire call does not trigger leak re-elicitation or cause speculative text loss.
- [x] First leak → exactly one clean re-request with an outbound-only structured-call instruction → only the actual wire call executes. An inspected request and subsequent history replay contain no rejected assistant turn or replay state.
- [x] Two leaks → typed cause, no leaked markup, and `sanad run` result `failed` / exit 1 via the existing terminal mapping, not `completed` / exit 0. Check the turn-wide bound across an intervening tool result and keep ordinary incomplete behavior unchanged.
- [x] Existing Codex unquoted fixture stays cleared/incomplete; streamed Codex leak is neither emitted nor replayed; ordinary Codex stream coverage stays green. Focused analyzer/tests and owning docs cover the resulting behavior.

## Follow-ups

- Optionally disable leak recovery for auxiliary callers with no continuation (title generation, compaction summarizer, provider verification) if a concrete case needs the old behavior.
- Consider other provider markup and reasoning channels only if a separate recorded incident warrants it.

## Definition of Done

- [x] `fvm dart analyze` clean for touched packages.
- [x] Focused tests pass and are recorded with commands and results in the PR.
- [x] Owning contracts and provider-protocol docs updated in the same change; `graphify update .` run.
- [x] Changes committed on `fix/644-leaked-tool-call-text`, pushed, latest `origin/main` merged, and PR marked ready.
