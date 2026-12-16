---
title: "Client Streamed Text Accumulation QA"
description: "Regression matrix for lazy buffer-backed streamed-text accumulation, materialization counts, and byte-identical delta/snapshot/auto merge parity."
---

# Client Streamed Text Accumulation QA

Verification matrix for the Client-side running streamed-text accumulator
(`client/lib/features/conversations/domain/models/stream_text_accumulator.dart`,
`canonical_event.dart`, and `conversation_state.dart`). Every automated check
runs in-process; no check starts a runtime or a Test Home, and no log carries
message content.

## Automated coverage

| Contract | Test | Asserts |
| --- | --- | --- |
| Appending deltas is linear work | `client/test/unit/stores/conversation_state_stream_accumulator_test.dart` — *2 MiB in 4 KiB deltas accumulates linearly and byte-identically in every mode* | 2 MiB of 4 KiB deltas stays in the buffer with zero materializations while appending in `delta`, `auto`, and `snapshot` modes and completes inside the bounded time guard |
| Lazy materialization and caching | same file — *materializes only on read and caches per accumulated length*, *replace invalidates the cache even at the same length*, *empty append keeps the cached string* | `materialize()` builds the string only on the first read, repeated reads return the identical cached string, append/replace invalidate, and an empty append preserves the cache |
| Internal merge never reads text | same file — *appending deltas never materializes until a consumer reads text*, *final answer deltas stay lazy until read*, *auto mode equality and prefix checks do not materialize* | `ConversationState.apply` leaves `materializationCount` at zero, the first read materializes once, and `equalsText`/`isPrefixOf` scan segments without materializing |
| Byte-identical merge semantics | same file — *every mode matches the historical string merge sequence*, *snapshot adoption replaces exactly, including empty snapshots* | `delta`/`snapshot`/`auto` outputs match the historical string oracle for empty, duplicate, cumulative-prefix, and non-prefix inputs; `isSnapshot` replaces exactly, including clearing with an empty snapshot |
| Finalize and terminal paths | same file — *finalize keeps accumulated text on empty and replaces on non-empty*, *final answer appends while running and finalizes without double append* | done events with empty text retain the accumulated text, done events with text replace it, and running final answers append once |
| Independent streams and step completion | same file — *thinking and final answer streams keep independent accumulators*, *completing a thinking step preserves its lazy accumulator* | separate kinds own separate buffers, and a tool call completing a thought keeps its accumulator without materializing |
| Existing streaming and replay behavior | `client/test/unit/stores/conversation_state_streaming_test.dart`, `client/test/unit/models/canonical_event_test.dart`, `client/test/unit/stores/turn_replay_projection_test.dart`, `client/test/unit/stores/stream_delta_order_gate_test.dart` | prefix preservation, snapshot modes, canonical event copying, and replay projection stay green |

Run them with:

```bash
cd client
fvm flutter test --no-pub test/unit/stores/conversation_state_stream_accumulator_test.dart \
  test/unit/stores/conversation_state_streaming_test.dart \
  test/unit/stores/conversation_state_compaction_test.dart \
  test/unit/models/canonical_event_test.dart \
  test/unit/stores/turn_replay_projection_test.dart \
  test/unit/stores/stream_delta_order_gate_test.dart
```

## Before/after microbenchmark

Method: standalone Dart JIT script (`fvm dart --packages=.dart_tool/package_config.json`)
applying 4 KiB deltas to one `ConversationState`, then reading the final text
once; all outputs validated with matching head, tail, and length. Each cell is
one measured run after a 256 KiB warm-up; BEFORE is the pre-fix string
concatenation on `origin/main`, AFTER is the buffer-backed accumulator.

| Case | BEFORE ms | AFTER ms | Final chars |
| --- | ---: | ---: | ---: |
| `thinking` 2 MiB, `delta` | 102.1 | 2.1 | 2,097,152 |
| `thinking` 2 MiB, `auto` | 105.6 | 3.0 | 2,097,152 |
| `final_answer` 2 MiB | 88.0 | 2.0 | 2,097,152 |
| `thinking` 5 MiB, `delta` | 445.5 | 3.6 | 5,242,880 |
| `thinking` 5 MiB, `auto` | 596.8 | 3.1 | 5,242,880 |
| `final_answer` 5 MiB | 367.8 | 3.9 | 5,242,880 |

## Failing-test evidence

The pre-fix `ConversationState` concatenates strings on every delta and exposes
no lazy buffer; running the new accumulator suite against that tree fails
because `streamTextAccumulator`/`materializationCount` do not exist and the
buffer assertions never hold. Reintroducing per-delta concatenation or a
materializing merge fails the zero-materialization assertions.

## Boundaries

- Never start, stop, or signal a live runtime or Test Home for this evidence;
  the suite and the standalone benchmark are in-process only.
- Benchmark artifacts and raw outputs live outside the repository; logs carry
  counts, lengths, and durations only, never message content.
