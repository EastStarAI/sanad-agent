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
   generation; the title request is started with `unawaited` at admission and is
   never awaited by the turn, terminal commit, delivery, cleanup, or queue drain.
3. The model title request starts while the turn is still streaming — after the
   durable session row and work item exist and before the turn's first provider
   call — and its `session_updated` lands before the terminal answer when the
   provider answers first.
4. A long tool-heavy turn does not gate the title: the `session_updated` is
   emitted while tools are still running and the turn's stream is still open.
5. Exactly one title request is made per admitted turn. A resumed turn, a queued
   turn, a fork child, a named schedule, and a session whose title is already
   `final` start none.

### Opener-only input

6. The request carries the user's opening message alone; the assistant side is
   never transmitted. Text is bounded to 500 characters.
7. An opener with no text produces an attachment preview from each attachment's
   safe basename and kind. No Agent-local filesystem reference, and therefore no
   truncated path, can reach the request.
8. A bare greeting (bounded token set, at most four words, English and Arabic)
   makes no provider request, keeps its predictable provisional placeholder, and
   leaves the session `pending`; a later substantive message upgrades it.

### Reply handling

9. The prompt asks for a 3–7 word title in the user's own language and a
   JSON-only reply (`{"title": "..."}`), with in-prompt examples.
10. Tolerant extraction accepts a fenced object, an object after prose, and a
    first-line prose fallback, and cleans reasoning tags, quotes, prefix labels,
    trailing punctuation, and the 80-character cap.
11. Answer-shaped output above about twelve words and an exact echo of the
    prompt's examples are rejected. An unterminated structured fragment is
    rejected rather than being truncated into a title.
12. Rejected, empty, failed, and timed-out attempts write nothing: the
    placeholder stays `pending` and remains upgradable by a later real user turn.

### Durability and concurrency

13. A title that completes after `ActiveRun` cleanup still compare-and-sets the
    placeholder plus pending state and emits one `session_updated` event.
14. A manual rename performed while the request is in flight changes the state to
    final and wins; the delayed generated title compares-and-sets to no change and
    emits no event. Deletion behaves the same way.
15. A session that stays `pending` spends at most three attempts, and never a
    fresh one per turn. A provider that already consumed this session's full
    timeout budget is not asked again while the session stays on that provider;
    a changed route may be attempted once more.
16. No log record carries title text, the provider reply, or transcript content.
    A title line states its length only; a discarded or failed attempt logs its
    rejection reason or error type only.

### Route binding and recovery

17. The request always uses the session's own persisted provider instance and
    model; the live completed-turn signature is only a fallback for a row without
    one, and `AgentRuntimeService.defaultAdapter` is never used.
18. A session whose own provider route cannot be resolved is skipped without any
    provider call, and its title stays `pending`.
19. Daemon startup regenerates a pending title from the first persisted user
    message alone — text or attachment preview — so a first-message-triggered
    title no longer needs a stored assistant exchange. A pending session that
    does have a persisted exchange still generates, legacy sessions migrate as
    final, and a `final` title is never regenerated.
20. Startup recovery writes nothing for a greeting opener, a session without a
    usable opener, or an unresolvable route.
21. A structured HTTP 400 that explicitly rejects `max_output_tokens`,
    `max_completion_tokens`, or `max_tokens` retries once without the optional
    bound and caches that adapter capability; unrelated 400 responses do not
    retry, and a full-budget timeout is not retried at all.

### Client synchronization

22. Flutter consumes `session_updated` and replaces the visible cached/sidebar
    title; the event is a session-list projection and does not disturb the
    running turn. Startup-recovered titles arrive through normal hydration.

## Test ownership

- Admission ordering, placeholder publication, mid-turn title start, and the
  long tool-heavy turn: `agent/test/interfaces/runtime/session_title_admission_test.dart`
- Greeting provisional title then upgrade, failure keeping the placeholder
  upgradable, manual rename winning, one write per attempt, the three-attempt
  ceiling, the full-budget-timeout provider suppression, and the unresolved-route
  skip: `agent/test/interfaces/runtime/session_title_refresher_test.dart`
- Opener-only prompt and bounds, attachment preview, JSON extraction and
  rejection rules, greeting detection, persisted-route authority, adaptive output
  bound, timeout, startup recovery from an opener alone, and log hygiene:
  `agent/test/evolution/title_service_test.dart`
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
