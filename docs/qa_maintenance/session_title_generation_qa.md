---
title: "Session Title Generation QA"
description: "Regression coverage for the instant placeholder, the admission-time model title that runs concurrently with the turn, stale-result rejection, bounded retry, restart recovery, and client synchronization."
---

# Session Title Generation QA

## Automated scenarios

### Placeholder and admission

1. A new session publishes its placeholder projection (`session_created`) and
   persists it with `title_status = pending` before any title request exists.
2. A new internal session emits its final answer without waiting for title
   generation; the title request is started with `unawaited` on the admitted
   turn's first stream signal and is never awaited by the turn, terminal commit,
   delivery, cleanup, or queue drain.
3. The model title request starts while the turn is still streaming — after the
   durable session row and work item exist, on the turn's first content chunk or
   first tool/thought/reasoning event, so the turn's own provider request is
   already in flight and queues first on a shared rate-limit permit — and its
   `session_updated` lands before the terminal answer when the provider answers
   first. No request is made before that first signal.
4. A long tool-heavy turn does not gate the title: the first tool event starts
   the title, and the `session_updated` is emitted while tools are still running
   and the turn's stream is still open.
5. Exactly one title request is made per admitted turn, no matter how many
   stream signals follow. A resumed turn starts none; any non-resumed admitted
   user-role turn on a still-pending session — including a drained queued user
   turn or a schedule dispatch — starts or upgrades one. A fork child, a named
   schedule, and a session whose title is already `final` start none; an unnamed
   schedule conversation starts `pending` and may be titled.

### Opener-only input

6. The request carries the user's opening message alone; the assistant side is
   never transmitted. Text is bounded to 500 characters.
7. An opener with no text produces an attachment preview from each attachment's
   safe basename and kind. No Agent-local filesystem reference, and therefore no
   truncated path, can reach the request. An attachment-only first send still
   reaches the turn executor (empty text with admitted attachment IDs is a valid
   turn), and the opener handed to the title is the committed canonical root
   message, attachments included. Truncation at the 500-character opener bound
   and the 80-character title cap never splits a surrogate pair.
8. A bare greeting (bounded token set, at most four words, English and Arabic)
   makes no provider request, keeps its predictable provisional placeholder, and
   leaves the session `pending`; a later substantive message upgrades it.

### Reply handling

9. The prompt asks for a 3–7 word title in the user's own language and a
   JSON-only reply (`{"title": "..."}`), with in-prompt examples.
10. Tolerant extraction accepts a fenced object, an object after prose, and a
    first-line prose fallback, and cleans reasoning tags, quotes, prefix labels,
    trailing punctuation, and the 80-character cap. Every opening brace is tried
    in turn, so a brace in a preamble cannot hide the JSON object after it. A
    prose line opening with a lead-in title label (`Here is a title for this
    conversation: ...`) is stripped to the labelled text; a real title that
    merely mentions a title label (`Fix the title: update README`) stays whole,
    and a label with nothing after it is rejected as empty output.
11. Answer-shaped output above about twelve words and an exact echo of the
    prompt's examples are rejected. The one echo exception is the user's own
    opener: when the opener itself says the example text, that title is kept. An
    unterminated structured fragment is rejected rather than being truncated
    into a title.
12. Rejected, empty, failed, and timed-out attempts write nothing: the
    placeholder stays `pending` and remains upgradable by a later real user turn.

### Durability and concurrency

13. A title that completes after `ActiveRun` cleanup still compare-and-sets the
    placeholder plus pending state and emits one `session_updated` event.
14. A manual rename performed while the request is in flight changes the state to
    final and wins; the delayed generated title compares-and-sets to no change and
    emits no event. Deletion behaves the same way.
15. A session that stays `pending` spends at most three counted attempts across
    live admission and startup recovery while its budget entry is retained, and
    never a fresh one per turn. The shared in-memory `TitleAttemptGate` holds
    both the per-session in-flight guard and the budget: a budget is charged
    only when a provider attempt was actually made (greetings, missing input,
    and unresolved routes charge nothing), is pruned when the title is solved,
    and the tracked set is bounded at 512 entries by evicting the oldest entry
    at the bound. That eviction drops the evicted session's entry, resetting
    its counted attempts and any recorded timeout provider, so the ceiling is
    per retained entry, not an absolute process-wide cap. A provider that
    already consumed this session's full timeout budget is not asked again
    while the session's route resolves to that same provider — including a
    route that falls back to the live completed-turn signature — and a changed
    route may be attempted once more.
16. No log record carries title text, the provider reply, or transcript content.
    A title line states its length only; a discarded or failed attempt logs its
    rejection reason or error type only.

### Route binding and recovery

17. The request always uses the session's own persisted provider instance and
    model; a row carrying that metadata never falls back to the live signature
    when the persisted route fails to resolve, and the live completed-turn
    signature is only a fallback for a row missing provider or model metadata.
    `AgentRuntimeService.defaultAdapter` is never used. The adapter comes from
    `AgentRuntimeService.titleAdapterFor`: it shares the per-instance rate-limit
    permit with the turn, waits behind the turn's own request, and carries
    neither the turn's cancellation token nor its runtime-notice callback. Each
    title request owns a title-scoped `RunCancellationScope`; when its request
    budget expires the scope is cancelled, so a waiting limiter waiter is
    cancelled before it can acquire a slot and a timed-out request can never
    take a ghost rate-limit permit or send a late request. A learned unsupported
    output-bound capability is cached per route (provider instance, model,
    protocol) and survives a fresh per-request adapter wrapper.
18. A session whose own provider route cannot be resolved — including a row
    whose persisted provider instance or model fails to resolve — is skipped
    without any provider call, and its title stays `pending`.
19. Daemon startup regenerates a pending title from the first persisted user
    message alone — text or attachment preview — so a first-message-triggered
    title no longer needs a stored assistant exchange. A pending session that
    does have a persisted exchange still generates, legacy sessions migrate as
    final, and a `final` title is never regenerated. Recovery skips only work
    owned by a live turn (`running` or `resuming`); `waiting` and `blocked` work
    has no live turn and is recovered, and the shared gate prevents recovery
    from racing a live title attempt or spending a second budget.
20. Startup recovery writes nothing for a greeting opener, a session without a
    usable opener, an unresolvable route, or a session whose live-owned work is
    `running` or `resuming`; a blocked or waiting session without a live turn is
    recovered.
21. A structured HTTP 400 that explicitly rejects `max_output_tokens`,
    `max_completion_tokens`, or `max_tokens` retries once without the optional
    bound and caches that route capability; unrelated 400 responses do not
    retry, and a full-budget timeout is not retried at all.

### Client synchronization

22. Flutter consumes `session_updated` and replaces the visible cached/sidebar
    title; the event is a session-list projection and does not disturb the
    running turn. Startup-recovered titles arrive through normal hydration.

## Test ownership

- Admission ordering, placeholder publication, first-stream-signal title start,
  the committed-root opener, and the long tool-heavy turn (all assertions
  event-synchronized): `agent/test/interfaces/runtime/session_title_admission_test.dart`
- Greeting provisional title then upgrade, failure keeping the placeholder
  upgradable, manual rename winning, one write per attempt, the three-attempt
  per-retained-entry ceiling (eviction resets the count), charged-only pruned
  and bounded budgets, timeout suppression by the
  resolved provider, and the unresolved-route skip:
  `agent/test/interfaces/runtime/session_title_refresher_test.dart`
- Opener-only prompt and bounds (surrogate-safe), attachment preview, JSON
  extraction (multi-brace scan, title-label preamble, example echo exception)
  and rejection rules, greeting detection, persisted-route authority, shared
  rate-limit ordering with no turn cancel token, adaptive output bound, timeout,
  startup recovery from an opener alone, recovery skipping only live-owned
  `running`/`resuming` work (with `waiting`/`blocked` recovered),
  and log hygiene: `agent/test/evolution/title_service_test.dart`
- Pending/final persistence, atomic placeholder ownership, and
  deletion/manual-rename rejection:
  `agent/test/evolution/session_title_update_test.dart`
- `create_session` placeholder/final ownership, post-`ActiveRun` delivery, and
  stale-event suppression: `agent/test/interfaces/interfaces_test.dart`
- Flutter first-send placeholder intent:
  `client/test/unit/bloc/conversation_input_cubit_test.dart`
- Flutter command serialization:
  `client/test/unit/services/device_conversation_commands_test.dart`
- Flutter event projection: `client/test/unit/bloc/session_cubit_test.dart`
