---
title: "Client Incremental Assistant Markdown Rendering QA"
description: "Contracts, symmetric work accounting, red-before evidence, focused verification, and the open measurement merge gate for assistant Markdown block rendering."
---

# Client Incremental Assistant Markdown Rendering QA

## Scope and Contracts

Assistant surfaces (`EventKind.thinking` and `EventKind.finalAnswer`) enter the
single application-owned `AppMarkdownRenderer` boundary. Static callers keep the
locked single-document `MarkdownBody` path; assistant rows enable block mode
(`MarkdownBlockBody`) so completed blocks are parsed and built once, the trailing
block renders live Markdown, and the distinct-ID settle handoff reuses the
conversation-scoped parse cache. A single compile-time, default-off arm selector
(`useLockedMarkdownArm` in `markdown_render_arm.dart`,
`--dart-define=SANAD_MARKDOWN_ARM=locked`, ignored in release builds) switches
the same `EventTile` assistant call site to the locked renderer for the BEFORE
measurement arm. Probe attribution covers assistant rows only; static Markdown
callers do not attach the probe.

- **Splitter (`markdown_block_splitter.dart`, `markdown_line_safety.dart`)**:
  finalized-line LF/CRLF/bare-CR scanner with verbatim slices; the line-safety
  owner classifies unsafe lines and block boundaries. The conservative fast
  subset promotes blank-closed top-level paragraphs (including setext
  underlines kept in paragraph context), blank-terminated ATX headings,
  thematic breaks, lists, closed fenced code blocks with finalized closing
  fences (fence content and partial trailing fence lines never trigger unsafe
  rules), inline HTML/autolinks inside one block unless a multi-block HTML
  opener starts the line, and contiguous pipe table runs bounded by blank
  lines as one block. Reference/footnote forms, blockquotes, indented code,
  multi-block HTML openers, and list/container fence transitions whose
  ownership is unproven switch the row lineage to sticky whole-document
  fallback. Inline code is masked during inline safety checks; complete
  same-line inline links/images are allowed. Parse source strips one trailing
  line terminator so tail promotion keeps a stable parse key.
- **Parse cache (`markdown_block_cache.dart`)**: exact source plus parser-config
  fingerprint lookup verified after hash bucketing, bounded by source characters
  and AST node count, LRU eviction, active-row completed/tail-independent pins,
  settle grace pins, forced parses isolated from shared pinned or settling
  entries, oversize and budget bypass, only admitted tails indexed in tail
  slots, fixed-size integer eviction metadata, obsolete fallback disposal on
  replacement, miss-reason accounting, and protected ASTs cloned before
  `MarkdownBuilder.build`.
- **Render scope (`markdown_render_scope.dart`, `home_screen.dart`)**: a
  conversation-scoped owned cache around `BrainActivityView` keyed by presented
  device id, session id, `historyOpenRevision`, and the `AuthCubit` ownership
  generation (incremented on authenticated session establishment, not credit
  refresh). A scope epoch change publishes a fresh owned cache/handle and
  notifies mounted consumers so row entries reset without changing the timeline
  key or resetting scroll; disposal clears it.
- **Renderer (`incremental_markdown_body.dart`, `app_markdown_renderer.dart`,
  `event_tile.dart`)**: public `MarkdownBuilder`/delegate with package-matching
  `formatText`, latest-callback link recognizers with disposal, effective
  style-sheet merge (`MarkdownStyleSheet.fromTheme` + ambient `TextScaler` +
  custom style), `fitContent: true`, baseline list alignment, `softLineBreak:
  false`, `selectable: false` under the single outer `SelectionArea`, one block
  spacing gap only between rendered block widgets, per-occurrence
  `(generation, startLine)` keys, and a stable wrapper so single-block rows do
  not remount when a tail appears. A probe-attached locked `MarkdownBody` arm
  hooks the package parse and builder execution sites; materialization is
  accounted at the `EventTile` canonical `event.text` read per revision. The
  same assistant call site selects the locked arm when
  `SANAD_MARKDOWN_ARM=locked` is compiled into a non-release measurement build,
  preserving the scope probe and materialization/direction witnesses on both
  arms; static Markdown callers keep the locked path without attaching the
  probe. The locked builder consumes the row-owned
  `containsRtl ?? TextUtils.containsRtl(data)` predicate so the BEFORE arm
  performs no uncounted extra direction scan while static callers retain the
  `TextUtils.containsRtl(data)` fallback. There is no Home-side probe define or
  finished-row trace emission; tests and the standalone profile benchmark attach
  a `MarkdownRenderProbe` directly to `MarkdownRenderScope`.
- **Whole-message bidi and build signature**: `MarkdownMessageBidi` memoizes the
  exact whole-message direction/RTL predicate in the owning row. Direction/RTL
  is a render invalidation, not a parse invalidation: a late Arabic tail flips
  earlier English inline code from the chip `WidgetSpan` to the bidi-safe
  `TextSpan` without reparse. Effective `ThemeData`, style/theme, `TextScaler`,
  effective width, RTL, ambient `Directionality`, locale, builder
  configuration, effective `DefaultTextStyle`, and `isFinal` changes rebuild
  children from cached ASTs.
- **T3 append proof**: only an identical non-null stream buffer with the same or
  newer fixed end is treated as append; plain text, different buffers, older
  views, and replacement modes bump the row generation and force a fresh parse.

## Symmetric Work Probe

`MarkdownRenderProbe` counts work at equivalent execution sites in both arms:
the incremental block arm counts each parse/build at its block or fallback site,
while the probe-attached locked `MarkdownBody` arm subclass counts the package
`document.parseLines` and `MarkdownBuilder.build` sites. Counts are attributed
to assistant rows only; static Markdown callers (tool/file/skill/static
`EventTile` content) do not attach the probe. Parse calls and source units,
builder calls, completed-block builds, tail builds, canonical `EventTile`
text-read materialization reads, direction scans, fallback revisions,
promotions, cache hits and misses with reasons, and per-occurrence builds are
counter-only; no production bypass exists for tests and no matched profile
measurement has been run. Tests and the standalone G8 profile benchmark attach
the probe directly to `MarkdownRenderScope`; there is no Home probe define or
finished-row trace emission after the Re-check 4 removal. Static Markdown
callers remain unattached.

## Red-Before Evidence (G1)

Tests were committed and run against the pre-fix base before implementation:

- Executable behavioral red: `test/widget/incremental_markdown_reuse_test.dart`
  — `completed block must not rebuild when only the tail grows` (line 67).
- API-missing compile red: `test/unit/utils/markdown_block_splitter_test.dart`
  — `Error: Couldn't find constructor 'MarkdownParserConfig'` and
  `Method not found: 'parseMarkdownSource'`.

## Red-Before Evidence (G9 Review Fixes)

- Fence boundary: `markdown_block_splitter_test.dart:270` failed on the
  `\u00a0` closing-fence prefix (expected `b` in `pre/code`, actual outside).
- Cache/pins/scope: `markdown_block_cache_test.dart:192` tail slot count 1 vs 0;
  `incremental_markdown_work_test.dart:703` retained fallback entries 2 vs 1;
  `markdown_block_cache_test.dart:336` forced parse lost a shared pinned entry;
  `markdown_block_cache_test.dart:633` scope epoch reused cache identity;
  `incremental_markdown_work_test.dart:716` duplicate completed pin lost on tail
  replacement (1 vs 0); `auth_cubit_flow_test.dart:37` ownership generation
  missing.
- Theme signature: `incremental_markdown_parity_test.dart:478` builder-consumed
  `tertiaryContainer` change retained the stale `THEME_*` text.
- Probe instrumentation: `incremental_markdown_work_test.dart:770` locked arm
  parse count 0 vs 1; `incremental_markdown_work_test.dart:811` splitter
  consumption recorded 1 materialization read vs 0 from non-canonical use.
- Selection/clipboard/semantics oracle was oracle-only; no production
  divergence was found (green after adding the exact oracles).
- Re-check 2/fence Unicode: `markdown_block_splitter_test.dart:271` U+2028
  prefix signature diverged; `:327` Unicode whitespace/separator property
  oracle diverged. Approach: reject tilde info containing `\n`, `\r`, U+2028,
  or U+2029 per the pinned fence regex while keeping NBSP valid.
- Re-check 4/outgoing injected cache: `markdown_block_cache_test.dart:685`
  expected outgoing injected cache A entryCount 0 after epoch replacement with
  B, got 2.
- Re-check 6/settle oracle was oracle-only (no red-before line); parameterized
  for LTR-first and RTL-first fixtures across distinct-ID settle.
- Re-check 1/arm enablement and attribution:
  `incremental_markdown_work_test.dart:817` with
  `SANAD_MARKDOWN_ARM=locked` expected the assistant call site to render a
  locked `MarkdownBody`, found none; `:874` static Markdown under the scope
  probe expected parseCalls 0, got 1; `:909` assistant beside static Markdown
  expected parseCalls 1, got 2.
- Re-check 2 item 1/locked direction predicate:
  `incremental_markdown_work_test.dart:862` locked arm with row-owned
  `containsRtl: true` expected no inline-code chip (`find.text('code')`
  findsNothing), found 1 because the locked builder rescanned
  `TextUtils.containsRtl(data)`.
- Re-check 4 removal: the in-app finished-row trace instrumentation
  (`marker=markdown.row`, completion witness, sample tracker, Home probe
  define/wiring, and their tests) was removed under Owner decision D9; those
  prior red-before tests are deleted and no red-before line applies to removal.

## Focused Verification

- `test/unit/utils/markdown_block_splitter_test.dart`: 15/15.
- `test/unit/widgets/markdown_block_cache_test.dart`: 18/18.
- `test/unit/bloc/auth_cubit_flow_test.dart`: 6/6.
- `test/widget/incremental_markdown_reuse_test.dart`: 1/1.
- `test/widget/incremental_markdown_work_test.dart`: 19/19 (includes the
  red-first synthetic Arabic paragraphs/headings/lists/fenced-block stream at
  40-char chunks and the four-case fenced-content/thematic-setext/inline-HTML/
  pipe-table stream staying incremental with empty fallback histogram and
  baseline parity, plus the Re-check 8 list-container fence fixture reporting
  `list_container_transition` with baseline parity); locked arm check with
  `--dart-define=SANAD_MARKDOWN_ARM=locked` (filtered test) 1/1.
- `test/unit/utils/markdown_block_splitter_test.dart`: 19/19 (safe list/heading/
  fence/paragraph/thematic/setext/inline-HTML/pipe-table/fenced-content/fenced-
  reference-definition fixtures match baseline at every prefix and bounded
  partition via the shared `markdown_parity_oracle.dart` comparator; unsafe
  cross-document, outside-fence reference-definition, multi-block HTML, and
  list-container fence fixtures stay sticky fallback with every-prefix baseline
  parity; synthetic Arabic stream test included).
- `test/widget/incremental_markdown_parity_test.dart`: 11/11.
- `test/widget/incremental_markdown_reuse_test.dart`: 1/1.
- `test/widget/home_keyboard_dismiss_wiring_test.dart`: 7/7 (Home probe
  instrumentation test removed with the in-app finished-row trace removal).
- `test/widget/markdown_timeline_replay_test.dart`: 6/6.
- `test/widget/reasoning_event_tile_test.dart`: 6/6.
- G9 review-fix oracles cover NBSP fence closing, admitted tail/fallback
  retention, forced-parse pin isolation, completed/tail pin ownership, scope
  epoch fresh cache/handle with same-ID reset, theme builder invalidation,
  exact selection/clipboard parity (LTR-first/RTL-first, completed/tail and
  distinct-ID settle), separate semantics label/order parity, locked-arm probe
  parse/build counts, and canonical-read materialization accounting.
- `test/unit/conversations/markdown_perf_harness_test.dart`: 10/10 (standalone
  profile harness fixture validation, allowlisted workload labels, offline
  network-media rejection on every rendered chunk prefix including prefix-only
  reference images, separate frame aggregates, cadence tolerance/pacing
  eligibility, row rect visibility, scroll mode parsing, per-pass `scroll_work`
  validation, v3 summary schema coverage, shared prefix-parity oracle counts
  and no-text summary checks, and first-mismatch tracker/nonzero failure
  behavior).
- Local-only real-fixture parity mode run (2026-12-17): 1308 chunk prefixes
  checked, 0 mismatches, summary `mode: "parity"` with no fixture text or path;
  see the G8 command in `docs/plans/tasks/530-incremental-markdown-rendering.md`.
- `test/widget/markdown_perf_timeline_host_test.dart`: 2/2 (host follow-tail
  activation/reveal jumps over overflowing streamed updates using the shared
  `ConversationTailFollow`; static mode keeps offset and jump count at zero).
- Regression files (one file per process): `markdown_code_direction_test.dart`
  10/10, `message_body_inspection_test.dart` 3/3,
  `user_message_tile_test.dart` 27/27, `pending_steer_event_tile_test.dart`
  6/6, `message_edit_event_tile_test.dart` 12/12,
  `conversation_fork_event_tile_test.dart` 6/6,
  `composer_tap_outside_focus_test.dart` 24/24,
  `brain_activity_view_scroll_test.dart` 37/37,
  `conversation_state_stream_accumulator_test.dart` 23/23,
  `turn_replay_projection_test.dart` 11/11,
  `device_conversation_event_handler_test.dart` 45/45,
  `file_size_ratchet_guard_test.dart` 3/3,
  `home_keyboard_dismiss_wiring_test.dart` 7/7.
- Manifest/lock: `pubspec.lock` diff is classification-only
  (`markdown` transitive -> direct main).
- File sizes: `home_screen.dart` 987, `event_tile.dart` 914,
  `incremental_markdown_body.dart` 694,   `markdown_block_cache.dart` 514,
  `markdown_block_splitter.dart` 639, `markdown_line_safety.dart` 386,
  `app_markdown_renderer.dart` 218,
  `markdown_render_scope.dart` 118, `markdown_render_probe.dart` 84,
  `conversation_tail_follow.dart` 144, `conversation_timeline_geometry.dart`
  37; `brain_activity_view.dart` 1424 lines after D10's cohesive follow/geometry
  extraction, inside its unchanged 1426 allowlist entry (never raised).

## Fallback and Work Accounting

Safe streaming fixtures parse/build each completed block once; re-pumps,
in-budget remounts, unchanged tail promotion, and exact settle add no eligible
completed-block parse/build work. Safe top-level paragraphs (including setext
underlines in paragraph context), ATX headings, thematic breaks, lists
(tight/loose/nested/indented continuations, whose parse sources retain
trailing blank-line semantics), closed fenced blocks (content
skips unsafe rules), inline HTML/autolinks inside one block, and contiguous
pipe table runs bounded by blank lines stay incremental; cross-document
references/footnotes and unproven structural constructs (blockquotes,
multi-block HTML openers, indented code, list/container fence transitions,
and paragraph/setext/list boundaries where a `-` setext underline can
participate in list parsing) keep sticky whole-document fallback. Every fallback revision records a bounded
per-rule reason in `MarkdownRenderProbe.fallbackReasons`, emitted as
`fallback_reasons` in the benchmark probe/settle_work summaries. The synthetic
Arabic structure regression (red-first) moved from `{list_marker: 9}` before
the fix to `{}` after. The real-fixture rules regression moved its four-case
40-char synthetic stream from `{html_or_autolink: 6, thematic_or_setext: 2,
table_or_pipe: 2}` (10 fallback revisions) to `{}` (0); the unproven
list-container fence fixture intentionally moves from `{}` (0) to
`{list_container_transition: 2}` with sticky baseline parity. Counter
semantics: `probe` is the delta from pass start through terminal settle while
`settle_work` is the delta from before the terminal settle frame through
settle; `recordFallbackRevision` increments `fallback_revisions` and
`fallback_reasons[reason]` together, so the reasons sum equals
`fallback_revisions` within each object. In `530-smoke3/after.json` the
long-safe streaming probe passes carry matching 36/36 and 240/240
`reference_or_shortcut` counts (total 552 = 552); their `settle_work` deltas
are 0/{} because the complete final document takes the incremental path (the
streaming fallback came from an inline-code span split across a chunk
boundary). The cross-document fixture's `[x]:` lines are inside fenced code
blocks, so those literal code strings are not reference definitions; reference
definitions outside fenced code still force sticky `reference_definition`
fallback (covered by the splitter oracle's fenced-safe and outside-fence
fixtures). The local-only parity mode in `markdown_parity_oracle.dart` compares
incremental-vs-locked AST signatures for every workload chunk prefix, emits
only counts and first-mismatch workload/chunk index/reason (no text) in a
`mode: "parity"` summary, and fails the run on nonzero mismatches. Local
real-fixture parity run: 1308 prefixes, 0 mismatches. Re-check 9 added
both every-prefix oracle fixtures: `Title\n-\n- a\n\n` takes sticky
`setext_list_boundary` fallback when its ambiguous `-` underline would split
from an interrupting list boundary, and `- item\nTitle\n-\n\n` keeps its
loose-list trailing blank line in the list parse source; both match baseline
at every prefix. Re-check 10 extended the guard across blank separators:
`Title\n-\n\n- a\n\n` and `Title\n-\n\n-` keep the blank-committed
paragraph safe until a following list marker would split the locked parser's
list, then take sticky `setext_list_boundary` fallback; non-list boundaries
clear the pending ambiguity, preserving existing safe setext commits.
Unsafe lineages report a
sticky fallback revision and reparse the whole document on each changing
revision; changed, truncated, oversized, and evicted final text miss and render
exact parity without stale text. No performance percentage or timing
improvement is claimed here: the measurement merge gate below is not yet run.

## Open Measurement Merge Gate (G8)

Status: **UNCHECKED** — Owner decision D9 (2026-12-17) replaces the live-runtime
procedure with a standalone Flutter profile-mode benchmark. Owner decision D11
(2026-12-17, locked) time-boxes T5: this is the last implementation turn, then
the coordinator runs ONE matched real-fixture series; PR #625 merges only if
real-data parity mismatches = 0 AND over-budget frames drop ≥30 % (or a clear
high-percentile frame-time drop) AND the owner's TH1 epic test passes;
otherwise PR #625 is closed and the lesson recorded, with no new splitter rules
beyond this turn. It drives the real
conversation timeline (the actual assistant row widget path in `event_tile.dart`
inside the real `MarkdownRenderScope`/cache) from a synthetic fixed-cadence chunk
script; both arms run on one SHA via the compile-time `SANAD_MARKDOWN_ARM`
define; there is no live Agent, provider, or network. Metrics: UI build and
raster time per frame, frames over refresh budget, frame span, completed-block
parse/build counts, settle work, peak memory; ≥5 paired counterbalanced runs with
predeclared warm-up/exclusions. The in-app finished-row trace instrumentation was
removed by Re-check 4 item 15. Harness attribution and external-fixture
safeguards were hardened under G9 items 18–19 (schema v2) and D10/item 21
(schema `sanad.markdown_bench.v3`): measured mounted/visible rows within the
visible content area, separate streaming and terminal settle frame aggregates,
run-level cadence pacing/missed deadlines under a predeclared 5,000 µs
tolerance, allowlisted workload enum output, offline rejection of network-backed
media before rendering, follow-tail as the default/primary mode using the
shared `ConversationTailFollow` helper (static opt-in only), real conversation
geometry/theme/default text scale, per-pass `scroll_work` (`mode`, `jumps`),
and the per-reason `fallback_reasons` histogram in `probe`/`settle_work`
(item 22). The G8 blocking fallback gate reproduced the real-content
Arabic/headings/lists/fenced fallback with a red-first synthetic 40-char stream
(`{list_marker: 9}` before the splitter fix, `{}` after; finalized blocks stay
incremental; cross-document fallback preserved). Item 23 refined the remaining
real-fixture constructs: fenced-content/thematic-setext/inline-HTML/pipe-table
synthetic cases moved from `{html_or_autolink: 6, thematic_or_setext: 2,
table_or_pipe: 2}` to `{}`, while the Re-check 8 list-container fence fixture
falls back as `{list_container_transition: 2}` and keeps baseline parity. Item
24 adds the local-only real-data prefix parity mode (same fixture define plus
`--dart-define=SANAD_MD_BENCH_PARITY=true`), compares every workload chunk
prefix through the shared `markdown_parity_oracle.dart`, writes only counts and
first-mismatch workload/index/reason in a `mode: "parity"` summary, and fails
nonzero mismatches; a local real-fixture run checked 1308 prefixes with 0
mismatches. See the task G8 section for the exact command.
A short synthetic smoke ran once per arm on macOS after D10 in default
follow-tail mode (valid v3 summaries under the ignored build output; no
performance numbers inspected or quoted), and no full paired measurement has
been run. G8 remains open/unchecked until the coordinator runs the full matched
measurement with the real fixture.

Harness: `client/integration_test/perf/markdown_perf_benchmark_test.dart`
(profile target) + `markdown_perf_benchmark_driver.dart` (`flutter drive`
driver) mount the real `MarkdownPerfTimelineHost` (`MaterialApp` with the real
default theme -> `MarkdownRenderScope` -> `CustomScrollView` -> actual
`EventTile` assistant path) in the real conversation pane/column geometry:
default macOS 1400×900 window minus pinned 300 px sidebar and 10 px resize
handle = 1090×900 pane, centered 780 px column
(`SidebarBreakpoints.maxConversationWidth` via `ConversationTimelineGeometry`),
8 px outer + 8 px
sliver horizontal padding, 48 px top inset, and 152 px bottom inset (default
140 px composer + 12 px gap), giving a 700 px-high visible content area; theme
is default `AppearanceState` dark/Cairo/blue via `AppThemes.themeForStyle`,
text scale is default `AppFontSizeScale.normal` (`TextScaler.linear(1.0)`), and
`EventTile` keeps its real padding. Default/primary scroll mode is FOLLOW-TAIL
reusing `ConversationTailFollow` extracted from `BrainActivityView` (same
threshold/boundary activation/minimal reveal jump and per-pass jump count);
static mode is selectable only via
`--dart-define=SANAD_MD_BENCH_SCROLL_MODE=static`. The harness drives each
fixture answer through running `EventKind.thinking` `StreamTextView` chunks at
`cadenceMs` and then a distinct-ID `EventKind.finalAnswer` done settle, captures
each update frame plus any follow-scroll frame in `streaming_frames`, captures
the settle frame plus any follow-scroll frame in `terminal_frame`, records
per-deadline lateness, measures actual mounted rows and rows intersecting the
visible content area, reports per-pass `scroll_work` (`mode`, `jumps`), and runs
each answer cold (fresh scope/cache) and warm (same scope/cache retained, new
row). No Agent, provider, or network is used.

Fixture format: absolute JSON path via
`--dart-define=SANAD_MD_BENCH_FIXTURE=<abs path>`; a non-empty list of answer
objects `{"workload": "<allowlisted id>", "cadenceMs": <positive int>,
"chunks": ["<chunk string>", ...]}`. `workload` (or `name`) must be one of the
allowlisted frozen ids `long_safe_multiblock`, `single_huge_tail`,
`cross_document_fallback`, `short_control` (omitted labels default to the
canonical enum by answer index up to four); unknown or non-string labels are
rejected and raw labels never enter summaries. Output uses the enum
`workload` plus numeric `workload_index`. Before playback, every rendered chunk
prefix of each answer is rejected if it yields a network-backed Markdown image
or raw HTML `<img>` targeting `http://`, `https://`, or protocol-relative URLs
(including prefix-only images later invalidated by a following chunk); passive
hyperlinks remain allowed. Committed synthetic fixture:
`client/integration_test/perf/fixtures/synthetic_markdown_benchmark.json` with
`long_safe_multiblock`, `single_huge_tail`, `cross_document_fallback`, and
`short_control`. No private/real content is committed.

Exact commands (from `client/`; `-d macos` or the matched device;
`SANAD_MD_BENCH_SUMMARY` is the required per-run JSON output path). On macOS 27
/ Xcode 27 with Rust 1.92, prefix with `CARGO_PROFILE_RELEASE_STRIP=none` so
Cargokit's `super_native_extensions` release build does not produce stripped
Rust proc-macro dylibs that dyld rejects (`mis-aligned LINKEDIT string pool`):

- AFTER/incremental arm:
  ```
  CARGO_PROFILE_RELEASE_STRIP=none \
  SANAD_MD_BENCH_SUMMARY="$PWD/build/markdown-bench/after-1.json" \
  fvm flutter drive --profile -d macos \
    --target=integration_test/perf/markdown_perf_benchmark_test.dart \
    --driver=integration_test/perf/markdown_perf_benchmark_driver.dart \
    --dart-define=SANAD_MD_BENCH_FIXTURE="$PWD/integration_test/perf/fixtures/synthetic_markdown_benchmark.json"
  ```
- BEFORE/locked arm: same command with
  `SANAD_MD_BENCH_SUMMARY="$PWD/build/markdown-bench/before-1.json"` and
  `--dart-define=SANAD_MARKDOWN_ARM=locked` added.
- Static secondary mode: append
  `--dart-define=SANAD_MD_BENCH_SCROLL_MODE=static` to either command; omitted
  define means default follow-tail.

The driver writes aggregates-only JSON (`schema` `sanad.markdown_bench.v3`,
`arm`, `scroll_mode`, `refresh_budget_us`, top-level `pacing`,
`peak_memory_bytes`, and per cold/warm pass `workload` enum, `workload_index`,
`cache_state`, `cadence_ms`, `chunk_count`, `rows` `{mounted, visible}` where
visible intersects the visible content area, `scroll_work` `{mode, jumps}`,
separate `streaming_frames` and `terminal_frame` aggregates with
`over_budget_frames`, `pacing` fields, `probe` counters and `fallback_reasons`
histogram, and `settle_work` counters/histogram); no content, paths, or raw
ids. Both arms use the identical helper,
geometry, theme, text scale, and scroll mode. Pacing
rule (identical both arms): streaming chunk `i` deadline is `i * cadenceMs`,
settle deadline is `chunks.length * cadenceMs`, lateness is non-negative
delivery delay in microseconds, and a deadline is missed when lateness exceeds
`5,000 µs`; any pass/run with `missed_deadlines > 0` (`eligible=false`) is
pacing-invalid and excluded/repeated, while rejected-run counts per arm
(attempted, accepted, pacing-ineligible, failed/invalid) are retained and
reported alongside accepted runs so renderer-induced deadline misses cannot be
hidden by repetition. Coordinator protocol: one discarded warm-up per arm, ≥5
paired counterbalanced runs per arm on one SHA with identical window/fixture
and predeclared exclusions (failed/invalid summary, wrong arm, non-profile,
pacing-ineligible); writer runs only the synthetic smoke, not the matched
series. Smoke record: the pre-hardening G9 item 17 run produced `v1` summaries
under `client/build/markdown-bench/`; the D10/item 21 short synthetic smoke ran
once per arm on macOS after hardening in default follow-tail mode and wrote
valid `v3` summaries (`after-1.json`, `before-1.json`, schema
`sanad.markdown_bench.v3`, `scroll_mode: follow`, per-pass `scroll_work`),
with no performance values inspected or quoted. No full matched measurement has
been run; G8 stays unchecked.

## Smooth streamed reveal and continuous follow-tail (#638)

The #638 presentation delta layers a paced reveal and bounded pixel follower on
top of the same #530 renderer/harness. The harness adds an instrumented
smoothness summary (`schema: sanad.markdown_bench.smoothness.v1`) and bumps the
run summary to `sanad.markdown_bench.v4` only when a smoothness summary is
attached. Every rendered streaming frame is sampled after paint so a post-frame
offset correction is attributed to the displaying frame. Reported fields:
`rendered_prefix_commits`, `streaming_rendered_prefix_commits`,
`terminal_rendered_prefix_commits`, `max_prefix_commits_per_frame`,
`successive_offsets` (`max_step_px`, `steady_max_step_px`,
`nonzero_motion_frames`, `nonzero_motion_coverage`,
`discontinuities_over_24px`, `discontinuities_per_second`,
`discontinuity_denominator_seconds`), `backlog_units`,
`arrival_to_visible_lag_us`, `preflush_revealed_fraction`,
`first_terminal_parity`, `terminal_flush`, and `follow`
(`converged`, `final_residual_px`, `follow_frames`). D3 whole-block release is
retired, so `structural_releases` is only a documented deprecated v4
compatibility key reporting `deprecated: true`, `total: 0`, and `frames: 0`.
Strict validation rejects
absent samples, disabled follow in follow mode, delayed-until-settle reveal,
missed cadence, multiple prefix commits in one frame, non-converged follow, and
missing first-terminal parity. Static mode zeros only follow-owned metrics.

Measure procedure (owner/coordinator, from `client/`): use the same exact
commands above on the disposable #625 BEFORE arm and the #638 AFTER arm with
identical fixture/cadence, viewport/text scale/refresh, default follow mode,
cold/warm passes, and run order; record actual frame samples across the whole
first-delivery→settle window. The documented profile entry point mounts the
host with `streamReveal: !useLockedMarkdownArm`, starts a
`MarkdownSmoothnessSampler` per pass, samples actual rendered frames through
`MarkdownPerfTimelineHostState.captureSmoothnessFrame` after each frame pump
(including the cadence window), validates every pass through
`buildMarkdownSmoothnessSummary`, and attaches the aggregate smoothness summary
to the v4 run summary; the BEFORE/locked arm uses the same sampler with paced
reveal disabled. No performance values may be quoted before the matched series
is run.

D6/G11 follow update: `ConversationTailFollow` advances with a time-based smoothed
tail-growth velocity (1500 ms time constant) plus a bounded proportional
residual correction (2.5/s), capped at `12` logical px per frame, and the new-agent
follow animation scales its duration with distance (`1000` px/s, `120–900 ms`).
In reveal mode the benchmark host drives that same bounded follower with
residual frame scheduling instead of a direct reveal jump, and a sampler's
first frame (`passStart`) is excluded from aggregated step metrics so a
pass-reset scroll transition is not reported as a discontinuity. Synthetic
overflow harness measurements (not the matched profile series) compare the
pre-D6 follower and the D6 follower in the same cold/warm harness passes.

Focused verification matrix (one process per file, from `client/`):
`fvm flutter test test/unit/models/stream_text_accumulator_test.dart`,
`test/unit/utils/stream_reveal_buffer_test.dart`,
`test/widget/streamed_markdown_reveal_test.dart`,
`test/widget/conversation_follow_continuous_test.dart`,
`test/widget/brain_activity_view_scroll_test.dart`,
`test/widget/reasoning_event_tile_test.dart`,
`test/widget/incremental_markdown_parity_test.dart`,
`test/widget/incremental_markdown_reuse_test.dart`,
`test/widget/incremental_markdown_work_test.dart`,
`test/widget/markdown_timeline_replay_test.dart`,
`test/unit/conversations/markdown_perf_harness_test.dart`,
`test/widget/markdown_perf_timeline_host_test.dart`, and
`test/guards/file_size_ratchet_guard_test.dart`.
