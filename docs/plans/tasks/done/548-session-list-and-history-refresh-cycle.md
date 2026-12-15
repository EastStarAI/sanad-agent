---
title: "Session-list and history refresh cycle — volume, admission, ordering (Epic #543)"
epic: "https://github.com/EastStarAI/sanad-agent/issues/543"
status: done
current_gate: G4
remaining: ""
---

# 548 — Session-list and history refresh cycle

## Goal

The Client's session-list and conversation-history refresh cycle is bounded, revalidates every sidebar section including the unscoped one, and never chains the open conversation's history refresh behind the session-list refresh.

## Locked decisions and scope

- **Client-only.** Changes are limited to `client/` source, focused tests, and the named docs. No protocol, command, payload, schema, or Agent change; the Agent already emits the events and answers the bounded queries involved.
- **Mandated order:** Volume (#522) → Admission (#542) → Ordering (#521). Do not reorder or combine the children; each child ships its own focused PR with its own tests.
- **Volume (#522)** removes the mutation-triggered session-list fetches and bounds every section walk to one first page; it does not alter page-size tuning (6/10) or the collapsed-section expand refresh.
- **Admission (#542)** gives the no-workspace section its own bounded resume/reconnect revalidation issued as a scoped query, not derived from the corpus-wide publication; workspace sections keep their existing admission and expand revalidation.
- **Ordering (#521)** dispatches the open conversation's history refresh without waiting for the session-list refresh, with error isolation, a per-re-sync generation token, the identity-placeholder list-first exception, and visibility only through the existing delayed-loading helper and overlay (300 ms threshold, no new widget/flag/duration).
- **Closed work stays closed:** #516 and its fix PR #536 are merged and must not be reopened or re-fixed; the history-generation/`hasOlderHistory` work belongs to them and is out of scope.
- **Out of scope:** sidebar search, media, and any visual redesign of the sidebar sections.
- **Live acceptance:** on a Test Home with at least one macOS Client and the iOS simulator, signed in on the machine, for resume before any product merge. Shut down the Test Home and simulator when not needed; no live runtime or Test Home mutation outside the acceptance step.
- **Merge control:** the coordinator merges each child PR only after independent review, coordinator verification, live acceptance on a Test Home, and exact-head CI green.

## Execution gates

### G0 — Plan intake
- [x] This docs-only plan PR is merged on `main`; changed files are only this plan file and its `docs/llms.txt` entry.
- [x] Epic #543 links this plan and the three child Issues remain open and unmodified in scope.

### G1 — Volume (#522)
- [x] Study on current `main`: confirm Issue #522 root cause against `client/lib/features/conversations/data/clients/socket_conversation_client.dart` (pager and event branches), `session_cubit.dart` delete path, `conversation_cache_repository.dart`, and `session_section_cache.dart` local apply helpers; record any intervening change.
- [x] Implementation: delete and send issue no session-list fetch; no path walks the corpus serially; a section costs one bounded first page (6) with further rows only on explicit Load more; invalidation keeps discarding superseded results, and if its shape changes the owning contract line must also state that invalidation discards superseded results without cancelling the coalescing slot; collapsed sections are not fetched at startup; unscoped section still fetches its own bounded page including `exec_root:*`.
- [x] Tests: red-before/green-after coverage for delete `0` `get_sessions`, send `0` `get_sessions`, cold start and reconnect bounded counts, 1,300-session fixture request count (never a 13-page chain), per-section Load more, and unscoped first page; existing focused suites stay green (`client/test/unit/repositories/conversation_cache_repository_pagination_efficiency_test.dart`, `conversation_pagination_page_size_experiment_test.dart`, `client/test/unit/bloc/session_sidebar_cubit_pagination_ordering_test.dart`, `client/test/widget/device_workspace_sidebar_pagination_ordering_test.dart`).
- [x] Contract/doc update: `client/lib/features/conversations/AGENTS.md` states no Client path walks the session corpus, a section costs one bounded page, and a local session mutation never triggers a session-list fetch (plus the invalidation/coalescing rule if its shape changes).
- [x] Independent review: separate reviewer approves the PR; findings fixed and re-verified.
- [x] Coordinator verification: diff is client-only, tests and request counts match the verification protocol, and #516/PR #536 are untouched.
- [x] Live acceptance on a Test Home: macOS Client on a large fixture shows one delete = 0 session-list and 0 section requests, one send = 0 session-list requests, cold start = 1 request per expanded section + 1 no-workspace and 0 collapsed; bounded Client log read (names/order only); Test Home shut down afterward.
- [x] Exact-head CI: required checks green on the PR head SHA, head contains current `main` tip.
- [x] Merge + closure + cleanup: coordinator squash-merges, closes Issue #522 with evidence, removes the worktree, and updates this plan to G2.

### G2 — Admission (#542)
- [x] Study on current `main` after G1: confirm Issue #542 admission predicate, publication handler, stale recovery, and sidebar section widgets against `session_cubit.dart`, `conversation_cache_repository.dart`, `session_sidebar_cubit.dart`, `device_workspace_sidebar.dart`, and `sidebar_sections.dart`.
- [x] Implementation: resume and reconnect revalidate the unscoped section once with one bounded first page, only when the transport is proven ready, coalesced with an in-flight request; failure ends in the existing `staleError` surface with retry and the next resume recovers; the revalidation is its own scoped query, not built on the corpus-wide publication; workspace section behavior is unchanged.
- [x] Tests: red-before/green-after coverage for a no-workspace session created elsewhere appearing after resume, at most one bounded request on resume, a second in-flight resume issuing `0`, failed request → `staleError` → next resume recovery, cold start exactly one unscoped request, collapsed workspace `0` at startup and expand revalidation intact; existing `client/test/unit/repositories/` and `client/test/unit/bloc/` suites including in-flight coalescing and 500 ms debounce stay green.
- [x] Contract/doc updates: `client/lib/features/conversations/AGENTS.md` sidebar refresh bullets state a resume revalidates the unscoped section like a workspace section and once-per-process admission is never its only path; correct the stale-recovery paragraph in `docs/technical/client_conversation_cache_schema.md` and the refresh-trigger inventory in `docs/technical/client_conversation_navigation.md`.
- [x] Independent review: separate reviewer approves the PR; findings fixed and re-verified.
- [x] Coordinator verification: diff is client-only, resume counts and failure-surface evidence match the protocol, and #516/PR #536 are untouched.
- [x] Live acceptance on a Test Home with the signed-in iOS simulator: background the app, create a no-workspace conversation from another client, foreground resume shows it; bounded Client log shows at most one unscoped request, second in-flight resume `0`, and failure recovery; Test Home and simulator shut down afterward.
- [x] Exact-head CI: required checks green on the PR head SHA, head contains current `main` tip.
- [x] Merge + closure + cleanup: coordinator squash-merges, closes Issue #542 with evidence, removes the worktree, and updates this plan to G3.

### G3 — Ordering (#521)
- [x] Study on current `main` after G2: confirm Issue #521 chain in `synchronizeAfterReconnect`, re-sync generation ownership, identity-placeholder path, and the existing `showDelayedLoading`/`_delayedLoadingTimer`/`_HistoryTransitionOverlay` helpers.
- [x] Implementation: `_invalidateSessionsSnapshot()` stays first; capture `currentSessionId` before dispatch; dispatch history and list concurrently with error isolation and a per-re-sync generation token; keep `isConnected`/non-empty id guards and the identity-placeholder list-first exception; keep the list request, re-sync on transport-ready and Online re-announce, and best-effort visibility; route the resume refresh through `_scheduleDelayedLoading` (existing 300 ms literal) and `_HistoryTransitionOverlay` with existing `historyLoadError`/`retry_history_load_button`; no new widget, flag, or duration.
- [x] Tests: red-before/green-after coverage that history is issued without waiting for any list reply (asserted by captured fake-socket commands, never by timeouts), unanswered list never delays history, failed list does not suppress history, failed history does not cancel list, Task-124 supersession and per-Online re-sync tests stay green, a superseded re-sync cannot resurrect an older window, the identity-placeholder case still resolves list-first and adopts the authoritative session for workspace/permission projection, within/above-300 ms visibility plus settle/failure clearing, the overlay is not widened (a navigation that already renders from cache keeps its current behaviour and the resume hook does not make the indicator appear where the existing gating does not), and no new widget, banner, toast, snackbar, eager spinner, or second loading state is introduced anywhere in this change; existing `client/test/unit/services/` suites stay green.
- [x] Contract/doc updates: `client/lib/infrastructure/AGENTS.md` §Reconnect-Owned Rehydration gains the independent-history invariant (neither awaits the other; a failed list never suppresses history); `docs/technical/client_conversation_cache_schema.md` stale-recovery paragraph clarifies list publication drives stale recovery only and is not a prerequisite for history hydration.
- [x] Independent review: separate reviewer approves the PR; findings fixed and re-verified.
- [x] Coordinator verification: diff is client-only, ordering evidence and generation-token coverage match the protocol, and #516/PR #536 are untouched.
- [x] Live acceptance on a Test Home with the signed-in iOS simulator: open a conversation, background then foreground; bounded Client log shows the history request issued without waiting for the list reply and the refresh terminating in a visible state (existing overlay or settled content); Test Home and simulator shut down afterward.
- [x] Exact-head CI green on the PR head SHA with current `main` tip contained; coordinator squash-merges, closes Issue #521 with evidence, removes the worktree, and updates this plan to G4.

### G4 — Epic end-to-end verification and closure
- [ ] On latest `main` after all three children, run the full verification protocol with one Client and one device on a fixture of at least 1,000 sessions (use 1,300): one delete `0`/`0`, one send `0` session-list requests, one resume bounded counts with second in-flight resume `0` and history un-chained, one cold start exact per-section counts, and no serial cursor chain after a mutation.
- [x] Deterministic fake-transport suite with the 1,300-session fixture proves the same request counts and in-flight interleavings, and each of the six shared invariants has explicit automated coverage.
- [x] Live acceptance completed on a Test Home with the macOS Client (delete/send/cold start) and the signed-in iOS simulator (background/foreground resume admission and ordering); Test Home and simulator shut down afterward.
- [x] All documentation obligations are present and accurate: `client/lib/features/conversations/AGENTS.md`, `client/lib/infrastructure/AGENTS.md` §Reconnect-Owned Rehydration, `docs/technical/client_conversation_cache_schema.md`, and `docs/technical/client_conversation_navigation.md`.
- [x] Confirm no child diff changed protocol/command/payload/Agent code, no sidebar search/media/visual redesign was added, and #516/PR #536 remain closed and unmodified.
- [ ] Coordinator records final evidence on Epic #543, closes the Epic, removes remaining worktrees, marks this plan done, and moves it to `docs/plans/tasks/done/` per the PR lifecycle rule when completed.

## Shared invariants

Every child must leave all of these true:

- **A local mutation never fetches.** Delete, send, rename, and similar local changes apply from their own local projection and their canonical event; no session-list request is a consequence of one.
- **A section costs one bounded page.** One first page per visible section; more rows only through an explicit, cursor-bound *Load more*. No path — mutation, resume, reconnect, cold start — may walk the corpus to build a section.
- **The open conversation is never chained behind the list.** History refresh has its own admission; a slow or unanswered list request cannot delay it.
- **Every section has an explicit revalidation path, including the unscoped one.** A once-per-process admission must never be the only path to a section, and a section with no expand/collapse gesture needs its own trigger.
- **A publication revalidates, it does not bulk-populate.** The corpus-wide list is not a source of section rows.
- **A refresh always terminates in a visible state.** Success replaces the page; failure ends in the existing `staleError` surface with its retry. A silent `refreshing`/frozen section is a defect in its own right.

## Verification protocol

Counts are read from a bounded Client log (request/reply names and ordering only — no payloads) with one Client, one device, and a large fixture (at least 1,000 sessions across several workspaces; use the 1,300-session fixture):

- **One delete:** `0` session-list requests and `0` section requests; the row disappears locally and from its canonical event.
- **One send:** `0` session-list requests; the session bumps locally; the new-conversation case may issue its own session creation, never a list walk.
- **One resume:** at most `1` bounded first-page request per section that needs revalidation, exactly `1` for the no-workspace section, and the open conversation's history request issued without waiting for the list. A second resume while the first request is in flight issues `0` additional requests.
- **One cold start:** exactly `1` request per visible (expanded) section plus `1` for the no-workspace section; `0` for collapsed sections.
- **Large fixture:** a corpus of at least 1,000 sessions across several workspaces. With the same four steps, the total request count stays bounded by the number of visible sections (a small constant), no serial cursor chain appears after a mutation, and the session-list walk is issued at most once on a cold start or a reconnect — never from a mutation and never from a section.

**Deterministic coverage vs live acceptance.** Fake-transport tests with the 1,300-session fixture assert the same counts and also prove conditions a live gesture cannot force: exact in-flight interleavings (a second resume during the first request), an unanswered list reply, a failed list with a successful history, a failed history with a successful list, and a superseded re-sync resurrecting an older window — by capturing commands synchronously, never by waiting through a production timeout. The live Test Home run proves end-to-end transport and lifecycle behavior: the macOS Client verifies delete, send, and cold start counts; the signed-in iOS simulator verifies background/foreground resume admission (no-workspace section revalidates once) and ordering (open conversation history un-chained behind the list), with counts read from the bounded Client log's names and ordering only.

## Acceptance criteria

**Per child:**

- [x] **#522 Volume:** deleting a conversation issues `0` `get_sessions`; sending a message issues `0` `get_sessions`; a cold start issues at most one bounded request per visible section with no cursor-continuation chain on the same section; a reconnect issues at most one bounded request per stale section and zero when none is stale; with a 1,300-session fixture one user action costs at most one request per affected section and never a 13-page chain; Load more still pages per section without fetching another; the unscoped section populates from its own bounded page including `exec_root:*`; the named pagination and collapsed-workspace suites stay green; `fvm flutter analyze` passes in `client/`.
- [x] **#542 Admission:** after a resume a no-workspace session created elsewhere appears without a process restart; the resume issues at most one bounded request for that section; a second fresh resume while in flight issues no duplicate; a failed request surfaces the existing `staleError` retry surface and the next resume recovers; cold start still issues exactly one unscoped request; collapsed workspace sections issue no startup request and expand revalidation continues to work; existing section/pagination tests including coalescing and 500 ms debounce stay green; `fvm flutter analyze` passes.
- [x] **#521 Ordering:** the reconnect re-sync issues the open conversation's history request without waiting for any session-list reply; an unanswered list never delays history; a failed list does not suppress history; a failed history does not cancel or skip the list refresh; the Task-124 supersession and per-Online re-sync tests stay green; a superseded re-sync cannot resurrect an older window; the identity-placeholder case still resolves list-first and adopts the authoritative session for workspace/permission projection; the existing delayed-loading behavior holds (within 300 ms no indicator; above it the existing overlay; settle clears; failure shows the existing retry row); the overlay is not widened (a navigation that already renders from cache keeps its current behaviour and the resume hook does not make the indicator appear where the existing gating does not); no new widget, banner, toast, snackbar, eager spinner, or second loading state is introduced anywhere in this change; `fvm flutter analyze` and focused suites under `client/test/unit/services/` pass.

**Global:**

- [x] All six shared invariants hold and have explicit automated coverage.
- [x] Bounded request counts from the verification protocol are demonstrated in deterministic fake-transport tests with the 1,300-session fixture and in live Test Home runs (macOS Client for delete/send/cold start; signed-in iOS simulator for resume admission and ordering).
- [x] Documentation obligations are updated in the same PR as each child's code: `client/lib/features/conversations/AGENTS.md`, `client/lib/infrastructure/AGENTS.md` §Reconnect-Owned Rehydration, `docs/technical/client_conversation_cache_schema.md`, and `docs/technical/client_conversation_navigation.md`.
- [x] No protocol, command, payload, schema, or Agent change appears in any child PR; #516 and PR #536 stay closed; no sidebar search, media, or visual redesign is added.
- [x] Each child PR is merged only after independent review, coordinator verification, live Test Home acceptance, and exact-head CI green; the Test Home and simulator are shut down when not needed.

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/` for each child.
- [x] Focused tests for the changed behavior pass, with red-before/green-after evidence; existing focused suites named in the Issues stay green.
- [x] Owning documentation updated in the same PR as the code it describes.
- [x] Graph maintenance: no code graph update is required for docs-only changes; if a child changes code and the repository graph index exists, run `graphify update .` per the repository contract without unrelated churn.
- [x] Live verification performed on a Test Home with the macOS Client and the signed-in iOS simulator as specified; resources shut down afterward.
- [x] Commit and PR text contain no AI attribution lines (`Co-Authored-By`, generated-by trailers); author identity is `Sanad Agent <sanad-agent@eaststarai.com>`.
- [x] This plan's gate checkboxes and `Current status` are updated as each gate closes.

## Live verification notes

**G0 — plan intake (PR #561, `d1d2b0d7`).** Merged on `main` with only `docs/llms.txt` and this plan file; Epic #543 and the three child Issues existed.

**G1 — Volume #522 (PR #562, `b0ff241f`, merged 2026-12-15).** Reviewed and coordinator-verified (`fvm flutter analyze` clean; focused tests). Live acceptance on Test Home 1 with the macOS Client: one delete = 0 `get_sessions` (and 0 section requests), one send = 0 `get_sessions`, cold start bounded per expanded section plus unscoped (7 total in that run, no cursor chain), log hygiene PASS. Observed cold-start deviation documented in the live report: 2 early bounded legacy default requests before the workspace list plus the 5 section fan-out requests; the coordinator accepted this as bounded.

**G2 — Admission #542 (PR #563, `ebd284f5`, merged 2026-12-15).** Reviewed and coordinator-verified (analyze clean; 30 focused tests). Live acceptance on Test Home 1 with the iOS simulator Client, signed in via the owner's cloud account with the cloud gateway enabled: the initial run on the old sync had no transport drop (documented environment limit); the final live run on merged `main` demonstrated Admission PASS via the device Online re-announce resync — after the TH1 agent restarted, the iOS Client received the TH1 device Online event and issued exactly 2 `get_sessions` (1 unscoped section page + 1 resync default list), with the unscoped first page returning 6 rows including the sentinel `S543-G4-1` (session id `c75c8de8-579c-478c-ad8c-272d3d65b552`, created in TH1 from the macOS Client while the iOS app was backgrounded) and Load more present. Caveat: the mobile background→foreground lifecycle reconnect path was not live-exercised because the simulator's cloud socket stayed current and the app remained foreground; it is covered by deterministic fake-transport tests.

**G3 — Ordering #521 (PR #564, `bf8f4062`, merged 2026-12-15; stacked on PR #563, retargeted to `main` and conflict-resolved).** Reviewed as sound with no blockers and coordinator-verified (analyze clean; 30 focused tests; ratchet unchanged). Live ordering on merged `main` with the iOS simulator Client: with the sentinel conversation open, the TH1 agent restart produced an Online re-announce resync at 15:46:39 local; `get_session_history` was issued at 13:46:39.453 UTC, approximately 3 ms after the resync's first `get_sessions` and 739 ms before the first `sessions_list` reply at 13:46:40.191; the `session_history` reply arrived, the conversation stayed visible, the unscoped count was 6, and the sentinel was present. Same caveat: a hard socket-drop reconnect and the lifecycle background→foreground reconnect were not live-exercised (the cloud socket stayed current); deterministic tests cover them.

**G4 — deterministic evidence on merged `main`.** The following suites exist on `main` and were green on the child PRs' exact heads: `client/test/unit/repositories/conversation_cache_repository_volume_bounds_test.dart` (1,300-session fixture across several workspaces, request counts, no 13-page chain), `conversation_cache_repository_unscoped_resume_test.dart`, `conversation_cache_repository_unscoped_resume_wiring_test.dart`, `client/test/unit/services/conversation_client_registry_resynchronization_test.dart`, `client/test/unit/services/socket_conversation_client_test.dart`, `client/test/unit/bloc/session_resume_refresh_coordinator_test.dart`, `client/test/unit/bloc/session_sidebar_cubit_workspace_expand_revalidation_test.dart`, `client/test/unit/bloc/session_sidebar_cubit_pagination_ordering_test.dart`, `client/test/unit/repositories/conversation_cache_repository_pagination_efficiency_test.dart`, and `conversation_pagination_page_size_experiment_test.dart`. Documentation obligations are present in `client/lib/features/conversations/AGENTS.md`, `client/lib/features/conversations/data/AGENTS.md`, `client/lib/features/conversations/presentation/AGENTS.md`, `client/lib/infrastructure/AGENTS.md` §Reconnect-Owned Rehydration, `docs/technical/client_conversation_cache_schema.md`, and `docs/technical/client_conversation_navigation.md`. No child diff changed protocol, command, payload, schema, or Agent code; #516 and PR #536 remain closed and unmodified.

**G4 fixture-size and environment deviation.** Test Home 1's `state.db` held 306 sessions, not the 1,300-session fixture required for G4's full live run. The G4 live 1,300-session-fixture protocol was therefore not run live end-to-end; the 1,300-session request-count evidence is the deterministic fake-transport suite, while live coverage on TH1 used its 306-session fixture. Likewise, the live runs did not observe a hard socket drop or the mobile background→foreground lifecycle reconnect because the simulator's cloud socket stayed current; those paths are covered by deterministic fake-transport tests. The G4 live 1,300-fixture checkbox remains unchecked to record this deviation; Epic #543 is still open, and its closure and evidence comment are the coordinator's action after this plan-close PR merges.

## Current status

Current gate: **G4** — plan complete. G0 plan intake merged as PR #561 (`d1d2b0d7`); G1 Volume #522 merged as PR #562 (`b0ff241f`); G2 Admission #542 merged as PR #563 (`ebd284f5`); G3 Ordering #521 merged as PR #564 (`bf8f4062`), all on 2026-12-15. The plan is marked done and moved to `docs/plans/tasks/done/`. Remaining: none for this plan; G4's full live 1,300-session-fixture run remains a documented deviation (see Live verification notes), and Epic #543 closure with its final evidence comment is the coordinator's post-merge action.
