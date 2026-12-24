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
- `tool_execution_coordinator.dart`: an undecodable call is answered as its
  typed rejection before either execution path, checkpointed first with no
  execution marker and no start event, and its one terminal event follows that
  durable write. The typed output guards moved to their real owner
  (`ToolOutputGuard`) so the file stays inside its size ratchet rather than
  growing for this change.
- Fallback ids are conversation-unique (generated once when the adapter
  decodes the id-less call and persisted with it), because history dedup
  matches results by id across every round and a per-response counter repeats.
- Anthropic keeps a start-block `input` as the call's initial arguments, and a
  non-object input or non-string `partial_json` delta is malformed rather than
  silently dropped; a tool_use with neither is still a valid no-arguments
  call. The transport's UTF-8 decoder boundary tags malformed provider bytes
  as `ProviderPayloadDecodeException`, never an upstream or local error.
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
- [x] Exhausted-budget test: after the last malformed round the turn fails with a readable reason and Retry, in the streaming and plain paths and through delegation, never silently.
- [x] Mixed-round test: a round with at least one readable call is not charged.
- [x] Fallback-id test: two rounds of identical id-less calls get four distinct ids, survive a JSON reload, and replay as two distinct call/result pairs on the wire.
- [x] Live/reload parity test: a rejected call publishes exactly one terminal error event after its durable rejection, sequential and parallel, with no start event and no executing mark; a crash before the write announces nothing, and a resume after it restores the rejection instead of an unknown outcome.
- [x] Anthropic stream tests: a start block carrying `input` keeps it, a non-string `partial_json` is malformed, and a tool_use without arguments stays valid.
- [x] Transport test: invalid UTF-8 provider bytes surface as `ProviderPayloadDecodeException`.
- [x] Anthropic, Ollama and voice tests: a bad call is answered with the error while its good siblings run.
- [x] Provider decode test: an undecodable provider answer keeps its prior classification and retry; only an exception from our own code is local.
- [x] Red run captured for the adapter, voice and live-event tests; the failed-turn tests were written once the fix was in place.

### G2 - Implementation
- [x] `ToolCall.argumentParseError` (persisted, replay-neutral) and regenerated serialization.
- [x] One shared decode (arguments or parse error) used by every adapter, including Responses, chat, Anthropic, Ollama and voice.
- [x] One early check in `ToolExecutionCoordinator` rejects before permission/execution, persists the result, and lets the batch continue.
- [x] An exhausted malformed budget closes a normal failed turn with a clear reason and Retry in the streaming and plain paths and through delegation.
- [x] A round is charged only when every call in it was malformed.
- [x] An id-less call gets a conversation-unique id before it is stored, and reload or restart replays that same id.
- [x] One durable terminal error event is published per rejected call (no start event, no executing mark), after the rejection checkpoint on both paths.
- [x] Anthropic, Ollama and voice reject each bad call without dropping siblings; the protocols where empty text means "no arguments" are stated.
- [x] Provider payload decode failures are typed at the throw site; recovery keeps their prior classification and retry and treats only our own exceptions as local.

### G3 - Verification and documentation
- [x] Focused tests with durations, analyzer, and `agent/test/guards` recorded.
- [x] Owning `AGENTS.md` and `docs/technical/provider_protocol.md` updated (`docs/llms.txt` stays unchanged for the reason below).
- [x] Landing checks run once from the root (`check_plan_numbers.rb`, `check_done_gates.rb`).
- [x] Local commit only; no push, no PR, no tracker.

## Acceptance criteria

- [x] Given a streamed or non-streamed Responses or chat-completions response whose tool arguments are not a JSON object, when the adapter parses it, then it returns a tool call with `arguments: {}` and a parse error instead of throwing.
- [x] Given a batch with one malformed and one valid call, when the tool layer runs it, then the malformed call gets `Invalid tool arguments: ... Tool was not executed.` as an error result without a permission request or execution, and the valid call runs normally.
- [x] Given the next provider request after that batch, then it contains the error tool result and the replayed arguments are `"{}"`.
- [x] Given a persisted and reloaded history, then it is still valid and replays the same.
- [x] Given a local `FormatException` reaching provider recovery, then it is never `invalidRequest` and never shown as the provider's words; a transport error keeps its class and retry.
- [x] Given a provider answer that cannot be decoded (HTTP 200 HTML page, truncated body, broken SSE line), then it keeps the classification and retry it had before this branch; only an exception raised by our own code is a local failure.
- [x] Given a model that keeps sending unreadable calls, then the turn closes as a normal failed turn with a clear user-readable reason and Retry, in the streaming and plain paths and through delegation.
- [x] Given a round with at least one readable call, then it spends no continuation budget.
- [x] Given two rounds of identical calls without ids, then every call has a conversation-unique id before persistence, and reload/restart replays them unchanged.
- [x] Given a rejected call, then exactly one terminal error event is published live, after its rejection is durable and with no executing mark or start event, and reload shows the same finished error row.
- [x] Given an Anthropic stream whose start block carries `input` or whose `partial_json` delta is not a string, then the call keeps that input or is answered as malformed, never as an empty valid call; a tool_use with no input and no delta stays valid.
- [x] Given Anthropic, Ollama or voice arguments that are not an object, then that call is answered with the error and its good siblings run.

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
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal) → 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4 (terminal) | 91.2 | 18.5 | seat wait, rework round | attempt 1: 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal); attempt 2: 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal); attempt 3: 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4 (terminal); route terminal-only; seat wait 1.8m; rework round 16.8m |
| reviewer r1 [review-796-malformed-tool-arguments] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 3.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-796-malformed-tool-arguments-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 2.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-796-malformed-tool-arguments-r3] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11 (terminal) | 0.2 | 1.0 | provider limit or slowness | route terminal-only |
| reviewer r2 [review-796-malformed-tool-arguments-r3] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 7.6 | 0.1 | rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11 to 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash; route terminal-only |

Estimate vs actual: time 120m vs 119m wall; lines 200 vs 2581; weight 3 vs -; review rounds 4
