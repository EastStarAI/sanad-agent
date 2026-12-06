---
title: "Preserve loaded history across resume and reconnect reconciliation"
status: "completed"
issue: "https://github.com/EastStarAI/sanad-agent/issues/516"
---

## Goal

Keep the pages a conversation has already loaded — and the opaque cursor that
reaches further back — when the shared resume/reconnect reconciliation re-anchors
the open conversation at the durable tail, and keep the presentation's pagination
guards in sync so scrolling up still fetches older history.

Addresses Issue #516, scoped to the Client.

## Locked decisions and scope

- One shared path. Desktop transport reconnect and mobile foreground resume both
  reach `SocketConversationClient.synchronizeAfterReconnect`, so the fix lands in
  that handler plus `ConversationHistoryCommands`. No desktop resume hook is
  added, and no auto-reconnect or lifecycle policy changes.
- Explicit hydration intent. `loadSessionHistory` gains
  `HistoryHydrationIntent.navigate` (default, unchanged replace semantics for a
  real conversation switch, anchored open, and replay hydration) and
  `HistoryHydrationIntent.reconcileTail` (resume and reconnect only). The intent
  is an internal transport parameter: no `ConversationClient`/
  `ConversationRepository` signature changes, so every existing navigation caller
  keeps today's semantics by construction.
- The reconcile decision is made on the response, never on
  `activateSession`'s same-session return. `activateSession` keeps its current
  meaning.
- A retained window is merged only with proof, and every unproven case falls back
  to adopting the authoritative tail (no silent splice, no retained stale rows):
  1. the retained window is tail-anchored (`hasNewer == false`), so it does not
     describe a mid-slice view;
  2. the retained rows and the authoritative page overlap as one ordered slice
     through `CanonicalTimelineReconciler.proveOrderedOverlap`;
  3. only live (running) rows may trail the last proven retained row; those are
     dropped from the merged window and re-projected from the page's in-flight
     snapshot;
  4. the page introduces no compaction lifecycle row the retained window does not
     already carry, because a compaction rewrites durable rows and would make the
     retained rows stale.
- Mid-slice windows (`hasNewer == true`), genuine gaps, newer compaction rows,
  and empty retained windows all adopt the authoritative tail exactly as today.
- Pagination is recomputed from the truth that survives: the newest edge always
  comes from the authoritative page, and the older edge stays with the retained
  window only when the retained oldest row is not covered by the page (it then
  provably extends older). Otherwise the page's own older cursor wins.
- The presentation layer recomputes `hasOlderHistory`/`hasNewerHistory` from the
  repository on every store publication, and both prefetch latches release from
  the returned future (`whenComplete`) instead of only from a loading transition.
- No new UI surface, no scroll-anchor machinery, and no `historyOpenRevision`
  change: the merged window only appends new tip rows below an already-ordered
  retained prefix, so the existing view, controller, and reading position
  survive.
- Out of scope: Issue #521, PR #495, daemon tail-page construction, and cursor
  format. The one wire addition in Phase 2 is the additive
  `displayed_history_generation` field on the existing `session_history` payload:
  an older Client ignores it and an older daemon omits it.

## Phase 2 — rewrite-only displayed-history generation

The Phase 1 merge proof is identity based, so a daemon rewrite that keeps the
same `message_id`s (an in-place earlier-row rewrite) can still leave retained
rows stale while the overlap proof passes. Phase 2 closes that residual risk with
a durable token rather than content comparison.

- Agent-side law. `sessions.displayed_history_generation` is written by exactly
  one owner, `DisplayedHistoryGeneration`, inside the owning write transaction. It
  moves only on a visible non-append mutation: an in-place rewrite of an earlier
  displayed row, a rewrite that loses displayed rows, or superseding/deleting an
  active row. An append-only save, a rewrite confined to the newest displayed row,
  and every model-projection write leave it still. The bump is decided by effect
  at the write owner, never by a caller announcing an intent, because
  `replaceMessages` is also the ordinary turn-save path.
- Persistence and publication. The counter is monotonic per session, never resets,
  survives a daemon restart, and is published as
  `displayed_history_generation` on every `session_history` page.
- Client matrix. The decision is made on the response:
  1. the response is superseded by a newer hydrate, session switch, or reconnect →
     drop it before it touches the store;
  2. the retained window is empty → adopt the page;
  3. the retained window is mid-slice (`hasNewer == true`) → adopt the page;
  4. generations differ → the retained rows are stale by construction, adopt the
     page;
  5. generations equal and the ordered overlap proof passes → merge, keeping the
     retained older cursor only while the page does not cover the retained oldest
     row;
  6. generations equal with no overlap → bounded gap repair of at most four
     consecutive page requests, then merge if a page touches the retained window
     and adopt the page when the repair exhausts;
  7. generation unknown on either side (an older daemon, or a page the daemon could
     not version) → anchored probe: a `history` request anchored on the retained
     oldest row; a coherent answer merges, a refusal adopts the page, and no answer
     keeps the retained window until the next reconnect.
- `navigate` keeps replace semantics and gains no probe, gap repair, or generation
  read.

## Gates

### G0 — Discovery and contract

- [x] Read the Issue 516 study output, the issue body, and the open pull-request
      set (no plan/`516` collision on `origin/main` or in any open PR).
- [x] Read `docs/llms.txt`, `client/AGENTS.md`, and the conversations
      `data`/`domain`/`presentation` contracts.
- [x] Bounded Graphify `explain ConversationHistoryCommands`, then verify every
      cited line in source.
- [x] Confirm the daemon tail page already carries `has_more`, `next_cursor`,
      `has_newer`, `next_newer_cursor`, `history_revision`, and that cursor
      validation is boundary-row plus fingerprint based.

### G1 — Red coverage

- [x] Transport-level tests reproduce the window collapse, the cursor loss, and
      the stale pagination mirrors on the current sources. A temporary probe on
      the pinned commit through the real gateway collapsed 300 loaded rows to
      100 on a same-session refresh; the probe was removed after the evidence and
      replaced by `client/test/unit/services/conversation_history_reconcile_test.dart`.

### G2 — Shared reconcile implementation

- [x] `HistoryHydrationIntent` plus the `reconcileTail` reconcile in
      `ConversationHistoryCommands`.
- [x] `CanonicalTimelineReconciler.proveOrderedOverlap` as the single identity
      overlap proof.
- [x] `synchronizeAfterReconnect` requests the reconcile intent; navigation
      callers stay on `navigate`.

### G3 — Presentation mirrors and latch

- [x] `SessionMessagesCubit` recomputes both pagination flags on every message
      publication.
- [x] `BrainActivityView` releases the older and newer prefetch latches from the
      returned future (proven red without the change, green with it).

### G4 — Documentation, graph, and verification

- [x] `docs/technical/client_conversation_navigation.md` documents the reconcile
      intent, the merge proof, the preserved pagination fields, and the fallback.
- [x] `docs/qa_maintenance/conversation_cache_recovery_qa.md` expects the loaded
      pages and cursor to survive a reconnect.
- [x] Owning conversations contracts state the durable laws (`data/AGENTS.md`,
      `presentation/AGENTS.md`).
- [x] `fvm flutter analyze` clean, the focused suites pass, and `graphify update`
      ran on the isolated change.

### G5 — Rewrite-only generation (Phase 2)

- [x] The agent owns one durable token (`displayed_history_generation.dart`,
      `sessions.displayed_history_generation INTEGER NOT NULL DEFAULT 0`) bumped
      inside the owning write transaction by effect, and the schema snapshot
      fixtures were deliberately regenerated.
- [x] `agent/test/evolution/displayed_history_generation_test.dart` pins the law:
      an earlier-row rewrite moves it, an append does not, a newest-row-only
      rewrite does not, dropping displayed rows does, `history_revision` stays
      independent, and the value survives a restart.
- [x] The page carries the generation and the Client records it for the retained
      window across navigation, restore, and a new session.
- [x] The reconcile matrix (equal, different, unknown, empty, mid-slice,
      superseded) plus bounded gap repair and the anchored probe are implemented in
      `ConversationHistoryCommands`, with the store only reflecting the decision.
- [x] Both client `lib/` files that had to grow were kept inside the file-size
      ratchet (the cubit now fits below its allowlist).

### G6 — Review fixes (Phase 3)

- [x] W1: a suffix replacement moves the generation even when every surviving
      `message_id` reappears, because the re-inserted rows take new `messages.id`
      values (ordering, pagination, and cursor-boundary key). Pinned red→green by
      `a mid-history insert moves the generation when every surviving id remains`.
- [x] W2: an unversioned window whose oldest row is not Agent-issued returns the
      page-authoritative merge instead of the unverifiable window, so the durable
      tip is installed and no unverified prefix is kept. Pinned by
      `adopts the page when the oldest displayed row has no durable anchor`.
- [x] W3: every bridged gap page must report the tail page's generation; a moved
      generation replaces instead of folding two states into one window. Pinned by
      `a bridged gap whose pages disagree on the generation resets`.
- [x] W4: a history page is assembled inside one read snapshot
      (`SqliteTransaction.readSnapshot`), so rows and the generation describe the
      same state. Pinned by
      `a page reads its rows and its generation from one snapshot`, which commits a
      rewrite from a second connection between the two reads.

### G7 — Provenance for unproven windows (re-review W2 residual)

- [x] An unknown prior generation is never upgraded to proven by identity or edge
      overlap. The window is proven only by a bounded authoritative range read
      (at most four reads: the anchored one plus three forward) from its oldest
      displayed row, where every read reports the reconcile page's generation and
      the range reaches the merge boundary; that range's rows become the displayed
      prefix.
- [x] Every unproven case adopts the coherent authoritative page instead of
      keeping unverified rows: no provenance on either side, no Agent-issued
      anchor, a refused or timed-out read, another generation, insufficient
      coverage, a compaction row the window never saw, or a boundary row whose
      content changed.
- [x] The proven window carries the page's generation, so `restored null →`
      `current non-null` is proven once and the next reconnect needs no range read
      (`upgrades a restored window only from a matching authoritative range`).
- [x] Rewritten boundary rows never leave a refused cursor behind: the page's own
      cursor replaces the retained one
      (`a rewritten boundary row adopts the page so no cursor stays stuck`).

## Acceptance Criteria

- [x] Reconciling a tail-anchored 300-message window against a page that contains
      its newest row keeps at least 300 messages, keeps the oldest event id, and
      keeps the older cursor byte-identical.
- [x] The new tail row appears exactly once and the merged window has no duplicate
      event id.
- [x] A subsequent older-page request uses the preserved cursor and introduces no
      duplicate id.
- [x] `hasOlderHistory` and `hasNewerHistory` after the reconcile equal the store
      truth, and a publication that restores `has_more` re-enables scroll-up.
- [x] A mid-slice window (`hasNewer == true`), a genuine gap, and a newly
      introduced compaction row each adopt the authoritative tail without
      splicing retained rows. An empty retained window takes the same `null`
      branch and is not separately asserted.
- [x] A retained window fully covered by the page adopts the page's older cursor.
- [x] A trailing live row is not retained past the proven anchor and the
      authoritative page owns it instead.
- [x] The `navigate` intent still replaces the window.
- [x] A completed older-history request releases its prefetch latch even when the
      cubit short-circuits.
- [x] A response whose generation differs replaces the retained window instead of
      merging it, and no duplicate or resurrected row appears.
- [x] A response whose generation equals the retained one still requires the
      ordered overlap proof, and an unproven gap is repaired with at most four page
      requests before the page is adopted.
- [x] A missing generation runs the anchored probe: coherent merges, refused adopts
      the page, unanswered keeps the retained window.
- [x] A superseded response never mutates the store.
- [x] An append-only save and a newest-row-only rewrite keep the generation, so an
      ordinary turn or streaming update never forces a reset.
- [x] A mid-history insert that keeps every surviving `message_id` still moves the
      generation and changes the suffix row ids, so no retained cursor is reused
      against a dead boundary.
- [x] An unversioned window with no probeable oldest row keeps only the
      page-authoritative merge, and a gap bridge that sees a moved generation
      resets instead of publishing a mixed window.
- [x] A page's rows and its generation are read from one snapshot, proven by a
      write committed from a second connection between the two reads.
- [x] An unknown generation is proven only by a bounded authoritative range whose
      pages all report the page's generation and cover the merge boundary; no
      overlap-only upgrade exists, and a changed boundary row adopts the page so
      paging never stays refused.

## Definition of Done

- [x] `fvm flutter analyze` clean (`No issues found!`), and `fvm dart analyze`
      clean in `agent/`.
- [x] Focused suites green: agent 114 tests (pagination, message identity,
      compaction activation and boundary, schema snapshot, projection builder,
      generation law, repository decomposition), client 131 tests (reconcile 23,
      device commands, history-flag mirrors, reconciler, brain-activity scroll and
      latch).
- [x] `client/test/guards/file_size_ratchet_guard_test.dart` and
      `agent/test/guards/file_size_ratchet_guard_test.dart` green.
- [x] The schema snapshot fixtures were regenerated deliberately with
      `SANAD_UPDATE_AGENT_STATE_SCHEMA_SNAPSHOT=1`; the diff is the single new
      column.
- [x] Documentation updated with the code in the same change (technical runtime
      doc, QA matrix and test map, agent DB contract, client data and presentation
      contracts).
- [x] `graphify update .` executed on the isolated worktree.
- [x] Local commits only: no push, pull request, Issue write, or merge.

## Current status

Phase 1 and Phase 2 are both implemented and verified in this worktree. The
residual identity-proof risk from Phase 1 is closed by the rewrite-only
generation, and a window with no generation of its own is proven only by a
bounded authoritative range read (at most four reads) that carries the reconcile
page's generation; every unproven outcome adopts the authoritative page.
Verification is code-level only: no Client, Agent, runtime, or Home was launched.
The desktop acceptance run (real daemon restart plus reconnect over a loaded
window) is staged for the coordinator and is not run from this session.
