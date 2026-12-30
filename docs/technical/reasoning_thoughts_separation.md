---
title: "Reasoning, Thoughts, and Final Answer Separation"
description: "Protocol, adapter normalization, history, and state for assistant surfaces. Streaming text shares the final-answer Markdown look; provider reasoning is a transient live-only row never rebuilt from history."
---

# Reasoning, Thoughts, and Final Answer Separation

## Overview

Sanad keeps three assistant surfaces semantically distinct while sharing a
quiet primary reading experience:

1. **Reasoning** is visible provider reasoning extracted into
   `Message.reasoning` from structured fields or supported tagged blocks.
2. **Thoughts** are ordinary non-terminal assistant text carried in
   `Message.content` for generic streams or the typed `Message.thought` channel
   when a provider exposes commentary separately.
3. **Final Answer** is terminal, primary user-facing `Message.content`.

The protocol distinction protects history and lifecycle correctness. The UI renders each surface through the same primary Markdown component while
keeping labels, identities, and final-only actions distinct.

## Agent Protocol

| Canonical event | Source | Lifecycle |
|---|---|---|
| `reasoning_stream` | Non-empty `Message.reasoning` delta | Running |
| `reasoning` | Persisted `Message.reasoning` | Done |
| `thought_stream` | Non-terminal `Message.content` delta | Running |
| `thought` | Persisted non-terminal `Message.content` | Done |
| `final_answer` | Terminal `Message.content` | Done |

`AgentToCanonical` classifies reasoning from a present
`Message.reasoning` field, never from its visible weight: a chunk that is only
whitespace stays on the reasoning stream because its ordinal was already
allocated on that key. Missing or empty ordinary content never implies reasoning.
`SessionTurnExecutor` routes reasoning callbacks to `TurnEventPublisher`, which
publishes them through that field while answer chunks remain in
`Message.content`. OpenAI-compatible, Anthropic Messages,
Ollama Chat, and Codex Responses adapters all normalize visible reasoning to
this same contract; provider-specific structured fields, codecs, and SSE
accumulators never reach the interface layer.

Every streaming row above carries the optional `stream_seq` of its delta. The
counter is owned by the active run and keyed by stream kind plus
`model_step_id` (falling back to `run_id`), so reasoning and ordinary assistant
text in one model step never consume each other's ordinals. A terminal row
(`thought`, `final_answer`, `reasoning`) and every hydrated history row carry no
ordinal. A suspended-resume continuation publishes the same two streaming
surfaces as a live turn: provider reasoning resumes as `reasoning_stream`, never
as ordinary text.

Ordinal continuity is claimed only inside one live run and one model step. A
resumed continuation begins a fresh model step before it streams anything, so
its keys start at `1` under a new step identity; the Client is never handed a
reused key whose numbering restarted. Sequence counters are in-memory only: no
durable state, column, or migration carries them, and nothing claims continuity
for the same key across a daemon restart.

When one persisted assistant message contains both reasoning and content,
history replay emits distinct rows. A tool-bound message emits reasoning and
thought rows before its tool calls. A terminal message emits reasoning followed
by its final answer.

### Tagged reasoning fallback

The OpenAI-compatible adapter recognizes streamed and non-streamed
`<thought>...</thought>`, `<think>...</think>`, `<mm:think>...</mm:think>`, and
`[THOUGHT]...[/THOUGHT]` blocks, including markers split across chunks. The
stream parser buffers only an undecided opening marker or a suffix that may be
the start of a split closing marker; confirmed reasoning is emitted immediately
through `Message.reasoning` while the provider is still generating. Post-tag
answer text then passes through `Message.content`. Marker pairs are removed, so
closing tags cannot leak into the visible answer. This incremental behavior is
required for transient reasoning UI: a tool event must not be able to supersede
the first reasoning row before all tagged reasoning has even been delivered.
Structured reasoning remains preferred over tagged fallback, and opaque
continuation state remains separate.

### Codex Responses phase routing

Codex Responses exposes visible assistant work through multiple typed channels.
Sanad preserves those semantics instead of flattening them into reasoning:

| Codex source | Message field | Canonical stream |
|---|---|---|
| reasoning summary delta or `phase=analysis` | `Message.reasoning` | `reasoning_stream` |
| `phase=commentary` | `Message.thought` | `thought_stream` |
| `phase=final` or `phase=final_answer` | `Message.content` | `final_answer` at completion |

`Message.thought` is streamed through its own callback and never contributes to
the runner's final-content accumulator. It is persisted independently so
history hydration can emit a thought row before tools or a final answer.
Multiple reasoning-summary parts are separated by one blank Markdown line when
their `summary_index` changes; deltas within the same summary part remain
contiguous. This prevents adjacent bold summaries from producing malformed
`****` boundaries.

### In-flight snapshots

The in-flight projection stores one active text stream per session.
`TurnEventPublisher` updates this projection once at the stream source, before
`GatewayManager` fans the immutable response out to local and cloud platforms.
Protocol translation is side-effect free, so adding another transport cannot
append a chunk again. Chunks append only when canonical event type, run id, and
model-step id match. A transition from reasoning to ordinary answer text
replaces the snapshot instead of combining the two surfaces. Durable history
restores both after commit.

The projection is also the ordering anchor. Each delta is appended with the same
`stream_seq` the response carries, and the snapshot reports the last one it
includes (`stream_seq`) together with `snapshot: true`. A consumer that adopts
the snapshot therefore knows exactly which deltas its text already contains and
can drop a late or duplicated copy of any of them, without guessing from the text
itself. A producer that stamps no ordinal leaves the field absent; the snapshot
flag still marks the text as whole. Nothing about this is durable — no history
row and no table column carries stream sequence metadata.

### Late-steer completion

When a steer is accepted after an assistant model step has already completed,
that pre-steer content is superseded only for model continuation semantics. The
runtime publishes the same segment as a completed `thought` before clearing the
terminal accumulator and starting the next model step. History hydration maps
the persisted `superseded_by_steer` assistant message to the same completed
thought, preserving live/history order instead of dropping visible content.

### Terminal classification in history

History hydration, session search, and the live path agree on one notion of a
terminal reply, owned by `TerminalAssistantClassifier`
(`agent/lib/evolution/db/terminal_assistant_classifier.dart`). A candidate is
an assistant row with no tool calls that no steer superseded. A candidate is
the turn's terminal reply when it carries the durable `terminal_work_item_id`
stamp, or when the next active row of the **same session** is absent or a
root user input. The fetched page boundary never decides it: the history page
carries the first active row after its newest row (`followingMessage`).

A terminal reply hydrates as `final_answer` with its identity fields
(`message_id`, `turn_id`) and statistics (`usage`, `model`, `model_display`,
`provider`, `context_tokens`, `context_usage`, `runtime_ms`). That is what the
footer and Fork need. Commentary followed by more assistant output in the same
turn, or by a steer, stays a `thought` with a copy action only.

The partial answer a user's Stop stored (`metadata.stopped: true`) is that
turn's terminal reply: it hydrates as `final_answer` and carries
`metadata: {stopped: true}` on the wire, so the Client keeps the stopped mark
across reopen and hydration. Stream text saved after a failed run
(`metadata.interrupted: true`) stays a `thought`: it is provider context only,
never the answer of its turn.

## Client Mapping and Identity

| Wire event | Client kind | Timeline identity prefix |
|---|---|---|
| `reasoning_stream`, `reasoning` | `EventKind.reasoning` | `reasoning_` |
| `thought_stream`, `thought` | `EventKind.thinking` | `thinking_` |
| `final_answer` | `EventKind.finalAnswer` | final event identity |

Reasoning and thoughts may share a `model_step_id`, but distinct prefixes stop
one stream from overwriting the other. Empty or whitespace-only thought and
reasoning streams are discarded.

## State Reconciliation

- `reasoning` is a **transient, live-only** surface. It exists in the visible
  timeline only while its stream is `running`.
- **Any** successor event that advances the turn — a matching tool call, a
  `thinking`/thought stream, a final answer, or a new user message — **removes**
  the running `reasoning` row from state instead of finalizing it. Matching
  follows the turn identity (modelStepId, else runId, else sessionId).
- A matching tool call completes running thought rows.
- A matching final answer removes only the superseded ordinary running thought.
- History hydration (`ConversationState.setHistory`) **never rebuilds**
  `reasoning` rows, so a session reopened from the DB never renders them. This
  is a performance invariant: reasoning is excluded before any widget is built.
- Stop and cleanup operations treat running reasoning and thoughts as transient.
- Each session projects at most one running row per assistant stream kind. A
  newer reasoning identity replaces a stale concurrent reasoning row without
  removing the distinct thought surface.
- History reconciliation permits current running chunks to merge with the
  latest in-flight projection.

## Shared Primary UI

### Markdown content

`thinking` (Thoughts) and Final Answer pass through the application-owned
`AppMarkdownRenderer` boundary. Static callers keep the locked single-document
`MarkdownBody` renderer; running and completed assistant rows use assistant
block mode with the same complete effective `MarkdownStyleSheet`, link
handling, inline-code builder, and block spacing. Completed blocks are parsed
and built once and reused from a bounded conversation-scoped parse handoff
keyed by presented device, session, `historyOpenRevision`, and account
ownership epoch; only the trailing block renders live Markdown on each
streaming revision. A conservative finalized-line splitter promotes
blank-closed paragraphs, blank-terminated ATX headings, and closed fenced code
blocks; the first unsafe or unproven construct switches that row lineage to
sticky whole-document fallback with exact output parity. There is no plain-text
phase, masking, or synthetic display. Whole-message direction and RTL are
exact memoized predicates owned by the row: a late Arabic tail flips earlier
LTR inline code rendering as a child rebuild without reparsing the cached AST.
The block renderer keeps one stable wrapper so a single completed block is not
remounted when the live tail appears.

The inline-code builder returns a `Text.rich` so MarkdownBuilder merges it into
the paragraph's single rich text; any other widget becomes a separate `Wrap`
child and breaks text flow around the chip. LTR-only messages keep a
single-line `WidgetSpan` chip only while the code fits on one paragraph line;
wider code falls back to the padded styled `TextSpan` flow along with messages
containing RTL text, using the same monospace code colors, because Flutter 3.47
lays multiple `WidgetSpan` placeholders out in source order instead of bidi
visual order and a wrapped `WidgetSpan` child exceeds the package's forced
paragraph strut height. Arabic-direction code spans follow the paragraph's RTL
order, while LTR code spans are isolated with LRI/PDI so leading punctuation and
paths stay LTR. The former progressive Markdown dependency has been removed, so
conversation content has only one Markdown implementation.
`AppMarkdownRenderer` does not synthesize newline or content-length milestone
keys; timeline identity remains owned by the surrounding canonical event tile.
There is no content-length threshold and no separate card, disclosure,
measurement probe, bounded viewport, or nested scrollbar for streaming text.
Long content grows naturally inside the conversation timeline. Programming and
untyped code blocks are LTR and open their horizontal viewport from the left.
Fenced `text` blocks detect their own content direction and use it for both text
layout and the horizontal leading edge. Their shrink-wrapped header anchors the
language label left and the block copy action right without widening short
content to the message width.

Final Answer may append response metadata below the shared renderer. The
streaming `thinking` surface does not receive that metadata but keeps a copy
action below its own content.

A stopped answer shows one quiet line between its text and that footer:
`StoppedReplyMarker` (outlined `Icons.stop_outlined`, small, muted) with the
localized sentence `replyStoppedHere`. It is a statement, not a control: no
background, hover, pressed state, tooltip, or focus stop. The rest of the
bubble is unchanged, and the line appears only when the event carries the
typed stopped mark. Whatever text the user saw on the screen when they pressed
Stop, streamed progress or commentary included, stays with the reply: in the
committed row of that model step when it already exists, otherwise in the
stopped row Stop stores.

### Stream labels

- The streaming `EventKind.thinking` surface renders **without any header
  label or icon** — it looks exactly like the final answer body, minus the
  metadata footer. (The transient `Thinking`/`Thoughts` labels were removed.)
- `EventKind.reasoning` never renders as a Markdown bubble or independent event
  tile. While running it feeds one compact, non-expandable
  `ConversationActivityTile`: a small spinner, a dim `Thinking:` prefix, then
  the first five words of the streamed reasoning content. The candidate must
  remain latest for one full second before replacing the text directly; Activity
  never receives the generic event-entrance or a text-transition animation, and
  burst intermediates never render. The tile is projected only at the current
  timeline tail while authoritative attention is running/resuming. Ask-user and
  non-tool boundaries prevent later reasoning from being inserted beneath an
  older group, and unsafe/non-executing states remove it immediately. A
  standalone tool never gets a duplicate activity row. It has no copy action,
  disclosure, or Markdown body. Once a successor event arrives, reasoning is
  removed from state (see State Reconciliation), so it is never seen after the
  live stream or from history.

Final Answer has no stream label.

### Conversation scrolling

`BrainActivityView` owns the single conversation `ScrollController`. The
streaming `thinking` surface never creates an inner controller or implements
independent auto-follow, pointer-overflow handoff, or scroll-notification
interception. The compact `reasoning` row is a fixed-height single line and
does not drive scroll growth.

Streamed assistant rows (`thinking` and `finalAnswer`) pass through the
presentation-time reveal boundary (`StreamedMarkdownReveal`). The latest
canonical text is only a target: one lazy vsync ticker advances a
`StreamRevealBuffer` in whole grapheme clusters with carried fractional credit
(base 40 graphemes/s, τ = 250 ms catch-up, 1200 graphemes/s cap, 100 ms frame
delta clamp), so provider chunk timing never becomes a visual line jump.
Chunk arrivals change only the target; a frame resolves at most one committed
display tuple (prefix length, checked `StreamTextView.prefix` view/data, and
canonical direction/RTL) and retains the identical tuple while the cursor has
not advanced. Fenced code blocks and pipe tables reveal line by line uniformly
with all other content; the earlier D3 whole-block hold/release path is removed
(owner supersession 2026-12-19), and incomplete syntax flushes on terminal or
bypass. Terminal, reduced-motion, and reset precedence always win over a staged tick.
The scoped flush matrix flushes affected retained assistants on
active→idle/end, same-ID non-running status, current-run errors, and an
explicit UI Stop admitted before transport work awaits, bypassing pacing for
that run including later deltas; new runs reset admission, pending navigation
(`composerSessionId != sessionId`) flushes old rows before swapping, distinct-ID
settle renders full canonical text on its first build, and switch/unmount
cancels without publishing in `dispose`. Reduced motion is reactive through
`MediaQuery.disableAnimationsOf`, platform `AccessibilityFeatures.reduceMotion`,
and `didChangeAccessibilityFeatures`; toggle-on flushes, cancels in-flight
pacing/scrolling, and direct-pins only while following, while toggle-off never
hides visible text. The existing 220 ms `AgentEventEntrance` stays independent.

When streamed content grows while the conversation is following the bottom,
`ConversationTailFollow` owns a bounded continuous pixel follower. Each
rendered frame applies at most one `12` logical-px correction toward the
post-layout tail extent, combining a time-based smoothed tail-growth velocity
(1500 ms time constant, 50 ms max frame delta) with a bounded proportional
residual correction (2.5/s), with no overshoot and no restarted `animateTo`; it
keeps converging while a residual remains even after text stops. A single new
line is therefore spread over the next-growth interval instead of being
consumed in two frames, while large content growth keeps a comfortable bounded
pace. Only the manual-return check uses a `24` logical-px tolerance; opening,
keyboard resize, explicit latest, and mobile exact-bottom rules are unchanged.
Real upward intent releases follow immediately, a near-tail manual release
rearms, and desktop mouse-wheel and trackpad pointer scroll ends use the same
manual-return path (their null-`dragDetails` start notification is not treated
as programmatic). A manual return within that tolerance re-arms follow while
streaming continues even when streaming growth advanced the scroll generation
during the gesture; the persisted-anchor token still keeps its originating
generation, and programmatic `jumpTo`/nested callbacks neither rearm nor
persist an anchor. A structurally new non-pacing agent row
keeps the normal-motion ease-out follow animation, with its duration scaled by
distance (`1000` logical px/s, bounded `120–900 ms`) rather than fixed; a paced
row takes over and invalidates pending structural animation completion so only
one scroll path writes a frame. If the user has scrolled away from the bottom,
the ordinary conversation policy is respected for every event kind.

## Source-grounded decisions

The design was informed by two pinned external reference implementations under
evidence ID `55`, especially typed reasoning separation, normal Markdown
rendering, lifecycle-derived labels, and outer sticky-bottom behavior. Sanad
adopts those principles without a nested reasoning viewport.

## Invariants

- Reasoning never enters final-answer content or shares its timeline identity.
- `thought_stream`, `reasoning_stream`, and `final_answer` remain mapped to
  `EventKind.thinking`, `EventKind.reasoning`, and `EventKind.finalAnswer`.
- Codex commentary never enters reasoning or final-answer content.
- Distinct Codex reasoning-summary parts retain a valid Markdown boundary.
- `thinking` (Thoughts) and Final Answer share one primary Markdown renderer
  boundary; assistant rows render completed blocks once, keep the trailing
  block live Markdown, preserve exact whole-message direction/RTL as a render
  invalidation, and hand off parse state through the conversation-scoped
  bounded cache; reasoning never renders as a Markdown bubble.
- `thinking` renders with no header label or icon; reasoning feeds only the
  transient, single-line `ConversationActivityTile` (`spinner + "Thinking:" +
  first five words`) while running and never creates an independent timeline
  row.
- `thinking` never receives Final Answer metadata but retains its own copy
  action; the transient reasoning row has no copy action.
- Reasoning is removed from state when any successor turn event arrives and is
  never rebuilt from history — it is excluded before widget construction.
- No streaming or reasoning row owns a ScrollController, viewport, disclosure,
  or content measurement lifecycle.
- Conversation streaming follow is owned only by the outer timeline.
- At most one running row per assistant stream kind is projected per session;
  thoughts and reasoning remain independent.
- Empty stream events never create timeline bubbles.
- Supported reasoning tags never appear in final answer content.
