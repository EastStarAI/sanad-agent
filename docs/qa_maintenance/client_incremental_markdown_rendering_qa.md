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

- **Splitter (`markdown_block_splitter.dart`)**: finalized-line LF/CRLF/bare-CR
  scanner with verbatim slices. The conservative fast subset promotes only
  blank-closed top-level paragraphs, blank-terminated ATX headings, and closed
  fenced code blocks with finalized closing fences. Any unsafe or unproven
  construct (lists, quotes, indented code, HTML, thematic/setext/table syntax,
  reference/footnote forms) switches the row lineage to sticky whole-document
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
  `TextUtils.containsRtl(data)` fallback.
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
measurement has been run.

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

## Focused Verification

- `test/unit/utils/markdown_block_splitter_test.dart`: 15/15.
- `test/unit/widgets/markdown_block_cache_test.dart`: 18/18.
- `test/unit/bloc/auth_cubit_flow_test.dart`: 6/6.
- `test/widget/incremental_markdown_reuse_test.dart`: 1/1.
- `test/widget/incremental_markdown_work_test.dart`: 15/15; locked arm check
  with `--dart-define=SANAD_MARKDOWN_ARM=locked` (filtered test) 1/1.
- `test/widget/incremental_markdown_parity_test.dart`: 11/11.
- `test/widget/markdown_timeline_replay_test.dart`: 6/6.
- `test/widget/reasoning_event_tile_test.dart`: 6/6.
- G9 review-fix oracles cover NBSP fence closing, admitted tail/fallback
  retention, forced-parse pin isolation, completed/tail pin ownership, scope
  epoch fresh cache/handle with same-ID reset, theme builder invalidation,
  exact selection/clipboard parity (LTR-first/RTL-first, completed/tail and
  distinct-ID settle), separate semantics label/order parity, locked-arm probe
  parse/build counts, and canonical-read materialization accounting.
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
- File sizes: `home_screen.dart` 989, `event_tile.dart` 914,
  `incremental_markdown_body.dart` 692, `markdown_block_cache.dart` 514,
  `markdown_block_splitter.dart` 734, `app_markdown_renderer.dart` 211,
  `markdown_render_scope.dart` 114; `brain_activity_view.dart` untouched
  (1426/1426 allowlisted, never raised).

## Fallback and Work Accounting

Safe streaming fixtures parse/build each completed block once; re-pumps,
in-budget remounts, unchanged tail promotion, and exact settle add no eligible
completed-block parse/build work. Unsafe lineages report a sticky fallback
revision and reparse the whole document on each changing revision; changed,
truncated, oversized, and evicted final text miss and render exact parity
without stale text. No performance percentage or timing improvement is claimed
here: the measurement merge gate below is not yet run.

## Open Measurement Merge Gate (G8)

Status: **BLOCKED in the writer environment** — no operator-supplied read-only
DB copy, profile BEFORE/AFTER arms, or Test Home could be run here. This gate
remains unchecked and blocks merge until an operator supplies evidence. The
compile-time arm selector and assistant-only probe attribution are implemented;
no matched profile arm was run.

Arm commands (not run here):

- AFTER/incremental arm (default): run the profile client build/launch without
  setting `SANAD_MARKDOWN_ARM`; assistant rows use `MarkdownBlockBody`.
- BEFORE/locked arm: run the same profile command with
  `--dart-define=SANAD_MARKDOWN_ARM=locked`; the same `EventTile` assistant call
  site uses the locked `MarkdownBody` with the same scope probe and
  materialization/direction witnesses.
- Never set `SANAD_MARKDOWN_ARM` in release builds; release builds force the
  incremental arm. Probe attribution excludes static Markdown callers.

Required protocol:

1. Operator-supplied consistent **read-only** real DB copy isolated from
   Primary (`mode=ro&immutable=1`), immutable, hashed before and after, run in
   an isolated Test Home or disposable derivative; never `~/.sanad` or Primary;
   no outbound or paid provider; deterministic scripted provider with recorded
   chunk script, size, and cadence.
2. Matched profile-mode BEFORE/AFTER arms on one pinned SHA base (rebased `main`
   after #566/#570 plus T1 and T3; #528 identical on both sides), identical
   symmetric probes/markers, build, settings, and window.
3. Frozen workload: 100–400 retained events with mounted/visible counts
   reported separately; long safe multi-block workload, single huge tail,
   cross-document fallback, and short control; cold and warm; at least five
   paired counterbalanced runs with predeclared warm-up, exclusions, and
   tolerances.
4. Attribution witnesses for first/last chunk, final-answer apply/mount, first
   laid-out/painted frame with an on-screen terminal-row witness, and applied
   idle post-frame; report idle-only vs terminal-only vs shared frames, UI
   build+layout, raster, frame span/overrun against refresh budget, peak
   memory, paired samples/dispersion; declare weak host measured or UNMEASURED.
5. Gates: correctness/parity green; zero completed-prefix reparses/rebuilds on
   steady appends with fixed inputs; settle zero additional parses for eligible
   unchanged completed blocks under budget; fallback frequency and per-revision
   work reported; caps and pins never breached; material attributed-work
   reduction and repeatable streaming frame/over-budget improvement on the long
   safe workload without material short/settle regression; if residual linear
   layout dominates, report and withhold the performance claim. Publish only
   aggregate counts, digests, and timings.
