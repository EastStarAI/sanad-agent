---
id: 630
issue: 528
epic: 526
title: Owned immutable timeline snapshot, lineage-aware diff, and incremental projection
status: in-progress
current_gate: G1
remaining_percent: 85
---

## Goal

Remove per-update full-history copies and full re-derivation from the Client conversation timeline: one owner publishes immutable, structurally shared timeline snapshots (copy-free reads, no predecessor chain), consumers receive those snapshots without `List.from`, pending pruning runs in one pass, pending steering self updates are short-circuited only when the queue is provably unchanged, `SessionMessagesState` equality uses exact element-sequence equality with identical-snapshot/shared-chunk shortcuts, and `BrainActivityView` applies tail and stable interior same-id updates through a lineage-aware diff and proof-gated incremental plan while preserving every existing ordering, replay, anchor, reveal, entrance, scroll, and fork behavior.

## Locked Decisions and Scope

1. Re-anchor every symbol and line to the current `origin/main` before editing; record the integration SHA in the PR and in the QA page. Base for budgets and measurement: `origin/main` after #570 and #615 (`cb7eb849` at plan time: `conversation_state.dart` 732, `device_conversation_store.dart` 976, `session_messages_cubit.dart` 1422 allowlisted, `session_messages_state.dart` 245, `session_intervention_coordinator.dart` 700, `brain_activity_view.dart` 1415 allowlisted 1426, `conversation_timeline_projection.dart` 549, `canonical_event.dart` 513).
2. One owner (`ConversationState`) holds `TimelineSnapshot<CanonicalEvent>` with an internal private editor; published snapshots are immutable, never aliased by the editor, and never retained as a predecessor chain. Structural ops share untouched chunk object references; `chunkSize = 64` is the single named constant.
3. **B3 equality law:** state/Equatable message equality is **exact element-sequence equality** using an identical-snapshot shortcut and shared-chunk/identical-element shortcuts. Fingerprints/content tokens may only fast-**reject** unequal content, must hash consistently with equality, and must never prove equality. Independent owners or lineage/revision resets with the same sequence must compare equal; different sequences must compare unequal even at equal lengths or equal revisions. Count exceptional exact comparisons (independent/reset, A→B→A) in tests and defer custom state equality beyond what the stored evidence proves material.
4. **B3 ingress law:** plain mutable `List<CanonicalEvent>` inputs (tests, commands, async listeners) are adopted defensively once at the boundary; caller mutation after publication cannot change a held snapshot. Mutable `metadata`/`tool`/`plan` maps and projected single-event `events` collections are frozen/unmodifiable at construction/copyWith/merge and projection, keeping public signatures and const call sites intact.
5. **B1/B2 apply law:** `TimelineDiff` is lineage-aware (chunk-identity walk from both ends, element-identity fallback within differing chunks) and reports real spans. Fast paths are proof-gated: unchanged content, same-id same-role (tail and stable interior, including promoted-root and pending-steer tail-suffix cases), and proven-new append with exact tail-group state. Visibility/grouping changes, duplicate/overlapping ids, id changes, insertions, removals, reorders, prepends, reconcile, and scoped replay (`hideSupersededTail`, which retains earlier-root rows) use the exact full-projection fallback with a recorded reason. No blind array-index equivalence: map events to items through a snapshot-owned index and group/item identity.
6. **S1 accounting law:** counters report real work at each owning boundary and count index maintenance and member-collection copies too (event→item map builds, id-set builds, `ToolGroupSummary` member scans/copies, queued/retained list copies, state-equality exact comparisons, editor classification scans, per-prune visits, retained slots). No `projectedEventCount` flag substitutes for work, and no test keyed only to a missing class. Only ship larger accumulator machinery (e.g. incremental `ToolGroupSummary` internals) when measured work warrants it; if a full member scan/copy remains for compatibility, count and profile it explicitly.
7. **S3 budget law:** files at their limit get new cohesive owners (pure diff/apply-plan code moves to `presentation/utils/timeline_apply_plan.dart`; extract cohesive helpers from the store/cubit rather than compressing). No line trimming, no raised ratchet caps; lower caps when a file shrinks and remove entries at or under 1000. Preserve #570 turn-block/scoped-replay and pending-steer/send-now behavior and #594 `CompletionPaintObserver`/`ConversationLatencyTrace` wiring and markers.
8. **T4/T5 seam:** structural event/item ownership only. Keep canonical widget keys, selection/copy, links, semantics, and scrolling unchanged; no theme/textScaler/width/RTL/locale input enters the structural snapshot or plan. Renderer Markdown/parse/copy/selection changes belong to T5 (#530).
9. **Parallel-work discipline:** other writers may edit `event_tile.dart`, `home_screen.dart`, `brain_activity_view.dart`, `canonical_event.dart`, `conversation_timeline_projection.dart`, and their tests. Keep edits to those shared files minimal and behavior-preserving.
10. **B4 measurement law:** measurement is the **last gate**, marked **coordinator-run**. The writer adds only the probes/defines the plan requires and does **not** run the measurement. Each run uses its own disposable per-run Home as the selected state root (`SANAD_HOME` / explicit `--home <absolute-per-run-Home>`), with the sealed read-only approved fixture copy as the source, the derivative DB at `<runHome>/state.db` verified as the actual opened path before timing, and the sealed copy re-hashed unchanged afterwards. Fail closed if the fixture, isolation, or terminal-paint probe cannot be proven; never substitute a synthetic benchmark or idle paint.
11. Reference windows 100/400 are not caps; no 400 hard limit and no wall-clock assertions in CI tests. No UI masking/throttling, optimistic rows, wire changes, or weakening of existing tests.

## Status

Current gate: G1. Remaining: ~85% (gates G2–G5). Each gate closes only with its acceptance evidence, a commit, and a push to the draft PR.

## Gates

### G1 — Tracked task plan and draft PR
- [ ] Write this task file from the study brief and critic decisions; confirm the task number is free on main and open PRs.
- [ ] Re-anchor symbols, line counts, and overlaps on current `origin/main`.
- [ ] Commit gate 1; push; open a Draft PR "Part of #526, Closes #528" with labels `type/performance`, `comp/client`, `size/*`.

### G2 — Red-first failing tests
- [ ] Write the new snapshot/state/store/projection/apply-plan/pruning/cubit/widget tests and extend existing replay/projection/cubit suites per the test matrix, so each fails on the pre-change base for an observed copy/traversal/scan/identity/immutability/parity reason (not missing class alone); record the red-before lines.
- [ ] Cover exact element-sequence equality shortcuts (identical snapshot, shared chunks, independent equal-content owners, equal revision with different sequence), defensive adoption/mutated caller lists, frozen `metadata`/`tool`/`plan`, and mutable editor alias attempts.
- [ ] Cover promoted-root interior insertion + hundreds of A deltas, pending-steer tail suffix, live/hydrated order, retained earlier-root row on scoped replay, and held old snapshots across every mutator.
- [ ] Cover same-id same-role interior/tail replacements, proven-new append gating, hidden reasoning and running ask-user boundaries, tool-group join/split/member replacement (group id = first member), visible↔hidden/id-change transitions, and differential parity against full projection and legacy apply outcomes.
- [ ] Cover anchor presence/remap/clamp token rules, saved-anchor newly available, replayable-root invalidation from old or new rows, running-count/clock updates, history-append/activity/flags-only changes, and complete fallback reasons.
- [ ] Cover single-pass pending pruning visit/alloc bounds (empty set zero visits, original-set identity, k ids at 400/>400 events, send-now empty-set zero work).
- [ ] Cover unchanged-queue emission guard side-effect parity (changed/unchanged queue, present/absent/settled ids, cancel/send-now, history flags) and ordinary non-message state delivery through the equality path.
- [ ] Cover widget parity at 400 and >400 events: manual anchor/pixel parity, minimal user/growth reveal, structural entrance/follow, replay/fork targets, theme/textScaler/width/RTL/locale rebuild with unchanged keys and scroll, tool-group keys/expansion, no per-tile replay scan, no full copy on stream delta.

### G3 — Snapshot, ownership, and incremental projection implementation
- [ ] Add `client/lib/features/conversations/domain/models/timeline_snapshot.dart`: immutable chunked `TimelineSnapshot<T>`, lineage/revision laws, structural append/replace/insert/remove/fromList/reorder, chunk-aware iterator, read-only facade mutators throwing `UnsupportedError`, lineage-aware `diffFrom`, and copy/compare counters. No package dependency.
- [ ] Make `ConversationState` the single editor over the snapshot: zero-copy `events`, `timeline`/`timelineRevision`, one commit per public call, no editor alias to published chunks, exact preservation of `_insertInTurnBlock`, `hideSupersededTail`, `_applyInternal`, merge/replace, move helpers, and no-op identity; freeze ingress payloads; record editor work counters.
- [ ] Freeze `CanonicalEvent` mutable payloads at construction/copyWith/merge and make projected `ConversationTimelineItem.event`/`toolGroup` collections genuinely immutable; keep public APIs and const call sites compatible.
- [ ] Publish owned snapshots from `DeviceConversationStore` (`_emitMessages`, `currentMessages`, `snapshot.messages`, retained histories, history fold) with zero per-publication full copies and bounded retention (current + at most two retained timelines); guard unchanged queue publication only with full side-effect parity; preserve #570 send-now/reconcile wiring and #594 trace wiring; add store work/retention counters.
- [ ] `SessionMessagesCubit`/`SessionMessagesState`: adopt and forward snapshots without `List.from`, keep prune wiring and emission cadence, preserve #594 trace markers, keep const-compatible constructor, and replace per-element message equality/hash traversal with exact element-sequence equality (shortcuts only as law 3, no fingerprint-only equality, no traversal of `props` as a list).
- [ ] `SessionInterventionCoordinator`: single-pass pending cancellation and send-now in-flight pruning with empty-set zero work, original-set identity early exit, exact #570 outcome semantics, and visit/allocation counters.
- [ ] Add `client/lib/features/conversations/presentation/utils/timeline_apply_plan.dart` and immutable structural item snapshots/`projectConversationTimeline` return path with incremental helpers, proof-gated fast paths (unchanged, same-id same-role tail/interior, proven-new append, suffix recomposition), exact full fallback with reasons, tool-summary/member work counted (accelerator only if measured warranted), event→item mapping without blind index equivalence, and `includeActivityItem`-guarded current-turn work.
- [ ] Make `BrainActivityView` adopt owned snapshots at ingress, apply via the plan (no per-publication id-set/map/full list copy), cache running count/clock eligibility, anchor remap by item identity, and the replayable root once per snapshot passed to tiles; preserve all #570/#594 behavior, `CompletionPaintObserver` mixin/`super.didUpdateWidget`, entrance wiring, and canonical keys; keep budgets inside current caps via extraction, never by trimming.
- [ ] Update the ratchet allowlist only downward / remove entries at or below 1000; keep `event_tile.dart` and `home_screen.dart` edits empty unless an immutable type needs no-API-change adjustment.

### G4 — Contracts and documentation
- [ ] Update `client/lib/features/conversations/domain/AGENTS.md` and `client/lib/features/conversations/presentation/AGENTS.md` with only the durable laws changed (owned snapshot/lineage/revision/ingress freeze/equality law, apply-plan proof/fallback, canonical keys, T4/T5 seam, single-pass pruning, work-accounting owner); keep #570/#594 text intact.
- [ ] Add `docs/qa_maintenance/client_timeline_structural_sharing_qa.md` (automated regression matrix, failing-first evidence, measurement procedure and result slot, boundaries) and index it in `docs/llms.txt`; update `docs/technical/client_conversation_navigation.md` and `docs/qa_maintenance/conversation_tool_groups_and_compact_window_qa.md` only where the durable behavior changed.
- [ ] Keep changes to any parallel-writer file (`event_tile.dart`, `home_screen.dart`, `canonical_event.dart` surface, three shared tests) minimal and conflict-free.

### G5 — Before/after profile measurement (coordinator-run; last gate, not run by writer)
- [ ] Add the matched probes/defines the measurement plan requires (bounded in-memory accepted-ingress recorder, `finalAnswer.arrival` at authoritative apply, `terminal.paint` post-frame verified by terminal answer widget/content, follow/manual state, AFTER owning-boundary counters/fallback reasons via diagnostic sink, `SANAD_LATENCY_TRACE=true` preserved) without enabling them in shipping release behavior or logging per chunk.
- [ ] Document the sealed read-only fixture copy, per-run disposable Home as state root with verified opened DB path and sealed unchanged re-hash, direct diagnostic profile driver launch, scripted loopback SSE provider, fixed controls, 100/400/>400 windows, tail and promoted-root/pending-steer scenarios, short and 2 MiB/4 KiB paced/burst text, counterbalanced runs, exclusions, and outcome classification.
- [ ] **Coordinator-run:** execute matched BEFORE (base without #528) and AFTER (base + #528 only) runs in sealed per-run disposable Homes, record T1 markers, per-frame build/layout/paint/jank against actual refresh budget, GC/retained heap, attribution buckets, idle-to-activity-removal and final-answer-arrival-to-terminal-paint separately, and attach sanitized bounded evidence; report blocked/UNMEASURED where applicable.

## Acceptance Criteria

- [ ] Reading `state.events`, `state.timeline`, store `currentMessages`, and published store messages returns the owned immutable snapshot without per-read copies; `identical` holds for repeated reads and for listener values at publication time; mutators throw `UnsupportedError`.
- [ ] Structural operations copy only touched chunk refs plus directory refs (`directoryCopyEntries == ceil(newLength / 64)` and touched-chunk element bound) at 64/65/128/400/640/1,000; revisions increment once per real content change; no-op/blocked applies return the identical snapshot; no predecessor chain survives.
- [ ] Two snapshots with equal element sequences and different lineage/revision compare equal; snapshots with different sequences compare unequal even with equal lengths or revisions; equality shortcuts are identical-snapshot/shared-chunk/identical-element, with exceptional exact comparisons counted, and non-message field updates still deliver.
- [ ] Mutating a caller list or a `metadata`/`tool`/`plan` map after adoption/publication cannot change a held snapshot; projected single-event and tool-group event collections reject mutation.
- [ ] Promoted-root sequence (root A → promoted root B → first A stream row → hundreds of A deltas) and pending-steer tail-suffix sequence keep stable suffix item identities and replace only the touched interior item; lexical event order matches hydrated history.
- [ ] Scoped replay retains earlier-root rows after the matched boundary, removes the replayed root, blocks late superseded/legacy events, and leaves held pre-replay snapshots unchanged.
- [ ] Incremental fast paths produce items, group flags, summaries, anchor state, running count, replayable root, and reveal/entrance flags identical to full projection and legacy apply outcomes across all transition cases; every ambiguous transition records a complete fallback reason and takes the full path.
- [ ] Pending cancellation pruning visits each message at most once (k = 3 at 400 and 640 events), preserves set identity on early exit, and does no message work/allocations for an empty pending set; send-now in-flight pruning does zero message visits when empty and single-pass filtering otherwise.
- [ ] A non-queued `request_id` event with an empty queue emits no queued notification; queued add/replace/remove, cancel, send-now, and settled-id clearing still update `queuedMutationRequestIds` and produced state exactly as before.
- [ ] Per-publication work counters show zero full-list copies in store, cubit, and view on stream deltas; view does not rebuild previous-id sets, does not scan `_latestReplayableRootIndex` per visible tile, and does not scan `_messages.any` for clock/running eligibility; fallback counts and fallback reasons are exposed.
- [ ] 400-event and >400-event widget tests pass with `brain_activity_view_scroll_test.dart` green: manual anchor/pixel parity, minimal user/growth reveal, structural entrance/follow, replay/fork targets, tool-group keys, and theme/textScaler/width/RTL/locale rebuild with unchanged item identity and scroll.
- [ ] File size ratchet stays green with no raised entry and lowered/removed entries where files shrank; `fvm flutter analyze` in `client/` reports no issues; no wall-clock assertions or timeout increases were added.

## Definition of Done

- [ ] `fvm flutter analyze` in `client/` and the focused unit/widget test files covering changed behavior pass; output bounded to final lines with exit status preserved.
- [ ] Existing timeline, stream accumulator, replay (#570 suites), pending-steer/send-now, scroll/fork, #594 marker wiring, and ratchet suites remain green; report before/after counts and duration separately from SDK/bootstrap overhead.
- [ ] Documentation updated in the same PR: owning AGENTS.md files, new QA page, `docs/llms.txt`, and navigation/tool-group QA pages where durable behavior changed; graphify graph refreshed.
- [ ] Draft PR carries `type/performance`, `comp/client`, and the matching `size/*` label, links "Part of #526, Closes #528", includes the red-before evidence per behavior, and has no attribution lines.
- [ ] Final delivery step: `git fetch origin && git merge origin/main`, resolve conflicts preserving both sides' intent, rerun focused tests + client ratchet + analyze, and push (never rebase or force-push).

## Follow-ups

- T5 (#530) incremental block-level Markdown renderer ownership, invalidation, parser dependency revalidation, and T3 range/delta seam.
- Residual counted costs outside #528 if the AFTER profile shows them dominant: `ConversationState` placement/supersede scans, `PendingSteerProjection` snapshot scans, history-command boundary copies, and activity-bar helper scans.
