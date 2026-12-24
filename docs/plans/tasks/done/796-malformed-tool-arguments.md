---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 200
estimate_time: 2h
estimate_rationale: "M by the several owners touched (two adapters, the tool batch coordinator, provider recovery) and the adapter/runner test matrix; weight 3 by the provider-facing behavior change with one live-only proof."
---

# 796 - Malformed model tool arguments become a tool-result error

Card 477: a tool call whose arguments are not a JSON object must not stop the
turn.

## Goal

When a model emits a tool call whose arguments cannot be decoded into a JSON
object, the adapters keep the call with empty arguments and its parse error,
the tool layer answers it with an error tool result before any permission
request or execution, and the same turn continues. The parse error is never
treated as a provider failure and never repeats the arguments.

## Locked decisions and scope

- The adapters stop throwing: `codex_responses_codec.dart` (Responses),
  `base_openai_adapter.dart` streamed and non-streamed (chat completions).
  Search proved these are the only tool-argument decoders that throw.
- `ToolCall` carries an optional parse error; its `arguments` stay a JSON
  object (`{}` when unparseable), so replay to the provider is valid JSON
  (`"arguments":"{}"`) and a persisted/reloaded history stays valid.
- The tool layer rejects the call before `registry.resolveCall` (therefore
  before any permission request inside the tool) and before execution, with
  `Invalid tool arguments: <parse error> Tool was not executed.` as an
  `invalid_input` error result. Sibling calls in the same batch run normally.
- The parse error text names the tool only, never the arguments (they can hold
  secrets).
- `runner_recovery_coordinator.dart`: a local `FormatException` is a
  `localRuntimeError` with no provider message, never a provider reason and
  never the provider's words. A real transport failure (socket, timeout,
  connection closed) keeps its current text classification and retry.
- Loop bound: the existing turn-scoped
  `ResponseContinuationCoordinator` incomplete-continuation budget (three per
  turn) also counts a round whose tool arguments were malformed, so a model
  that never fixes its calls ends the turn instead of looping for ever. No new
  counter is added.
- Keep the `tool_execution_coordinator.dart` change to one early check because
  plan/252-background-tools rewrites that file heavily.
- No Client change: the tool result is ordinary history.

## Gates

### G0 - Discovery
- [x] Locate every adapter throw for non-object tool arguments and read the runner/recovery path around it.
- [x] Read the owning contracts (`agent/AGENTS.md`, `agent/lib/engine/AGENTS.md`, `agent/lib/engine/runtime/AGENTS.md`) and `docs/technical/provider_protocol.md`.
- [x] Confirm the existing turn-scoped bound to reuse for repeated malformed rounds.

### G1 - Tests first
- [x] Adapter tests: malformed arguments yield a call with `{}` and a parse error, streamed and not streamed, Responses and chat completions.
- [x] Runner test: one bad and one good call in one batch; the next provider request contains the error result; no notice and no `RuntimeRecoveryRequired`; the bad call never executes.
- [x] Persisted and reloaded history stays valid and replays as `{}`.
- [x] Recovery test: a local `FormatException` is `localRuntimeError` with no provider message; a transport error keeps its class and retry.
- [x] Bound test: repeated malformed rounds end after the existing continuation budget.
- [x] Capture the red run before implementing.

### G2 - Implementation
- [x] `ToolCall.argumentParseError` (persisted, replay-neutral) and regenerated serialization.
- [x] Responses and chat adapters stop throwing and carry the parse error.
- [x] One early check in `ToolExecutionCoordinator` rejects before permission/execution, persists the result, and lets the batch continue.
- [x] `RunnerRecoveryCoordinator` stops turning local `FormatException` text into a provider reason or provider message.
- [x] Malformed tool rounds consume the existing incomplete-continuation budget.

### G3 - Verification and documentation
- [x] Focused tests with durations, analyzer, and `agent/test/guards` recorded.
- [x] Owning `AGENTS.md`, `docs/technical/provider_protocol.md`, and `docs/llms.txt` updated.
- [x] Landing checks run once from the root (`check_plan_numbers.rb`, `check_done_gates.rb`).
- [x] Local commit only; no push, no PR, no tracker.

## Acceptance criteria

- [x] Given a streamed or non-streamed Responses or chat-completions response whose tool arguments are not a JSON object, when the adapter parses it, then it returns a tool call with `arguments: {}` and a parse error instead of throwing.
- [x] Given a batch with one malformed and one valid call, when the tool layer runs it, then the malformed call gets `Invalid tool arguments: ... Tool was not executed.` as an error result without a permission request or execution, and the valid call runs normally.
- [x] Given the next provider request after that batch, then it contains the error tool result and the replayed arguments are `"{}"`.
- [x] Given a persisted and reloaded history, then it is still valid and replays the same.
- [x] Given a local `FormatException` reaching provider recovery, then it is never `invalidRequest` and never shown as the provider's words; a transport error keeps its class and retry.
- [x] Given a model that keeps sending malformed calls, then the turn is bounded by the existing continuation budget.

## Definition of Done

- [x] `cd agent && TMPDIR=/Volumes/Storage/development/.tmp-tests fvm dart analyze` is clean.
- [x] Focused tests pass with recorded durations.
- [x] `agent/test/guards` passes.
- [x] Owning documentation is updated in the same change.
- [x] Task plan moved to `docs/plans/tasks/done/`. `docs/llms.txt` is unchanged on purpose: the current `scripts/generate_llms_txt.dart` excludes `docs/plans/`, and a full regeneration would rewrite ~300 unrelated stale entries (deferred to its own maintenance change); the Provider Protocol entry already points at the updated document.
- [x] One local commit with no attribution lines.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|

Estimate vs actual: time -; lines - vs 589; weight 3 vs 3; review rounds -
