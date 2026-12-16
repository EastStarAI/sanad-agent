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
| Appending deltas is linear work | `client/test/unit/stores/conversation_state_stream_accumulator_test.dart` — *2 MiB in 4 KiB deltas accumulates linearly and byte-identically in every mode* | 2 MiB of 4 KiB deltas extends one shared append-only buffer with zero materializations in `delta`/`auto` modes and completes inside the bounded time guard; `snapshot` mode uses the latest plain replacement |
| Published events stay immutable | same file — *thinking/reasoning/finalAnswer: prior publication preserves its text*, *snapshot/auto: replacement is not retroactive*, *an old revision first read after append returns its own text*, *metadata-only copyWith shares only a fixed revision* | a held previous state row and its metadata-only copy keep their pre-append text after a newer chunk arrives; old revisions first read after an append return their own text; replacements and cumulative `auto` snapshots never rewrite an older view |
| Lazy materialization and caching | same file — *materializes only on read and caches the flat prefix*, *replace starts a fresh plain view even at the same length*, *empty append keeps the same view and cached string*, *reading the latest view folds segments for later joins* | `materialize()` builds the string only on the first read, repeated reads of the latest view return the identical cached string, an empty append keeps the view and cache, and reading the latest view folds its segments into one flat segment for later joins. Caching is **latest-end** only: reading an older held view may rebuild its prefix from the cached latest text or segments and can retain the whole shared generation until replacement |
| Internal merge never reads text | same file — *appending deltas never materializes until a consumer reads text*, *final answer deltas stay lazy until read*, *auto mode equality and prefix checks do not materialize*, *appending from an older view starts a fresh buffer* | `ConversationState.apply` leaves `materializationCount` at zero, the first read materializes once, `equalsText`/`isPrefixOf` scan segments without materializing, and appending from an older view starts a fresh buffer |
| Byte-identical merge semantics | same file — *every mode matches the historical string merge sequence*, *snapshot adoption replaces exactly, including empty snapshots* | `delta`/`snapshot`/`auto` outputs match the historical string oracle for empty, duplicate, cumulative-prefix, and non-prefix inputs; `isSnapshot` replaces exactly, including clearing with an empty snapshot (reducer parity; the existing transport path may drop an explicit empty snapshot before the reducer) |
| Finalize and terminal paths | same file — *finalize keeps accumulated text on empty and replaces on non-empty*, *final answer appends while running and finalizes without double append* | done events with empty text retain the accumulated text, done events with text replace it, running final answers append once, and a previous running event keeps its old status/text after completion |
| Independent streams and step completion | same file — *thinking and final answer streams keep independent accumulators*, *completing a thinking step preserves its lazy accumulator* | separate kinds own separate buffers, a tool call completing a thought keeps its accumulator without materializing, and the previous running thought keeps its old status/text |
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

Method: standalone single-run Dart JIT scripts (`fvm dart --packages=.dart_tool/package_config.json`)
applying 4 KiB deltas to one `ConversationState` and timing the reducer/read
workload only (chunk generation excluded). These are single-run JIT samples,
not Flutter frame or memory measurements; they support the append-only and
periodic-read direction and do not establish a stable every-append speedup.
BEFORE is the pre-fix string concatenation on `origin/main`; AFTER is the
buffer-backed immutable-view accumulator.

Method per script:

- **Append-only arm** (`bench_529.dart`): 256 KiB warm-up, then one measured
  run per cell; validates head, tail, and final length.
- **Periodic-read arm** (`bench_529_reads.dart`): 64 KiB warm-up, then one
  measured run per cell; validates head and final length only.

### Append-only path (final text read once)

| Case | BEFORE ms | AFTER ms | Final chars |
| --- | ---: | ---: | ---: |
| `thinking` 2 MiB, `delta` | 136.7 | 1.1 | 2,097,152 |
| `thinking` 2 MiB, `auto` | 114.2 | 1.3 | 2,097,152 |
| `final_answer` 2 MiB | 90.4 | 1.0 | 2,097,152 |
| `thinking` 5 MiB, `delta` | 486.0 | 3.1 | 5,242,880 |
| `thinking` 5 MiB, `auto` | 569.4 | 2.5 | 5,242,880 |
| `final_answer` 5 MiB | 529.8 | 2.7 | 5,242,880 |

### Periodic-read paths (where a changed frame reads the full row text)

The accumulator only bounds append work and repeated reads at the latest
revision. When a consumer reads the row after a nonempty append, that read
joins the current text in O(L), so one read per delta still totals O(L²) join
work across the answer. Compaction folds segments into one flat segment on a
latest-end read, keeping the next join to the flat prefix plus new segments.
Caching is latest-end only: reading an older held view can rebuild its prefix
and retains the shared generation (including newer content) until replacement.
The normal render path reads the current row. Removing the per-frame
full-string materialization/render cost needs an incremental or block-cached
renderer (epic T5), not this accumulator.

| Case | BEFORE ms | AFTER ms | Final chars |
| --- | ---: | ---: | ---: |
| `thinking` 2 MiB `delta`, read per 64 chunks | 76.4 | 2.0 | 2,097,152 |
| `thinking` 2 MiB `delta`, read every append | 92.4 | 79.8 | 2,097,152 |
| `thinking` 5 MiB `delta`, read per 64 chunks | 462.5 | 9.3 | 5,242,880 |
| `thinking` 5 MiB `delta`, read every append | 582.8 | 383.6 | 5,242,880 |
| `thinking` 5 MiB `auto`, read every append | 515.6 | 412.2 | 5,242,880 |
| `final_answer` 5 MiB, read every append | 555.4 | 378.5 | 5,242,880 |
| 1 MiB in 256 B `delta`, read every append | 396.8 | 353.4 | 1,048,576 |

Reading once per append is the adversarial stress arm; a frame-coalesced
renderer reads once per frame, which this PR does not change. Empty finalize
and tool-step completion can keep the lazy view on a completed row; settled-row
storage release and historical-view caching are follow-ups.

## Failing-test evidence

Revision record for the publication-immutability probe: the reviewer's
five-case probe passed on the pre-PR merge base (`81f99120`), failed on the
first PR head (`4c3295e1`) because published events changed text after later
chunks, and passes on `bd548aeb` after the immutable-view fix. The in-tree
seven-case immutability group likewise failed on `4c3295e1` before the fix
(`previous.messages.single.text` became `ABC` after the third chunk) and passes
on `bd548aeb`. The revised six-file focused suite passes **121** tests on
`bd548aeb`.

The initial accumulator test file could not load against pre-fix `origin/main`
because `streamTextAccumulator`/`materializationCount` did not exist; that is a
missing-API failure, not a direct test of quadratic work. The revised large
test asserts shared buffer identity and zero joins while appending, which is
stronger than the former time guard alone but still would not catch arbitrary
uncounted eager copying inside that same buffer. Reintroducing per-delta
concatenation or a materializing merge fails the zero-materialization
assertions.

## Boundaries

- Never start, stop, or signal a live runtime or Test Home for this evidence;
  the suite and the standalone benchmark are in-process only.
- Benchmark artifacts and raw outputs live outside the repository; logs carry
  counts, lengths, and durations only, never message content.
