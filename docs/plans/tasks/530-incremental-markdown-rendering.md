# 530 — Incremental Assistant Markdown Rendering (Epic #526 T5)

Status: G0–G7 and G9 review fixes complete; G8 is a standalone profile benchmark smoke-proved on macOS and pending the coordinator's matched measurement (unchecked, merge withheld).

## Goal

Streaming and settled assistant Markdown (`EventKind.thinking` and
`EventKind.finalAnswer`) render through one application-owned boundary using
live Markdown for the trailing block, once-parsed/reused completed blocks, and
a bounded conversation-scoped parse handoff across the distinct-ID settle, with
exact rendering, selection, clipboard, link, direction/RTL, and source-copy
parity against today's single-document renderer.

## Locked Decisions and Scope

- Owner decision D8 = **Option A**: streaming answers keep live Markdown during
  streaming; completed blocks are parsed/rendered once and reused; only the
  trailing block re-renders live; cache handoff at settle. No plain-text phase,
  no masking, no throttling as the primary fix, no optimistic rows, no visible
  UX change.
- Issue #530's stale premise ("render rows whose text is still changing as
  plain text", "cache the parsed markdown per settled answer keyed by event
  identity") is superseded by D8/A and by whole-message bidi correctness. The
  renderer boundary stays `AppMarkdownRenderer`; static callers keep the
  single-document path.
- Locked critic re-check requirements are binding gate items:
  1. Whole-message direction/RTL predicate (`TextUtils.getTextDirection` /
     `TextUtils.containsRtl`) is preserved exactly and is a render invalidation,
     not a parse invalidation. A late Arabic tail must flip earlier LTR inline
     code from the `WidgetSpan` chip to the bidi-safe `TextSpan` without an AST
     reparse.
  2. Render/build signature invalidates built children (style/theme merge,
     `TextScaler`, effective width, whole-message direction/RTL, ambient
     `Directionality`, locale, builder configuration, effective
     `DefaultTextStyle`), read through the owning `BuildContext` dependencies.
  3. Differential and interaction parity oracles in both directions: locked
     single-document parser/render baseline vs incremental output, plus
     selection/clipboard/order/separators, link callback/destination, driver
     text, geometry/spacing, and source copy from latest canonical `event.text`.
  4. Handoff is bounded, context-neutral (protected parse data only; no widget,
     recognizer, or `BuildContext`), scoped to the presented
     device/session/history/ownership epoch, and pins eligible entries through
     terminal lookup; clear without changing the timeline key or resetting
     scroll.
  5. Measured benchmark arms share one pinned SHA base (rebased `main` after
     #566/#570 + T1 + T3; #528 identical on both sides or absent both); BEFORE
     and AFTER use identical symmetric probes/witnesses. Never quote an
     unmeasured number as measured.
- Current main anchor: `d5d07305` (`main` after #566/#570). PR #566/#570
  behavior the renderer must tolerate unchanged:
  - steers are separate user rows, Send now promotes into one batch turn, and
    Stop/Delete draft recovery stay untouched;
  - `thinking_<...>` and `answer_<...>` remain distinct event identities;
  - done `finalAnswer` removes only the matching running thinking row
    (`client/lib/features/conversations/domain/stores/conversation_state.dart:354`);
  - `_insertInTurnBlock` inserts a live row under its own `turn_id` root ahead
    of any later root (`conversation_state.dart:391`);
  - scoped replay removal retains earlier-turn rows encountered after the
    boundary (`conversation_state.dart:143-260`) — never treat replay as a
    suffix truncation.
- Not modified: `conversation_state.dart`, `unified_device_mapper.dart`,
  reconciler, `conversation_timeline_projection.dart`,
  `brain_activity_view.dart` (1426-line allowlist at its limit),
  `agent_event_entrance.dart`, `session_messages_cubit.dart`,
  `device_conversation_store.dart`, `client/test/guards/file_size_ratchet_guard_test.dart`.
- No renderer dependency swap/version drift. Promote the already-locked
  `markdown: 7.3.1` dependency to a direct dependency with a
  classification-only manifest/lock diff. No `remend`-style synthetic display.
- File Size Ratchet: all new presentation files stay below 1000 lines;
  `event_tile.dart` and `home_screen.dart` stay below the cap;
  `brain_activity_view.dart` keeps the existing 1426-line allowlist entry
  (never raised; D10's cohesive follow/geometry extraction shrinks it to 1424
  lines), with shared logic moved into `ConversationTailFollow` and
  `ConversationTimelineGeometry`.
- Owner decision D9 (2026-12-17, locked): **G8 = a standalone Flutter
  profile-mode benchmark that drives the real conversation timeline (the actual
  assistant row widget path in `event_tile.dart`, inside the real scope/cache)
  with a fixed-cadence chunk script; both arms on one SHA via the compile-time
  `SANAD_MARKDOWN_ARM` define; no live Agent, provider or network. Metrics: UI
  build and raster time per frame, frames over the refresh budget, frame span,
  completed-block parse/build counts, settle work, peak memory; ≥5 paired
  counterbalanced runs, predeclared warm-up/exclusions.** This supersedes the
  live-runtime G8 procedure. G8 stays open as a merge blocker until the
  coordinator runs the full matched measurement; this writer environment only
  smoke-proves the harness and quotes no performance numbers.
- Owner decision D10 (2026-12-17, locked): **G8's primary and default harness
  mode is FOLLOW-TAIL.** It reproduces `BrainActivityView` auto-follow after
  each streamed update using the app's shared extracted follow helper (the same
  bottom-follow threshold, boundary activation rule, and reveal/jump scroll
  mechanism); static mode remains selectable only via
  `--dart-define=SANAD_MD_BENCH_SCROLL_MODE=static` for secondary comparison.
  The harness must use the real conversation column geometry and text styling
  (max content width/constraints, padding, theme, and default text scale)
  instead of ad-hoc 900×700 values, with the chosen values documented in G8.
  Aggregates report per-pass scroll work (jumps per pass) identically on both
  arms.
- Owner decision D11 (2026-12-17, locked): **T5 is time-boxed — the current
  implementation turn is the last implementation turn.** After it, the
  coordinator runs ONE matched real-fixture series; PR #625 merges only if
  real-data parity mismatches = 0 AND over-budget frames drop ≥30 % (or a clear
  high-percentile frame-time drop) AND the owner's TH1 epic test passes;
  otherwise PR #625 is closed and the lesson is recorded. Do not start new
  splitter rules beyond what the current turn requires.
- Extras outside this issue are recorded under Follow-ups, not implemented.

## Execution Gates

### G0 — Contract, reconciliation, and file plan
- [x] Reconcile Issue #530's stale full-settled-reparse/plain-text premise with
      D8/A (live Markdown blocks, no plain-text phase, no masking/optimistic
      rows/UX change).
- [x] Pin base `d5d07305` and adapt #570/#566 file/behavior references to
      current main.
- [x] Specify parse contract (finalized-line conservative fast subset,
      first-unsafe whole-document fallback, parser-config fingerprint,
      verbatim separators), render contract (parse key vs build signature,
      whole-message RTL/direction, `fitContent: true`, fallback style merge,
      spacing between rendered children only, AST clone before
      `MarkdownBuilder.build`, latest-callback recognizers), lifetime contract
      (per-row generation+start-line occurrence keys, current tail only,
      bounded conversation/ownership-scoped parse handoff), T3 append proof,
      and exact file/ownership plan.
- [x] Specify verification matrix: symmetric work probe, red-first cost tests,
      differential splitter oracle, render/invalidation/parity/interaction
      oracles, #566/#570 timeline/replay/fork/scroll acceptance, cache
      lifetime/caps/collision/clone tests, existing test updates.
- [x] Record Follow-ups and the open measurement merge gate.
- [x] Commit the task contract and open a draft PR with `Closes #530` and
      `type/performance`, `comp/client`, `size/medium`.

### G1 — Red-first verification gate
- [x] Add symmetric work probe (`MarkdownRenderProbe`) counting parse/build
      calls and source units at actual parse/builder execution sites, plus
      materialization reads, direction/RTL scans, fallback revisions,
      promotions, cache hits/misses with reasons, and per-occurrence builds.
- [x] Add splitter differential/unit tests, cache lifetime/caps/collision/
      clone tests, incremental work/cost tests, render/invalidation/parity/
      interaction tests, and #566/#570 timeline/replay/fork/scroll acceptance
      tests (one test file per owning boundary).
- [x] Run the new tests against the pre-fix base before implementation and
      record exact red-before evidence lines; distinguish API-missing unit
      tests from executable behavioral red (no invented red/green results).
      Evidence: executable behavioral red
      `incremental_markdown_reuse_test.dart: completed block must not rebuild
      when only the tail grows` (line 67); API-missing compile red
      `markdown_block_splitter_test.dart: Error: Couldn't find constructor
      'MarkdownParserConfig'` / `Method not found: 'parseMarkdownSource'`.
- [x] Update `client/test/widget/reasoning_event_tile_test.dart` expectations:
      running/completed thinking render through the block renderer with the
      same effective style values and owner keys; reasoning never enters
      assistant Markdown at all (not merely absence of `MarkdownBody`).
- [x] Commit and push the red test gate.

### G2 — Splitter and parser identity
- [x] Implement
      `client/lib/features/conversations/presentation/utils/markdown_block_splitter.dart`:
      finalized-line scanner matching `LineSplitter` LF/CRLF/bare-CR semantics
      (held trailing `\r`, unfinished line carried across chunks without
      repeated rescanning/copying), conservative fast subset (blank-closed
      top-level paragraphs, blank-terminated ATX headings, closed fenced code
      blocks with finalized closing fence), verbatim source slices and
      separators, exact stripped-terminator parse source so tail promotion
      keeps a stable parse key.
- [x] First-unsafe-revision sticky whole-document fallback for lists, quotes,
      indented code (space 4+ or tab in leading indent), HTML/`<`, thematic
      breaks, setext/table delimiters and pipes, reference/footnote forms
      (`[label][id]`, `[label][]`, shortcut `[label]`, `[^...]`, definitions),
      and any unproven construct; never plain text. Inline code spans are
      ignored by inline unsafe checks; complete same-line inline links and
      images are allowed.
- [x] Parser configuration fingerprint (`extensionSetId`, `encodeHtml`,
      `softLineBreak`, custom syntax ids) and locked parse helper using the
      same `Document.parseLines(LineSplitter().convert(source))` options as
      the package (`ExtensionSet.gitHubFlavored`, `encodeHtml: false`).
- [x] Splitter unit tests green: promotion boundaries (partial line, CRLF
      split, bare CR, tab-indented code, unclosed/mismatched/indented closing
      fence, setext/table ambiguity), bounded differential suite (every prefix
      via single-unit appends, every single split point where size permits, and
      fixed seeded multi-splits — not every partition), late reference/footnote
      fallback on the first unsafe revision, parser-config identity.
      Evidence: `markdown_block_splitter_test.dart` 14/14.

### G3 — Bounded parse cache, render scope, settle handoff
- [x] Implement
      `client/lib/features/conversations/presentation/widgets/markdown_block_cache.dart`:
      exact source + parser-config lookup with hash bucket verification
      (forced collisions miss), bounded by source characters + AST node
      footprint, LRU eviction, active-turn pins, oversize/budget bypass,
      settle grace pins retained through terminal lookup and released on
      consumption/reset/expiry/pressure, tail slot replacement (one current
      tail revision per row; no growing-source retention), hit/miss reason
      accounting, protected AST + defensive deep clone before
      `MarkdownBuilder.build`.
- [x] Implement
      `client/lib/features/conversations/presentation/widgets/markdown_render_scope.dart`:
      `MarkdownRenderScope` StatefulWidget/InheritedWidget owning the cache and
      probe, keyed by presented device/session/history/ownership epoch; clear
      cache on scope key change without changing the timeline key or resetting
      scroll, and on dispose.
- [x] Mount `MarkdownRenderScope` around `BrainActivityView` in
      `client/lib/features/home/presentation/screens/home_screen.dart` with
      presented device id, session id, `historyOpenRevision`, and the
      `AuthCubit` authenticated user id/ownership string read with
      `context.select`; keep the file below 1000 lines.
      Evidence: home_screen.dart 985 lines; AuthCubit lookup is nullable-safe
      (`context.select<AuthCubit?, String>`) so Home tests without an AuthCubit
      provider still build.
- [x] Cache/scope unit tests green: lifecycle clear on device/session/history/
      account reset and ownership epoch change with unchanged ids; no hits
      outside scope/account/fork; pins protected through remove-before-mount
      with competing admissions; caps/pins/oversize/LRU/churn bounded;
      forced-collision source verification; duplicate equal blocks share parse
      data with distinct clone consumers and survive AST mutation (empty table
      cells/list items). Evidence: `markdown_block_cache_test.dart` 13/13;
      `home_keyboard_dismiss_wiring_test.dart` 7/7; ratchet guard 3/3.

### G4 — Incremental block renderer and renderer boundary
- [x] Implement
      `client/lib/features/conversations/presentation/widgets/incremental_markdown_body.dart`:
      `MarkdownBlockBody` using public `MarkdownBuilder`/delegate, whole-message
      RTL/direction, effective style merge
      (`MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(textScaler:
      MediaQuery.textScalerOf(context)).merge(custom)` matching
      `kFallbackStyle` material defaults), `fitContent: true`,
      `listItemCrossAxisAlignment` baseline, `softLineBreak: false`,
      `selectable: false` under the single outer `SelectionArea`, one
      `SizedBox(height: blockSpacing)` only between rendered block widgets,
      single-child shrink-wrap parity, `MarkdownBuilderDelegate.createLink`
      with latest-callback indirection and recognizer disposal, `formatText`
      mirroring the package, per-occurrence `(generation, startLine)` keys,
      render-signature child invalidation with cached AST (no reparse),
      fallback single-document build for unsafe documents, live tail block,
      T3 append proof (identical non-null buffer + non-decreasing fixed end;
      plain/null/different buffer/lower end/replacement bumps generation).
- [x] Add `MarkdownStyleHelper.effectiveStyleSheet` (or equivalent owner
      helper) in
      `client/lib/features/conversations/presentation/widgets/markdown_style_helper.dart`.
- [x] Extend `AppMarkdownRenderer` with assistant block mode (default remains
      single-document for static callers) and thread `textView`/`containsRtl`
      memoized by exact whole-message predicate; keep `AppInlineCodeBuilder`
      `hasRtlText` as the whole-message predicate.
- [x] Update `EventTile._buildPrimaryMarkdown` to use assistant block mode
      with memoized exact direction/RTL; copy actions keep canonical
      `widget.event.text` verbatim; retain `assistant_message_body:<eventId>`
      and outer `SelectionArea`/`Directionality`.
- [x] Promote `markdown: ^7.3.1` to a direct dependency in `client/pubspec.yaml`
      and update `client/pubspec.lock` with a classification-only diff.
      Evidence: lock diff only `dependency: transitive -> "direct main"`.
- [x] Work/parity tests green: safe streaming fixture processes each completed
      block source once; unrelated publication, same-revision re-pump,
      in-budget remount, tail promotion, and exact settle do zero additional
      eligible parses/builds; changed/truncated finals, eviction, oversize,
      fallback record correct miss/fallback work with output parity; T3 matrix
      (coalesced/skipped revisions with later end in same buffer are append;
      older-view,/different-buffer/equal-length/plain/snapshot/auto/reset are
      non-append); duplicate equal blocks distinct widget identity; tail stays
      live Markdown. Evidence: `incremental_markdown_reuse_test.dart` 1/1;
      `incremental_markdown_work_test.dart` 8/8.
- [x] Render/invalidation/parity oracles green: theme, nonlinear `TextScaler`,
      narrow/wide width, locale, resolved/ambient `Directionality`, builders
      change children without AST reparses; late Arabic tail flips earlier
      LTR inline code without reparse; geometry/spacing vs single
      `MarkdownBody`; link callback latest destination + recognizer disposal;
      driver/assistive text and keys; single `SelectionArea`, selection/
      clipboard order/separators across blocks including bidi/inline code;
      source copy canonical verbatim; distinct-ID settle interaction semantics.
      Evidence: `incremental_markdown_parity_test.dart` 6/6.

### G5 — Timeline/replay/fork/scroll acceptance and existing test updates
- [x] Add `client/test/widget/markdown_timeline_replay_test.dart` exercising
      the real timeline/#566/#570 behavior: interior terminal insertion under
      its root before a later pre-published root, earlier-turn mid-list finish,
      scoped replay retaining earlier turns without flushing unrelated rows,
      late superseded events, changed terminal payload, duplicate block text
      across turns, final-only Fork with canonical durable `message_id`/`turn_id`,
      history reopen/virtualization exact text/keys, exact manual-away scroll
      offset with growth/settle including mid-list insertion and no renderer
      scroll ownership.
- [x] Update `client/test/widget/reasoning_event_tile_test.dart` per G1 and
      keep driver keys/no hard-coded UI strings. Evidence: 6/6 pass.
- [x] Run focused regression gates one file per process: markdown/parity/work/
      cache/timeline tests, `markdown_code_direction_test.dart`,
      `message_body_inspection_test.dart`, `user_message_tile_test.dart`,
      pending-steer/message-edit/fork tests,
      `composer_tap_outside_focus_test.dart`,
      `brain_activity_view_scroll_test.dart`,
      `conversation_state_stream_accumulator_test.dart`,
      `turn_replay_projection_test.dart`,
      `device_conversation_event_handler_test.dart`,
      `file_size_ratchet_guard_test.dart`, and `fvm flutter analyze` in
      `client/`.
      Evidence: timeline replay 6/6; markdown_code_direction 10/10;
      message_body_inspection 3/3; user_message_tile 27/27;
      pending_steer_event_tile 6/6; message_edit_event_tile 12/12;
      conversation_fork_event_tile 6/6; composer_tap_outside_focus 24/24;
      brain_activity_view_scroll 37/37;
      conversation_state_stream_accumulator 23/23;
      turn_replay_projection 11/11;
      device_conversation_event_handler 45/45;
      file_size_ratchet_guard 3/3;
      home_keyboard_dismiss_wiring 7/7.
- [x] Tick gate and commit/push.

### G6 — Documentation and contracts
- [x] Add `docs/qa_maintenance/client_incremental_markdown_rendering_qa.md`:
      contracts, tests, symmetric probe definitions, red-before evidence,
      fallback/work accounting, focused verification results, merge gate
      status, and DB/Test-Home protocol.
- [x] Update `docs/technical/reasoning_thoughts_separation.md` Shared Primary
      UI/Markdown content and invariants for block-rendered live Markdown,
      whole-message bidi, and settle handoff.
- [x] Update `docs/llms.txt` index entry and add the QA page to
      `docs/qa_maintenance/MOC.md` (or the owning QA index) if present.
- [x] Update `client/lib/features/conversations/presentation/AGENTS.md`
      Presentation Fidelity only for the durable assistant-Markdown block
      boundary, build-signature, and scoped handoff laws.
- [x] Record task status/remaining gates after docs; commit and push.

### G7 — Verification and evidence closure
- [x] Run `cd client && fvm flutter analyze` (bounded final lines, preserve
      exit status). Evidence: `Analyzing client... No issues found!`.
- [x] Run every new/updated focused test file in its own process and record
      exact pass lines. Evidence: splitter 14, cache 13, reuse 1, work 8,
      parity 6, timeline replay 6, reasoning 6, ratchet 3; regression files
      re-run in their own processes (markdown_code_direction 10,
      message_body_inspection 3, user_message_tile 27,
      pending_steer_event_tile 6, message_edit_event_tile 12,
      conversation_fork_event_tile 6, composer_tap_outside_focus 24,
      brain_activity_view_scroll 37, conversation_state_stream_accumulator 23,
      turn_replay_projection 11, device_conversation_event_handler 45,
      home_keyboard_dismiss_wiring 7).
- [x] Verify manifest/lock diff is classification-only and file-size ratchet
      passes; verify no secrets/private paths/generated output and no
      attribution lines.
- [x] Verify draft PR labels (`type/performance`, `comp/client`,
      `size/medium`) and `Closes #530`; tick completed gates in this task file
      and commit/push.
- [x] Leave G8 unchecked and report it as the open merge gate.

### G8 — Measurement merge gate (standalone profile benchmark; unchecked)
Owner decision D9 (2026-12-17, locked) replaces the live-runtime procedure:
G8 is a standalone Flutter profile-mode benchmark that drives the real
conversation timeline (the actual assistant row widget path in
`event_tile.dart`, inside the real scope/cache) with a fixed-cadence chunk
script; both arms run on one SHA via the compile-time `SANAD_MARKDOWN_ARM`
define; there is no live Agent, provider, or network. Metrics: UI build and
raster time per frame, frames over the refresh budget, frame span,
completed-block parse/build counts, settle work, peak memory; ≥5 paired
counterbalanced runs, predeclared warm-up/exclusions. G8 remains open until the
coordinator runs the full matched measurement with the real fixture; the writer
only smoke-proves the harness and reports no performance numbers.

Owner decision D10 (2026-12-17, locked): follow-tail is the default and primary
G8 mode. The harness must reproduce the app's auto-follow after every streamed
update using the shared follow helper extracted from `BrainActivityView` (same
threshold/eligibility/reveal-jump mechanism), not a duplicated approximation.
It must render in the real conversation column geometry and app styling rather
than a 900×700 ad-hoc box, and report per-pass scroll work (jump count)
identically on both arms. Static mode is retained only as a secondary mode
selected by `--dart-define=SANAD_MD_BENCH_SCROLL_MODE=static`; the default
(omitted define) is follow-tail.

Owner decision D11 (2026-12-17, locked): T5 is time-boxed — the current
implementation turn is the last implementation turn. After it, the coordinator
runs ONE matched real-fixture series; PR #625 merges only if real-data parity
mismatches = 0 AND over-budget frames drop ≥30 % (or a clear high-percentile
frame-time drop) AND the owner's TH1 epic test passes; otherwise PR #625 is
closed and the lesson recorded. Do not start new splitter rules beyond what the
current turn requires.

Harness (G9 item 16; hardened by items 18–19, 21/D10, 22 and parity mode in
item 24): `client/integration_test/perf/markdown_perf_benchmark_test.dart`
is the profile target and `markdown_perf_benchmark_driver.dart` is the
`flutter drive` host driver. The target mounts the real `MarkdownPerfTimelineHost`
(`MaterialApp` with the real default app theme -> `MarkdownRenderScope` ->
`CustomScrollView` -> actual `EventTile` assistant row path), uses the real
scope/cache and `MarkdownRenderProbe`, refuses non-profile runs, and drives each
fixture answer through a running `EventKind.thinking` `StreamTextView` chunk
script at its fixed `cadenceMs`, then a distinct-ID `EventKind.finalAnswer` done
settle with the concatenated text.

Real conversation geometry and styling (chosen fixed values, owned by
`ConversationTimelineGeometry` and shared by `BrainActivityView`): the host
models the default macOS 1400×900 window minus the pinned 300 px desktop
sidebar (`SidebarBreakpoints.desktopWidth`) and 10 px resize handle, giving a
1090×900 logical conversation pane; the conversation column is centered with
max width 780 (`SidebarBreakpoints.maxConversationWidth`) and uses the live
view's 8 px outer horizontal padding plus 8 px sliver horizontal padding, 48 px
top content inset (macOS host `MediaQuery.padding.top` is 0 + 48), and 152 px
bottom content inset (default composer height 140 + 12 gutter), so the visible
content area is 700 px high inside a 780 px column. Text styling uses default
`AppearanceState` (`AppThemeStyle.dark`, `AppPrimaryColor.blue`,
`AppFontFamily.cairo`) through `AppThemes.themeForStyle`, the default
`AppFontSizeScale.normal` factor via `MediaQuery` `TextScaler.linear(1.0)`, and
English locale; `EventTile` retains its own real padding. The previous ad-hoc
900×700 `ListView` with 16 px padding is gone.

Scroll modes: FOLLOW-TAIL is the default and primary mode
(`SANAD_MD_BENCH_SCROLL_MODE` omitted or `follow`); static mode is opt-in only
via `--dart-define=SANAD_MD_BENCH_SCROLL_MODE=static`. Follow-tail reuses the
shared `ConversationTailFollow` extracted from `BrainActivityView` (same 1 px
bottom-follow threshold, 0.5 px edge/reveal tolerance, boundary activation,
minimal reveal jump, and jump-count reset per pass). After every streamed
update frame, a reveal jump pumps and captures its scrolled frame in
`streaming_frames`; the terminal settle captures the distinct-ID settle frame
and any follow-scroll frame in `terminal_frame`. Each chunk and settle deadline
records monotonic delivery lateness; after settle the host measures actual
mounted `EventTile` elements plus rows intersecting the visible content area
(viewport minus top/bottom insets). Each answer runs cold (fresh scope/cache)
and warm (same scope/cache retained, new row). Both arms use the identical
scroll mode, geometry, theme, text scale, and helper; there is no arm-specific
scroll branch. No Agent, provider, or network is started or used.

Fixture format: an absolute path passed through
`--dart-define=SANAD_MD_BENCH_FIXTURE=<abs path>`; the JSON file is a non-empty
list of answer objects, each `{"workload": "<allowlisted id>",
"cadenceMs": <positive integer>, "chunks": ["<chunk string>", ...]}`.
`workload` (or `name`) must be one of the allowlisted frozen ids
`long_safe_multiblock`, `single_huge_tail`, `cross_document_fallback`, or
`short_control`; when omitted, the canonical enum value for that answer index
(up to four) is used. Non-string or unknown labels are rejected, and raw fixture
labels never appear in summaries; output carries the allowlisted enum
`workload` plus numeric `workload_index`. Before playback begins, every rendered
chunk prefix of each answer (after chunk 0, after chunk 0..1, through the final
chunk) is checked for network-backed media: Markdown images or raw HTML `<img>`
tags targeting `http://`, `https://`, or protocol-relative URLs are rejected
with `FormatException` if any prefix yields them, while passive hyperlinks
remain allowed. This catches prefix-only remote images whose final document
would no longer resolve them (e.g. a reference definition later invalidated). Each chunk string is appended in order to one running assistant event;
the final answer text is the concatenation of all chunks. The committed
synthetic fixture
`client/integration_test/perf/fixtures/synthetic_markdown_benchmark.json`
contains only generated Markdown for the four workloads
`long_safe_multiblock`, `single_huge_tail`, `cross_document_fallback`, and
`short_control`. Real/private fixtures must stay outside the repository, render
offline, and be supplied only through this define.

Exact commands (run from `client/`; use the matched macOS device from `-d`;
`SANAD_MD_BENCH_SUMMARY` is required and names the per-run output JSON; the
driver writes aggregates only). On a macOS 27 / Xcode 27 host with Rust 1.92,
prefix with `CARGO_PROFILE_RELEASE_STRIP=none` to keep the Cargokit
`super_native_extensions` build loadable: cargo's release profile otherwise
strips Rust proc-macro dylibs, which dyld rejects with
`mis-aligned LINKEDIT string pool`. The variable changes only dependency debug
stripping, not app Dart code, benchmark settings, or the measurement window.
- AFTER/incremental arm:
  ```
  CARGO_PROFILE_RELEASE_STRIP=none \
  SANAD_MD_BENCH_SUMMARY="$PWD/build/markdown-bench/after-1.json" \
  fvm flutter drive --profile -d macos \
    --target=integration_test/perf/markdown_perf_benchmark_test.dart \
    --driver=integration_test/perf/markdown_perf_benchmark_driver.dart \
    --dart-define=SANAD_MD_BENCH_FIXTURE="$PWD/integration_test/perf/fixtures/synthetic_markdown_benchmark.json"
  ```
- BEFORE/locked arm:
  ```
  CARGO_PROFILE_RELEASE_STRIP=none \
  SANAD_MD_BENCH_SUMMARY="$PWD/build/markdown-bench/before-1.json" \
  fvm flutter drive --profile -d macos \
    --target=integration_test/perf/markdown_perf_benchmark_test.dart \
    --driver=integration_test/perf/markdown_perf_benchmark_driver.dart \
    --dart-define=SANAD_MD_BENCH_FIXTURE="$PWD/integration_test/perf/fixtures/synthetic_markdown_benchmark.json" \
    --dart-define=SANAD_MARKDOWN_ARM=locked
  ```

The commands above use the default FOLLOW-TAIL mode; for the secondary static
comparison only, add
`--dart-define=SANAD_MD_BENCH_SCROLL_MODE=static` to either command.

Local-only real-data prefix parity mode (run locally before the matched series;
never commit real/private fixture text):

```
CARGO_PROFILE_RELEASE_STRIP=none \
SANAD_MD_BENCH_SUMMARY="$PWD/build/markdown-bench/parity.json" \
fvm flutter drive --profile -d macos \
  --target=integration_test/perf/markdown_perf_benchmark_test.dart \
  --driver=integration_test/perf/markdown_perf_benchmark_driver.dart \
  --dart-define=SANAD_MD_BENCH_FIXTURE="<abs path>" \
  --dart-define=SANAD_MD_BENCH_PARITY=true
```

Parity mode uses the same fixture input define, skips measurement frames, and
for every fixture answer workload and EVERY contiguous chunk prefix compares the
incremental arm AST signature with the locked parser baseline using the shared
comparator in `client/integration_test/perf/markdown_parity_oracle.dart` (the
same comparison as the every-prefix splitter oracle). Its
`sanad.markdown_bench.v3` summary has `mode: "parity"` and emits only counts plus
the first mismatching workload/chunk index/reason in `parity`:
`prefixes_checked`, `mismatch_count`, `first_mismatch_workload`,
`first_mismatch_workload_index`, `first_mismatch_chunk_index`, and
`first_mismatch_reason` (no content, paths, or raw labels). A non-zero
mismatch_count throws/fails the run after reporting the summary (driver exits
1); `first_mismatch_reason` is the bounded `incremental_ast_mismatch` code.

A local real-fixture parity run on 2026-12-17 checked **1308 chunk prefixes
with 0 mismatches** (no text, no performance numbers).

Counter semantics and real-fixture reference definitions: `probe` is the delta
from pass start through terminal settle; `settle_work` is the delta from before
the terminal settle frame through settle. `MarkdownRenderProbe.recordFallbackRevision`
increments both `fallback_revisions` and `fallback_reasons[reason]` together,
so within either object the sum of `fallback_reasons` counts equals
`fallback_revisions`. In the coordinator `530-smoke3/after.json`, long-safe
streaming `probe` passes carry matching 36/36 and 240/240
`reference_or_shortcut` counts (total 552 = 552); their `settle_work` deltas are
0/{} because the complete final document takes the incremental path (the
streaming fallback was a conservative boundary fallback from an inline-code
span split across chunks, not a failure of final-document parsing). The
cross-document fixture's `[x]:` lines are inside fenced code blocks; item 23
intentionally stopped fenced code content from triggering unsafe rules, so
those literal code strings are not link reference definitions and no longer
fall back. Reference definitions outside fenced code still force sticky
`reference_definition` fallback (covered by the splitter every-prefix oracle,
including the new fenced-safe and outside-fence-unsafe fixtures), and the local
real-fixture parity run proves every prefix's incremental AST matches the
locked arm.

Predeclared cadence tolerance and exclusion rule (identical for both arms):
each pass starts its monotonic stopwatch at t=0; streaming chunk `i` has
scheduled deadline `i * cadenceMs` and the terminal settle has deadline
`chunks.length * cadenceMs`. Delivery lateness is
`max(0, actualDeliveryMicros - scheduledDeadlineMicros)` in microseconds; a
deadline is missed when lateness exceeds the matched tolerance of **5,000 µs**
(`markdownBenchCadenceToleranceMicros`). Any pass or run with
`missed_deadlines > 0` (`eligible=false`) is pacing-invalid and excluded from
paired comparison; discard and repeat it under the same protocol rather than
comparing mismatched input pacing. Rejected-run counts are retained per arm:
record and report attempted, accepted, pacing-ineligible, and failed/invalid
runs for each arm with the accepted runs, so renderer-induced deadline misses
cannot be hidden by repeating a run until it passes.

Per-run summary JSON (aggregates only, no content/paths/raw ids): `schema`
(`sanad.markdown_bench.v3`), `arm` (`before|after`), `scroll_mode`
(`follow|static`), `refresh_budget_us` (16667 for 60 Hz), `pacing` (run
aggregate across all passes using the same pacing fields below),
`peak_memory_bytes` (`ProcessInfo.maxRss`), and `passes[]`. Each pass records
`workload` (allowlisted enum id), `workload_index` (integer fixture order),
`cache_state` (`cold|warm`), `cadence_ms`, `chunk_count`, `rows` (`mounted`
actual `EventTile` elements and `visible` rows whose layout rect intersects the
visible content area, measured after settle), `scroll_work` (`mode` and
`jumps`, the direct scroll jumps performed by the shared follow helper during
that pass; both arms identical, zero in static mode), separately bucketed
`streaming_frames` (all chunk update pump frame IDs plus any follow-scroll
frame IDs) and `terminal_frame` (the distinct-ID settle frame ID plus any
follow-scroll frame ID), each with `count`,
`refresh_budget_us`, `over_budget_frames` where frame span exceeds the budget,
and `build_us`/`raster_us`/`frame_span_us` aggregates
`mean`/`p50`/`p95`/`max`/`total`; `pacing` (`deadline_tolerance_us`,
`total_deadlines`, `streaming_deadlines`, `streaming_lateness_us` stats,
`streaming_missed_deadlines`, `settle_deadlines`, `settle_lateness_us` stats,
`settle_missed_deadlines`, `missed_deadlines`, `eligible`); `probe` (in-process
parse/build, completed/tail builds, materialization,
direction/fallback/cache/promotion counters, and `fallback_reasons`, the
bounded per-rule fallback histogram whose counts sum to `fallback_revisions`);
and `settle_work` (the same aggregate counters and reason histogram for the
distinct-ID settle step). The coordinator's full
matched protocol is ≥5 paired counterbalanced runs per arm on one pinned SHA
with one discarded warm-up run per arm before recorded runs, predeclared
exclusions (failed/invalid summary, wrong arm, non-profile run, or
pacing-ineligible pass/run), identical window/display and fixture, and paired
summary comparison; the writer only runs the short synthetic smoke. The G9 item
17 synthetic smoke generated `v1` summaries before items 18–19; the D10/item 21
short synthetic smoke ran once per arm on macOS in default follow-tail mode and
wrote valid `v3` summaries under the ignored `client/build/markdown-bench/`
directory (`after-1.json`, `before-1.json`; both `arm` matching `after`/`before`,
`schema: sanad.markdown_bench.v3`, `scroll_mode: follow`, all passes carrying
`scroll_work`). Both are harness smoke only, not matched evidence; no
performance numbers were inspected or quoted and no full paired measurement has
been run. The item 21 smoke summaries predate item 22's additive
`fallback_reasons` field; current harness summaries emit that histogram. The
local-only parity mode summary carries `mode: "parity"` and the `parity` counts
and first-mismatch fields documented above instead of frame/pass aggregates.

- [x] Blocking fallback gate (coordinator finding 2026-12-17; after the
      follow-tail harness): record a per-reason fallback histogram in the
      probe/summary; reproduce the real-content fallback with a red-first
      synthetic test (Arabic paragraphs, headings, lists, balanced fenced
      block streamed in 40-char chunks; no real conversation text); keep safe
      multi-block and huge-tail answers incremental while retaining fallback
      for genuinely cross-document constructs. Evidence: synthetic red-first
      probe histogram before fix `{list_marker: 9}` (9 fallback revisions over
      12 chunks; splitter failed at chunk 3) -> after fix `{}` (0 fallback
      revisions; completed blocks stay incremental and parity holds); G9 item
      22. Item 23 extends the gate's synthetic fallback histogram to the
      real-fixture rules (fenced content, thematic/setext, inline HTML, pipe
      tables) and Re-check 8 parity: before `{html_or_autolink: 6,
      thematic_or_setext: 2, table_or_pipe: 2}` -> after `{}`; the intentional
      unproven list-container fence fallback produces
      `{list_container_transition: 2}`. G8 overall remains open/unchecked.
- [ ] Standalone profile benchmark drives the real conversation timeline
      (actual assistant row widget path in `event_tile.dart` inside the real
      scope/cache) from a committed synthetic fixed-cadence chunk-script
      fixture; no live Agent, provider, or network.
- [ ] Both arms on one pinned SHA via compile-time `SANAD_MARKDOWN_ARM`
      (BEFORE=locked, AFTER=incremental), identical harness/build/settings/
      window; ≥5 paired counterbalanced runs with predeclared warm-up,
      exclusions, and tolerances.
- [ ] Frozen workloads: long safe multi-block answer, single huge tail,
      cross-document fallback, short control; cold vs warm; mounted/visible
      counts reported separately; aggregates only in per-run JSON summaries.
- [ ] Metrics: UI build time and raster time per frame, frames over refresh
      budget, frame span, completed-block parse/build counts, settle work, peak
      memory; paired samples/dispersion; weak host measured or **UNMEASURED**;
      no content, raw ids, or per-revision rows in output.
- [ ] Gates: correctness/parity green; zero completed-prefix reparses/rebuilds
      on steady appends with fixed inputs; settle zero additional parses for
      eligible unchanged completed blocks under budget; fallback frequency and
      per-revision work reported; caps/pins never breached; material
      attributed-work reduction and repeatable streaming frame/over-budget
      improvement on the long safe workload without material short/settle
      regression; if O(L) residual/layout dominates, report and withhold the
      performance claim. Publish only aggregate counts/digests/timings.

### G9 — Review fixes (review-625)
- [x] (1, code part only) Instrument EQUIVALENT execution sites in both arms:
      package parse/build in the locked `MarkdownBody` arm and materialization
      counter at the canonical text read; do not run matched profile
      measurement; G8 stays open. Red-before:
      `incremental_markdown_work_test.dart:770` locked `MarkdownBody` arm
      probe parseCalls expected 1, got 0; `incremental_markdown_work_test.dart:811`
      direct splitter consumption reported materializationReads 1, expected 0
      from non-canonical body use. Evidence: work 12/12, parity 11/11 green
      after probing the locked `MarkdownBody` package parse/build sites and
      accounting materialization at the EventTile canonical `event.text` read
      (including revision memoization).
- [x] (2) Fence boundary agrees with the pinned markdown fence grammar (or
      sticky whole-document fallback when the boundary is unproven) + NBSP
      fixture in the oracle. Red-before: `markdown_block_splitter_test.dart:270`
      safe-fixture oracle failed on the `\u00a0` closing-fence prefix
      (expected `b` inside `pre/code`, actual outside). Evidence: splitter
      14/14 green after mirroring `FencedCodeBlockSyntax` close grammar
      (`info.trim().isEmpty`, same fence marker prefix).
- [x] (3) Only admitted tails are indexed, fixed-size eviction metadata,
      obsolete fallback entries disposed on replacement; tests on actual
      retained state. Red-before:
      `markdown_block_cache_test.dart:192` expected `tailSlotCount == 0`, got 1
      for an oversize bypassed tail; `incremental_markdown_work_test.dart:703`
      expected one retained fallback entry after the second unsafe replacement,
      got 2. Evidence: cache 14/14, work 9/9 after indexing only admitted tails,
      int eviction signatures, and disposing obsolete fallback entries.
- [x] (4) Forced parsing isolated from shared pinned entries, tail vs
      completed ownership tracked separately, scope epoch change publishes a
      fresh handle/cache (real ownership generation, same-ID reset test).
      Red-before: `markdown_block_cache_test.dart:336` shared pinned entry
      lost after competing forced parse (`activeAgain.hit` expected true, got
      false); `markdown_block_cache_test.dart:633` fresh handle reused cache
      identity after epoch change (expected false, got true);
      `incremental_markdown_work_test.dart:716` duplicate completed pin lost
      on tail replacement (retained length expected 1, got 0);
      `auth_cubit_flow_test.dart:37` `ownershipGeneration` undefined. Evidence:
      cache 17/17, work 10/10, auth 6/6 green after isolated forced parses,
      separate completed/tail owners, fresh scope cache + notified dependents,
      and AuthCubit ownership generation wired into the Home scope key.
- [x] (5) Render signature includes builder-consumed theme values; chip-color-
      only change test with zero reparses. Red-before:
      `incremental_markdown_parity_test.dart:478` builder-consumed
      `tertiaryContainer` color change left the old `THEME_*` text after the
      theme update (expected new color, none found) because the signature
      omitted the effective theme. Evidence: parity 9/9 green after including
      `ThemeData` in `_RenderSignature`, with both the zero-reparse inline
      chip fill test and the builder-consumed theme rebuild test.
- [x] (6) Exact selection text + clipboard payload parity vs locked renderer,
      LTR-first and RTL-first, across completed/tail boundaries and after
      settle; accessibility labels/order compared separately. Evidence:
      added exact selection/clipboard oracles for both mixed-direction
      fixtures (cross-block and post-distinct-ID settle), upgraded the drag
      oracle to exact text + clipboard parity, and added separate semantics
      label/order comparison against the locked renderer and Driver text.
      Oracle-only: no production divergence was found (no red-before line);
      parity 11/11 green, source-copy and link assertions preserved.
- [x] (7, re-check 2) Fence candidate validity must match the pinned markdown
      7.3.1 fence regex as well as its marker/trim rules (or fall back on
      unproven candidates). Add the `~~~\na\n~~~\u2028\nb\n\nc` fixture to the
      prefix oracle alongside NBSP, and scan the same class (other Unicode
      whitespace/line separators) in one property-style test. Red-before:
      `markdown_block_splitter_test.dart:271` U+2028 prefix signature-diverged
      (expected `b` inside `pre/code`, actual outside);
      `markdown_block_splitter_test.dart:327` Unicode whitespace/separator
      property oracle diverged on U+2028. Evidence: splitter 15/15 green after
      rejecting tilde info containing `\n`, `\r`, U+2028, or U+2029 (matching
      `codeFencePattern`'s `.*`), keeping NBSP as a valid closing fence and
      adding both NBSP/U+2028 fixtures plus the Unicode scan.
- [x] (8, re-check 4) Clear the outgoing injected `_handle.cache` on scope
      replacement; test A → B across an epoch with A still externally
      referenced. Red-before: `markdown_block_cache_test.dart:685` expected
      outgoing injected cache A entryCount 0 after epoch replacement with B,
      got 2. Evidence: cache 18/18 green after clearing the outgoing
      `_handle.cache` when the scope replaces it.
- [x] (9, re-check 6) Parameterize the distinct-ID settle selection/clipboard
      oracle for both LTR-first and RTL-first fixtures; keep it labelled
      oracle-only. Oracle-only: no production divergence was found (no
      red-before line); the test is labelled `oracle-only`, asserts both text
      directions and clipboard parity at thinking/settled states, and parity
      stays 11/11 green.
- [x] (10, re-check 1 measurement enablement) Add ONE compile-time, default-off
      arm selector (for example `--dart-define=SANAD_MARKDOWN_ARM=locked`,
      never set in release builds) so the SAME assistant call site in
      `event_tile.dart` renders the locked renderer in the BEFORE arm with the
      same probes/witnesses; filter probe attribution to assistant rows (or
      report static Markdown separately). Document how to run each arm in G8's
      task section. Do not run matched profile measurement; G8 remains open.
      Red-before: `incremental_markdown_work_test.dart:817` with
      `SANAD_MARKDOWN_ARM=locked` expected the assistant call site to render a
      locked `MarkdownBody`, found none (`MarkdownBlockBody` still hardcoded);
      `:874` static Markdown under the scope probe expected parseCalls 0, got
      1; `:909` assistant beside static Markdown expected parseCalls 1, got 2.
      Evidence: `useLockedMarkdownArm` is one compile-time default-off selector
      (`!kReleaseMode && SANAD_MARKDOWN_ARM == 'locked'`) wired at the same
      `EventTile` assistant call site with `assistantProbe: true`, so both arms
      share scope probe/materialization/direction witnesses; static Markdown
      rows do not attach the probe. Default work 15/15 green, locked-define arm
      test 1/1 green, analyzer no issues. Arm run commands are documented in G8
      above; no profile measurement run and G8 remains unchecked.
- [x] (11, re-check 2 item 1) Locked arm must use the row-owned direction
      predicate (`containsRtl ?? TextUtils.containsRtl(data)`) at
      `app_markdown_renderer.dart:72`, so the BEFORE arm performs no uncounted
      extra direction scan while static Markdown behavior stays unchanged.
      Red-before: `incremental_markdown_work_test.dart:862` locked arm with
      row-owned `containsRtl: true` still expected no inline-code chip
      (`find.text('code')` findsNothing), found 1 because it rescanned
      `TextUtils.containsRtl(data)`. Evidence: work 16/16 and parity 11/11 green
      after honoring `containsRtl ?? TextUtils.containsRtl(data)` in the locked
      builder, preserving the static fallback.
- [x] (12, re-check 2 item 2) Make measurement collection real from the stock
      Home scope: add one compile-time, default-off, release-forced-off probe
      define (or reuse the established T1 `SANAD_LATENCY_TRACE` channel) so the
      Home `MarkdownRenderScope` attaches the SAME probe in both arms and emits
      ONLY aggregate counters/timings per finished assistant row through that
      trace channel. Document exact BEFORE/AFTER build/run commands and where
      aggregates appear in G8. Do not run the measurement; G8 remains open.
      Red-before: `markdown_measurement_probe_test.dart:107` finished assistant
      row expected one `marker=markdown.row` aggregate line, got none;
      `markdown_measurement_probe_test.dart:182` streaming row expected one
      aggregate line after finish/unmount, got none;
      `home_keyboard_dismiss_wiring_test.dart:314` with
      `--dart-define=SANAD_LATENCY_TRACE=true` expected a non-null Home
      `MarkdownRenderScope.probe`, got null. Evidence: measurement 6/6, Home
      wiring 8/8 (including trace-define probe check), work 16/16, parity 11/11,
      analyzer clean. `MarkdownRowMeasurement` creates a row-local probe that
      forwards to the single Home-scope probe and emits one bounded
      `marker=markdown.row` trace line (`arm=before|after`, `elapsed_ms`, and all
      probe counters) after the terminal frame or row disposal; static rows and
      per-revision streaming updates emit nothing. Exact G8 profile commands and
      aggregate location are documented above; no measurement was run and G8
      remains unchecked. Superseded by re-check 4 removal (item 15): no in-app
      finished-row trace emission or Home probe define remains.
- [x] (13, re-check 3 item 1) Qualify finished-row samples with a real
      completion witness, not widget disposal: emit `marker=markdown.row` only
      for an assistant Markdown row that reached its terminal/settled state
      while mounted (including a measured distinct-ID settle), and drop or
      separately classify running-row unmount (scroll-out, conversation switch)
      and completed-history mounts/remounts so they never mix with finished
      samples. Tests: red-first negative for running unmount and completed
      history remount, positive for a measured distinct-ID settle.
      Red-before: `markdown_measurement_probe_test.dart:185` completed history
      mount/remount expected no marker, got one; `:302` running row unmount
      expected no marker, got one; `:350` running row scrolled out of viewport
      expected no marker, got one; `:393` measured distinct-ID settle expected
      one marker, got two (running unmount plus final mount). Evidence:
      `MarkdownRowCompletionWitness` owns a bounded scope-local live-row
      registry; `MarkdownRowSampleTracker` binds the row measurement and requires
      a mounted live-to-terminal transition or a consumed distinct-ID
      final-answer settle before scheduling the terminal post-frame aggregate;
      running unmounts and completed-history mount/remounts are dropped.
      Measurement 9/9 default and 9/9 locked+trace, Home wiring 8/8, work 16/16,
      parity 11/11, ratchet 3/3, analyzer clean. `event_tile.dart`'s row-sample
      responsibility moved to `markdown_row_sample_tracker.dart` to stay under
      the size ratchet. Superseded by re-check 4 removal (item 15): the
      completion witness, sample tracker, and in-app row trace are deleted.
- [x] (14, re-check 3 item 2) Make the G8 runbook runnable end-to-end in
      isolation: per-arm disposable Test Home via
      `./scripts/sanad-dev run --home <abs path> …` (launcher + preflight),
      client bound to that local Agent only, cloud/outbound disabled (or
      explicitly the local-only config the repo provides), then the define
      flags. Verify those bindings before collecting either arm. If a step
      cannot be expressed with existing tooling, state that precisely in G8
      instead of inventing commands. Do not run the measurement; G8 stays open.
      Evidence: G8 now documents the per-arm read-only `sanad-dev run all
      --dry-run` preflight, isolated `run agent --background` launch and
      `status` verification, direct profile client command bound to
      `LOCAL_GATEWAY_URL` with `ENABLE_CLOUD_GATEWAY=false` and the repository's
      `config/local.json`, unique preferences prefixes, exact arm defines, and
      the precise existing-tooling gaps (no launcher profile/define pass-through,
      no outbound-firewall switch, and no configurable scripted chunk provider).
      No measurement was run; G8 remains unchecked. Superseded by owner decision
      D9 and re-check 4 removal (item 15).

- [x] (15, re-check 4 findings 1–2; owner decision D9) Simplify by removing the
      in-app finished-row instrumentation that the standalone profile benchmark
      makes unnecessary: delete the completion witness, sample tracker,
      Home probe define/wiring, `marker=markdown.row` emission, row-local probe
      overrides, and their tests; keep the compile-time `SANAD_MARKDOWN_ARM`
      arm selector and the in-process `MarkdownRenderProbe` parse/build
      counters the benchmark reads. Review-625 Re-check 4 findings 1–2 are
      resolved by removal; there is no in-app finished-row sample lifecycle to
      qualify or emit. Evidence: removed `markdown_row_completion_witness.dart`,
      `markdown_row_sample_tracker.dart`, `markdown_row_measurement.dart`, and
      `markdown_measurement_probe_test.dart`; Home no longer attaches a probe or
      define; `ConversationLatencyTrace.recordMarkdownRowFinished` and its
      docs/contracts are gone; `MarkdownRenderScope`/renderer/EventTile use only
      the optional scope probe; analyzer clean; work 16/16 (plus locked arm
      selector and RTL tests 1/1 each), parity 11/11, timeline replay 6/6,
      Home wiring 7/7, cache 18/18, reuse 1/1, reasoning 6/6, ratchet 3/3, each
      test file in its own process.

- [x] (16, owner decision D9; re-check 4 harness) Add the standalone profile
      benchmark + `flutter drive` host driver under
      `client/integration_test/perf/`: real `EventTile` assistant timeline path
      inside the real `MarkdownRenderScope`/cache, fixed-cadence chunk script
      loaded from `--dart-define=SANAD_MD_BENCH_FIXTURE=<abs path>`, committed
      synthetic Markdown fixture only, per-run aggregates-only JSON summary,
      and the exact both-arm commands + fixture format in G8. Workloads cover
      long safe multi-block, single huge tail, cross-document fallback, and
      short control, each cold and warm. Do not run the coordinator's matched
      measurement; G8 stays open. Evidence: `markdown_perf_benchmark_test.dart`
      (target), `markdown_perf_benchmark_driver.dart` (driver),
      `markdown_perf_timeline.dart`, `markdown_perf_fixture.dart`,
      `markdown_perf_metrics.dart`, and
      `fixtures/synthetic_markdown_benchmark.json` added; harness unit test
      3/3, analyzer clean, ratchet 3/3, each test file in its own process. G8
      commands and fixture format updated above; no performance numbers.

- [x] (17, owner decision D9; re-check 4 smoke) Smoke-prove the standalone
      benchmark on macOS without running the coordinator's matched measurement.
      Ran one synthetic-fixture `flutter drive --profile -d macos` run per arm on
      one SHA: AFTER/incremental and BEFORE/locked (`SANAD_MARKDOWN_ARM=locked`)
      with the `CARGO_PROFILE_RELEASE_STRIP=none` Rust 1.92/Xcode 27 build
      workaround documented above. Both runs exited 0, printed `markdown
      benchmark summary written`, and produced valid aggregates-only summaries
      at `client/build/markdown-bench/after-1.json` and
      `client/build/markdown-bench/before-1.json` (`schema=sanad.markdown_bench.v1`,
      matching `arm`, 8 cold/warm passes each). No performance numbers were
      inspected or quoted; the summaries are generated build outputs and are
      not committed; G8 stays unchecked/open.

- [x] (18, re-check 5 finding 1) Harden standalone benchmark attribution
      without running the paired measurement: predeclare a matched cadence
      tolerance/exclusion rule in G8 (5,000 µs deadline tolerance; any missed
      deadline makes a pass/run ineligible and excluded), record aggregate
      cadence lateness and missed deadlines per run, emit separate
      streaming-frame and terminal (settle)-frame aggregates from captured
      frame IDs, and report measured mounted/visible row counts instead of
      inferring them from a pumped frame. Evidence: harness target records
      per-chunk/settle lateness from a monotonic stopwatch, selects captured
      streaming and terminal frame IDs separately, and measures mounted
      `EventTile` elements plus viewport-intersecting rows; metrics emit
      per-pass and run-level `pacing`, separate `streaming_frames`/
      `terminal_frame`, and `rows` under schema `sanad.markdown_bench.v2`
      (bumped to v3 with scroll work by item 21);
      harness unit test 6/6 (frame separation, tolerance boundary, pacing
      eligibility, row rects), analyzer clean, ratchet 3/3, each test file in
      its own process. No paired measurement run; G8 remains unchecked/open.

- [x] (19, re-check 5 finding 2) Harden the external-fixture boundary without
      running the paired measurement: replace free-text workload labels in JSON
      with an allowlisted workload enum or numeric index and test that an
      arbitrary label/object never reaches the summary; enforce offline
      rendering for external fixtures by rejecting or neutralizing
      network-backed media before rendering, with tests. Evidence:
      `MarkdownPerfWorkload` allowlist plus numeric `workload_index` in output;
      unknown/non-string labels (including objects) are rejected before output
      without echoing raw labels; inline, reference, protocol-relative, and raw
      HTML `<img>` network media are rejected before rendering while passive
      links remain allowed; harness unit test 6/6, analyzer clean, ratchet 3/3,
      each test file in its own process. No paired measurement run; G8 remains
      unchecked/open.

- [x] (20, re-check 6 offline prefixes and rejected-run accounting) Validate
      every rendered chunk prefix before playback and reject a fixture when any
      prefix yields network-backed media; add the prefix-only regression test
      where a later chunk invalidates the reference definition; state in G8
      that rejected-run counts are retained per arm so renderer-induced deadline
      misses cannot be hidden by repeating runs. Evidence:
      `markdown_perf_fixture.dart` validates incremental chunk prefixes with
      `_validateOfflinePrefix` before the target plays any chunk; the
      `![sample][ref]\n\n[ref]: https://example.invalid/p.png` + ` invalid`
      regression rejects at rendered prefix 0; G8/QA record per-arm retained
      rejected-run accounting; harness unit test 7/7, analyzer clean, ratchet
      3/3, each test file in its own process. No paired measurement run; G8
      stays unchecked/open.

- [x] (21, owner observation D10 follow-tail + real conversation geometry)
      Make follow-tail the default and primary G8 harness mode by reusing an
      extracted shared app follow helper (same threshold/eligibility/reveal
      scroll mechanism as `BrainActivityView`) rather than duplicated logic;
      keep static mode selectable via
      `--dart-define=SANAD_MD_BENCH_SCROLL_MODE=static`. Render in the real
      conversation column geometry and default app theme/text scale (document
      chosen values in G8). Report per-pass scroll work (jumps per pass)
      identically on both arms. Smoke one short run per arm on macOS in default
      follow-tail mode with the synthetic fixture and quote no performance
      numbers. Evidence: `ConversationTailFollow` (144 lines) now owns follow
      state/tolerances/boundary activation/reveal/jump count and is used by both
      `BrainActivityView` and the benchmark host; `ConversationTimelineGeometry`
      (37 lines) owns shared width/padding/composer inset; `BrainActivityView`
      shrank to 1424 lines inside its unchanged 1426 allowlist; host defaults
      to follow-tail, renders default theme/text scale and the documented real
      pane/column geometry; v3 summaries carry top-level `scroll_mode` and
      per-pass `scroll_work`; harness unit 8/8, host widget 2/2,
      `brain_activity_view_scroll_test.dart` 37/37, analyzer clean, ratchet 3/3
      (one test file per process); one short macOS smoke per arm in default
      follow-tail mode wrote valid ignored `after-1.json`/`before-1.json` v3
      summaries with no performance numbers quoted; G8 remains unchecked/open.

- [x] (22, G8 blocking fallback histogram + safe Arabic structure) Add the
      blocking G8 fallback gate after the follow-tail harness: record a
      per-reason fallback histogram in probe/summary, reproduce real-content
      fallback with a red-first synthetic test (Arabic paragraphs, headings,
      lists, fenced block streamed in 40-char chunks; no real text), and fix
      safe multi-block/huge-tail fallback while preserving correctness fallback
      for cross-document constructs. Evidence: `MarkdownRenderProbe` records
      bounded `fallbackReasons` on every fallback revision and summary
      `probe`/`settle_work` emit diffed `fallback_reasons`; synthetic document is
      built from generated base64 UTF-8 in `test/support/synthetic_arabic_markdown.dart`
      (no Arabic literal in Dart source). Before fix the new widget test failed
      with `fallback histogram: {list_marker: 9}` (9 fallback revisions over 12
      chunks; splitter failed at chunk 3); after splitter list/heading/
      interrupt support the probe histogram is `{}` with `fallbackRevisions 0`,
      completed blocks stay incremental, and final output matches baseline.
      Cross-document references/footnotes plus blockquotes, multi-block HTML
      openers, indented code, and list/container fence transitions still force
      sticky fallback with baseline parity (item 23 refines table/thematic/
      setext/inline HTML and fenced-content handling).
      Splitter unit 16/16, incremental work 17/17, parity 11/11, reuse 1/1,
      analyzer clean, ratchet 3/3 (one file per process); no paired measurement
      run; G8 remains unchecked/open.

- [x] (23, G8 real-fixture fallback rules + Re-check 8 parity) Fix Re-check 8
      first red-first: keep `Title\n-\n` in paragraph/setext context instead
      of committing a paragraph and treating `-` as a list marker, and fall
      back on list/container fence transitions whose ownership is unproven
      (`list_container_transition`) so `- item\n```\n\nliteral\n```\n` keeps
      `literal` in the fenced block; the safe blank-separated list+fence fixture
      remains incremental. Apply the synthetic real-fixture fallback rules
      red-first: fenced code content (including partial trailing lines) never
      runs unsafe checks; thematic breaks are safe boundaries and setext
      underlines stay with their paragraph; inline HTML/autolinks stay in one
      block unless a multi-block HTML opener starts the line; contiguous pipe
      table runs are one blank-bounded block; cross-document references/
      footnotes, blockquotes, multi-block HTML, indented code, and unproven
      list/container fence transitions still fall back. Every new safe/unsafe
      fixture passes the every-prefix parity oracle against the locked parser
      arm. Histogram before (40-char synthetic stream across four cases: fenced
      content, thematic/setext, inline HTML, pipe table): `{html_or_autolink: 6,
      thematic_or_setext: 2, table_or_pipe: 2}` over 10 fallback revisions;
      after: `{}` over 0 fallback revisions. Re-check 8 list fence case before:
      `{}` (0 fallback revisions; parity failed when `literal` left the fence);
      after: `{list_container_transition: 2}` over 3 chunks with sticky
      baseline parity. `MarkdownLineSafety` now owns line-level safety
      classification; splitter unit 19/19, incremental work 19/19, analyzer
      clean, ratchet 3/3 (one test file per process); no paired measurement
      run; G8 remains unchecked/open.

- [x] (24, D11 time-box + local real-data parity) Record owner decision D11
      (T5 time-boxed; one final matched real-fixture series; PR #625 merges
      only with real-data parity mismatches = 0 AND ≥30 % over-budget-frame
      drop or clear high-percentile frame-time drop AND owner TH1 epic pass;
      otherwise close PR #625 and record the lesson; no new splitter rules)
      and add a local-only prefix parity mode to the benchmark harness. The
      mode uses the same `SANAD_MD_BENCH_FIXTURE` input plus
      `--dart-define=SANAD_MD_BENCH_PARITY=true`, compares every workload's
      every contiguous chunk prefix incremental-vs-locked AST signature through
      shared `client/integration_test/perf/markdown_parity_oracle.dart` (same
      comparator as the splitter every-prefix oracle), writes only
      `prefixes_checked`, `mismatch_count`, and first-mismatch
      workload/workload-index/chunk-index/reason in the `parity` summary object
      (no text/paths), and throws/fails nonzero mismatches.
      Added fenced-safe and outside-fence-unsafe `[ref]:` fixtures to the
      splitter oracle; documented counter semantics (`probe` pass delta vs
      `settle_work` terminal delta; `fallback_revisions` equals
      `fallback_reasons` sum) and that cross-document fixture `[x]:` lines are
      inside fenced code, so removing that false positive is correct while
      real reference definitions outside fences still force fallback. Local
      real-fixture parity run: 1308 prefixes, 0 mismatches. Harness unit 10/10,
      splitter unit 19/19, analyzer clean, ratchet 3/3 (one test file per
      process); no matched measurement run; G8 remains unchecked/open.

- [x] (25, Re-check 9 conservative setext/list boundary fix) Added both
      synthetic every-prefix parity cases (`Title\n-\n- a\n\n` as an unsafe
      sticky-fallback fixture and `- item\nTitle\n-\n\n` as a safe loose-list
      fixture) red-first; the splitter oracle initially failed both. Applied
      the owner-approved conservative-only fix: when a pending paragraph with
      a setext underline that can parse as a list marker would split at an
      interrupting boundary, switch to sticky whole-document fallback
      (`setext_list_boundary`), and keep trailing-blank line semantics when
      stripping tail terminators for lists so tight/loose parsing matches.
      Safe existing list/setext fixtures remain incremental; no new incremental
      cases; splitter unit 19/19, parity widget 11/11, incremental work 19/19,
      analyzer clean, ratchet 3/3 (one test file per process). No paired
      measurement run; G8 remains unchecked/open and the measured series stays
      as is for the coordinator's real-data re-check.

- [x] (26, Re-check 10 blank-separator guard) Added `Title\n-\n\n- a\n\n` and
      `Title\n-\n\n-` to the unsafe sticky-fallback every-prefix oracle
      red-first. The blank-separator commit path now remembers a committed
      paragraph containing a list-ambiguous `-` setext underline; the next
      nonblank line (finalized or trailing incomplete) is checked before
      normal handling, taking sticky `setext_list_boundary` fallback when it
      is a list marker and clearing the pending ambiguity on any non-list
      boundary. Existing `Title\n-\n\n` commit and `Title\n-\n\nNext` safe
      cases remain incremental; no new incremental cases. Splitter oracle
      19/19, parity widget 11/11, incremental work 19/19, ratchet 3/3,
      analyzer clean (one test file per process); no measurement run; G8
      remains unchecked/open.

## Acceptance Criteria

- [x] Given a safe streaming assistant answer split into multiple rendered
      revisions, when completed blocks are appended, then each completed block
      source is parsed and built once and the trailing block alone parses
      live as Markdown (no plain-text phase).
- [x] Given an unchanged mounted row, an unrelated parent publication, a
      same-revision re-pump, an in-budget remount, promotion of an unchanged
      tail, and the exact distinct-ID settle (`thinking_step-1` →
      `answer_step-1`) with identical final text under budget, then zero
      additional parses/builds/source units occur for eligible unchanged
      completed blocks.
- [x] Given any safe input prefix or bounded chunk partition, when the
      incremental path renders it, then its AST/render output matches the
      locked single-document parser/render baseline; on the first revision
      containing an unsafe construct the row lineage switches to whole-document
      fallback with exact output parity and reported fallback work.
- [x] Given theme, `TextScaler`, width, locale, ambient `Directionality`, or
      builder configuration changes while mounted, children rebuild with zero
      AST reparses; a late Arabic tail flips earlier English inline code to the
      bidi-safe span with zero reparses and the exact whole-message predicate.
- [x] Given selection, clipboard, link, driver-text, geometry/spacing, and
      source-copy checks across completed and tail blocks (including bidi and
      inline code), output matches the single-document baseline and copy uses
      latest canonical `event.text` verbatim.
- [x] Given #566/#570 timelines (interior terminal insertion, scoped replay
      retaining earlier turns, steers/send-now/Stop/Delete rows, fork), row
      order, keys, text, fork payloads, and scroll offsets stay canonical and
      renderer state never leaks across rows or flushes unrelated rows.
- [x] Given cache pressure, oversize blocks, forced hash collisions, duplicate
      equal blocks, and scope/ownership reset, bounded caps and pins hold,
      AST mutation is prevented by defensive cloning, duplicate blocks share
      parse data with distinct widget identity, and scope changes clear the
      handoff without changing the timeline key or resetting scroll.
- [x] Automated coverage proves all above with focused unit/widget tests; no
      test-only production bypasses, no hard-coded UI strings, no raised size
      ratchet, and no unmeasured performance number quoted as measured.

## Definition of Done

- [x] Analyzer: `cd client && fvm flutter analyze` passes.
- [x] Focused tests: every new/updated test file passes in its own process;
      affected existing regression files pass one per process.
- [x] Documentation: QA page, technical reasoning/Markdown doc, `docs/llms.txt`,
      QA index, and owning presentation contract updated where durable.
- [x] Manifest/lock: direct `markdown: ^7.3.1` classification-only diff
      reviewed.
- [x] Graph maintenance: run `graphify update .` after code changes if the
      graphify index is present.
- [x] Delivery: task checklist updated per gate, commits pushed, draft PR has
      `Closes #530` and mandatory labels, no attribution lines.
- [x] G8 measurement merge gate: evidence recorded or merge withheld and
      reported honestly as blocked.

## Follow-ups

- #528 structural list/projection/replay handling stays its own owner and is
  identical on both measurement arms; #530 owns block/render work only.
- Incremental exact whole-message direction/range-read and element-preserving
  settle remain evidence-gated follow-ups, not T5.
- Weak-host (real Windows reference or genuinely weaker host) performance
  measurement: **UNMEASURED** unless available for G8.
- Any renderer dependency swap/version drift and `remend`-style synthetic
  delimiter display are out of scope.
- #566 steer/send-now/Stop/Delete draft-recovery behavior is adapted to and
  preserved, not redesigned.
