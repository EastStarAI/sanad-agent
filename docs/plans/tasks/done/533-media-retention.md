---
title: "533 — Conversation media retention for the lifetime of its message"
issue: 533
status: in-review
current_gate: delivery
remaining: "Draft PR CI and maintainer review; no live retention or full-suite verification"
---

# Task 533 — Media retention for a surviving message

## Goal

A conversation image produced by `view_image`/`system_screenshot` stays viewable and
downloadable for as long as its owning message stays in conversation history —
through more turns, context compaction, reopen, daemon restart, and fork — because the
Agent keeps a protected durable copy of the verified bytes before the inline image
payload is pruned from canonical history. Model-context pruning stays bounded; only the
conversation copy is durable.

## Locked decisions and scope

- Media that belongs to any surviving visible message stays available. No age policy,
  no cloud persistence, no source-file re-read, no second tool execution.
- Provider input stays bounded by the same window (three completed assistant turns and
  the 24 MiB retained cap), but bounding is applied to the request copy. Canonical
  pruning only removes a payload that already has a durable copy, so a displayed image
  is never destroyed to satisfy the window.
- Already-pruned bytes cannot be recovered and no downgrade contract is promised.
- The durable store is Agent-owned, session/message scoped, and never public: no path,
  byte, or credential enters events, history projections, logs, or database rows.
- Binary-free metadata (`Message.metadata['tool_media']`) carries the authoritative
  live media identity per persisted image block. Retrieval resolves through that
  identity, never through a recomputed block-index fallback.
- No base message schema change, no public envelope change, and no change to existing
  cache/control policies. The user attachment store stays a separate owner.
- Fork copies tool media and adopts user attachments so a copied message keeps its own
  bytes independently of the parent; deletion removes only bytes no surviving message
  owns.
- Out of scope: changing the retention window itself, provider wire formats,
  cloud-hosted media storage, media editing, recovering pruned bytes, and any Client UI
  change.

## Gates

### G0 — Discovery
- [x] Read the owning contracts (`AGENTS.md`, `agent/AGENTS.md`, engine/core/evolution
      and interfaces child contracts) and `docs/technical/multimodal_tool_results_and_view_image.md`.
- [x] Confirm the defect surface: `HistoryImagePruner` replaces `ToolImageBlock` in
      place, `ViewImageMediaMetadata.project` then reports `unavailable`, and the local
      and hosted retrieval routes resolve only against the live block.
- [x] Reject alternatives: no blob table/schema widening, no envelope change, no
      rewrite of the model-facing pruner policy.

### G1 — Durable media store and identity
- [x] `PersistedToolImageMedia` byte-free reference model with strict parsing (identity,
      MIME, dimensions, block position, digest, size; a malformed entry invalidates the
      list).
- [x] `ToolResultMediaStore`: `<SANAD_STATE_HOME>/tool-media/<session>/<media_id>`,
      `0700`/`0600` on Unix, atomic `.partial` promotion, verified magic bytes only,
      idempotent re-save, jailed session/media ids, verified read with digest/length/MIME
      checks.
- [x] Durable write is owned by `pruneHistoryWithDurableMedia` (engine/runtime), which
      persists each media-tool image through the store inside the prune decision and
      then records the reference in message metadata. Keeping this in a collaborator
      also keeps `AgentRunner` inside its size ratchet.
- [x] Record the live media identity (`SHA-256(session NUL tool_call NUL block_index)`)
      in binary-free message metadata.
- [x] No bytes/paths leak from a pruned row: its canonical JSON contains no base64, the
      public media descriptor stays byte-free, and the media route returns only
      authenticated bytes with `private, no-store`.

### G2 — Retention through pruning, compaction, restart, reopen
- [x] Both prune triggers (completed-turn count and 24 MiB cap) persist before replacing
      the inline block.
- [x] Projection prefers the live block and otherwise resolves from the reference with
      `available` availability, unchanged media id, MIME, and dimensions.
- [x] Local authenticated route resolves durable media by exact session + device + media
      identity from a pruned row.
- [x] Hosted relay resolves the same durable media through the same resolver.
- [x] Store failure or an unwired store never destroys the only copy: the block keeps its
      inline payload and its stable available identity, no reference is invented, and the
      canonical list is returned untouched (retained inline bytes may cross the cap).
- [x] Model-facing bounding is projection-only: `HistoryImagePruner.projectForModel`
      (applied by `RunnerContextProjector.providerConversationMessages`) omits
      out-of-window payloads on a copy, byte-free, without touching canonical rows.
- [x] Session deletion releases only that session's owned media; the opportunistic sweep
      removes session directories with no owning session and interrupted partials.
- [x] Compaction never rewrites canonical rows, so the durable copy and reference survive
      while the provider input omits the image.
- [x] A recorded reference is verified through the store before it may replace surviving
      inline bytes. A stale or unreadable reference is re-persisted from the inline bytes
      when possible, and otherwise the inline bytes and the original metadata stay.
- [x] Malformed `tool_media` metadata is never rebuilt from a partial read: the block
      keeps its bytes, sibling metadata keys stay, and the skip is counted in
      `HistoryImagePruneResult.skippedBlocks`.

### G3 — Fork and attachment independence
- [x] Focused regression proves the pre-fix gap is closed: an unwired store, a refused
      copy, or a copy that fails after writing now returns `mediaUnavailable` with no child
      at all, instead of publishing one whose copied media/attachments point at the parent.
- [x] Fork copies tool media into the child's own store scope.
- [x] Fork adopts copied user attachments into child-owned rows and payloads.
- [x] Deleting the parent leaves the child's copied media and attachments intact; the
      child's own deletion releases only its own bytes.
- [x] Fork is atomic on bytes, not just rows: an available persisted image whose child
      copy is refused, a copy that fails after writing, an unwired store, or an available
      attachment whose bytes cannot be adopted returns `mediaUnavailable` with no child
      session, no child-owned media directory, and no promoted attachment directory.
      Honestly unavailable legacy references are copied as-is and promise no restoration.
- [x] Rollback releases only files this attempt promoted for the child; parent rows,
      bytes, and references are never touched.

### G4 — Verification and documentation
- [x] Independent deterministic fixture `agent/test/engine/conversation_media_retention_test.dart`
      (no shared helper file with the Issue 481 fixture) covering both prune triggers,
      durable/model separation, multiple block layouts, restart/reopen from persisted
      JSON, failed/unwired store retention, projection-only model bounding, a later
      successful prune of those same bytes, deletion, fork (pruned and unpruned), and
      local/hosted retrieval parity.
- [x] `fvm dart analyze` clean; the final revision is verified only by the named focused
      set: retention fixture (relay, local serving, canonical serialization,
      fork/attachments, projection, stale-reference recovery), pruner fixture, projection
      builder, fork command/service contracts, and the size-ratchet guard.
- [x] `docs/technical/multimodal_tool_results_and_view_image.md` updated; the owning
      `agent/lib/{engine,evolution,core,interfaces}/AGENTS.md` invariants updated where
      the retention law changed.
- [x] `graphify update .` in this worktree (worktree-local `graphify-out`, gitignored; the
      primary checkout's graph was not touched).

## Acceptance criteria

- [x] Given a media message older than three completed turns, when the pruner replaces
      its inline image, then the media identity it published live still resolves to the
      same verified bytes.
- [x] Given retained inline media above the 24 MiB cap, when the cap prunes the oldest
      completed images, then each pruned image still resolves and the retained model
      payload shrank.
- [x] Given a compacted or model-projected turn, the durable copy and its reference are
      untouched while the model input carries no pruned image payload (canonical rows
      are never rewritten by compaction; the canonical JSON assertion covers the model
      source).
- [x] Given a result whose image block sits at a non-default index, the recorded identity
      is the live one and retrieval stays stable across the rewrite; a second image block
      records its own index-derived identity.
- [x] Given a daemon restart or history reload from persisted JSON with no source object,
      the media route returns the same bytes, MIME, and length for the owning session.
- [x] Given a failed write or an unwired store, the canonical message keeps the exact
      authorized bytes and the same available media id, no reference is invented, the
      model projection for those out-of-window images is byte-free, and canonical JSON is
      unchanged; a later successful prune persists those bytes under the same identity.
- [x] Given a forked conversation, deleting the parent leaves the child's copied media
      and attachments resolvable, and deleting the child releases only its own bytes. An
      unpruned parent forks its inline payload with a child-owned live identity, so the
      child never depends on the parent store.
- [x] Given an unauthenticated or foreign-device/session media request, no bytes are
      returned and no store path appears in a response.

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/`.
- [x] Focused suites pass; no full suite, no live provider or runtime verification.
- [x] Documentation and contract updates landed in the same change.
- [x] File-size ratchet unchanged (no allowlist entry added or raised).
- [x] No commit, push, PR, or GitHub mutation from this task.

## Evidence

- `fvm dart analyze` → `No issues found!`
- `fvm dart test test/engine/conversation_media_retention_test.dart
  test/engine/history_image_pruner_test.dart
  test/interfaces/platforms/sanad_gateway/session_fork_command_handler_test.dart
  test/guards/file_size_ratchet_guard_test.dart` → 36 passed (17 + 9 + 7 + 3) on the final
  revision; the handler case proves the internal media failure surfaces as the existing
  public `failed` outcome with no child.
- `fvm dart test test/interfaces/runtime/session_fork_service_test.dart
  test/evolution/model_projection_builder_test.dart` → 40 passed.
- Coordinator rerun on the final patch for delivery: `dart analyze` clean and 76 named
  focused tests green, covering restart/reopen, compaction, storage failure, and
  fork/parent-delete. No live runtime or manual retention test was run; the owner waived
  those for this delivery, so live retention remains unverified.
- Earlier runs of these sets (23 and 29, 46) predate the wire-mapping and
  fork/prune-reference revisions recorded above.
- `fvm dart test test/evolution/model_projection_builder_test.dart` alone → 23 passed; its
  in-range image-pruning case now records a durable reference, matching the law.
- Earlier wider runs on the pre-revision implementation: `test/engine test/interfaces
  test/guards` → 1891 passed; `test/evolution test/capabilities/screenshot_tool_test.dart`
  → 530 passed. Those predate the failure-path revision, which was re-verified only with
  the named set above.

## Final snapshot-review revision

- Fork publication now fails closed on bytes: an internal `mediaUnavailable` reason, no
  child row, and a rollback that deletes the child media directory plus every attachment
  directory the attempt promoted. The two decisions that used to be ignored
  (`copyForForkSync == false`) or skipped (unwired store) now abort the fork. The public
  fork vocabulary stays closed: `_outcomeName` maps the internal reason to the existing
  `failed` outcome, and a command-handler test proves that mapping on the wire.
- Canonical prune verifies an existing reference with a synchronous verified read before
  it may drop inline bytes, and falls back to persisting the inline payload under the same
  published identity. A failed re-persist keeps the inline payload and its original
  metadata.
- Malformed reference metadata short-circuits the transform for that message so a valid
  sibling entry can never be silently dropped.
- Performance, accepted residual rather than silently optimized away: prune adds no I/O in
  the steady state (an already-pruned row has no inline block to verify); recovery adds one
  verified read per recovered block. A fork copy still performs three reads and four
  SHA-256 passes per image (reference verification, copy verification, write digest,
  post-write durability check) plus one write and two `chmod` calls on POSIX. Measured on
  this host with a 4 MiB image: `readVerifiedSync` 29.8 ms/op and a bare SHA-256 of the
  same bytes 22.9 ms/op, so the worst-case per-image fork cost is roughly 0.11 s and a
  recovery step is roughly 0.03 s; typical tool images are far smaller. The duplicate
  hashing is retained deliberately because removing it would move digest ownership out of
  the store.
- Held amendments are applied now that the Issue 481 writer is idle: the retention steps,
  durable-reference bullet, fork paragraph, and test-coverage line of
  `docs/technical/multimodal_tool_results_and_view_image.md`; the fork rule in
  `agent/lib/evolution/AGENTS.md`; the prune/reference bullet in
  `agent/lib/engine/AGENTS.md`; and the malformed-metadata rule in
  `agent/lib/core/AGENTS.md`. The hosted-transport section was not touched. The task plan
  was added to `docs/llms.txt` because the wiki lint contract requires every doc to be
  indexed.

## Follow-ups (not done, recorded honestly)

- Media referenced by a message row that later disappears through a history-shape rewrite
  keeps its bytes until the session is deleted. This is bounded by the session lifetime,
  never deletes a referenced copy, and needs a per-session reconcile if disk use matters.
- Only the first image block of a result is surfaced by the current single-card client
  projection; later blocks are recorded and retrievable by identity but not displayed.
- Retaining the only copy can leave inline history above the 24 MiB window until a
  writable store is available. That is the accepted cost of never destroying a displayed
  image; the provider request stays bounded because the projection omits it.
- A non-media tool's image block has no conversation media identity, so it is never
  persisted and never pruned; it is bounded only in the model projection.
- No live daemon/client or provider verification was run (out of scope for this brief), so
  the live gates stay open by instruction rather than by omission.
- Hosted relay store resolution in production goes through the DI registration; tests
  inject the store explicitly.

## Current status

Implementation, focused verification, documentation, and the graph refresh are complete.
Canonical history keeps the only copy of a displayed image when the store is unwired,
rejects a write, or holds a stale reference; the provider request is bounded on a copy
instead. A fork fails closed instead of publishing a child whose copied bytes it cannot
own, and reports the existing public `failed` outcome. Delivery is a single commit on
`feat/533-media-retention` with a Draft pull request against `main`; CI and maintainer
review remain pending, and live retention was not tested.
