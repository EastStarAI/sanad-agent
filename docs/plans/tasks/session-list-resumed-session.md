---
title: "Resumed session visibility in the open Client session list"
status: active
current_gate: G5
remaining: "G5 re-review (coordinator)"
---

# Resumed session visibility in the open Client session list

## Goal

When a session that is not in the Client's loaded sidebar page receives a new turn from another writer (local daemon/CLI), the open Client shows its row and running state in the visible section without a device switch or manual full refresh. The Client stays bounded: one authoritative first page per loaded, expanded section per coalesced event window (one request in flight plus at most one trailing follow-up), no polling, no self-triggered chain, and no session-list request for local mutations or a Client-echoed send.

## Locked decisions and scope

- **Defect:** on a large fixture where a workspace section's first page does not contain an older session, a live `user_message` + `session.execution_state_changed` for that session leaves the row absent until a device switch (`refreshDeviceSidebar`) or manual refresh. Root cause and evidence are recorded in the supplied study artifact `STUDY.md` (`/Users/ahmedattia/.sanad-delegate/runs/live-tooling/batch-20261215-p1/study-session-list/STUDY.md`, not a repository file); the anchor corrections from the design critique are incorporated below.
- **C1 — Client-only minimal fix.** `SessionSectionCache.applyUserMessageAccepted` reports whether the session exists in a loaded section; when it does not, `ConversationCacheRepository.applyUserMessageAccepted` schedules the bounded revalidation of the device's already-loaded and expanded sections through the existing `_refreshSection` admission. No Agent, protocol, command, payload, schema, or model change.
- **C2 — Per-section trailing coalescing, no lost burst.** For each eligible `(device, section)`: issue one bounded first page when idle, bypassing the 500 ms suppression only for this trigger. If a section request already exists, record one pending bit. After that request finishes and its admission slot is released, consume the bit and, if still eligible, run exactly one trailing first page through `_refreshSection`. Clear the bit at admission so only a new qualifying event during that next flight can arm it again. No self-triggered chain, timer, or polling. A stale-but-generation-current reply can legitimately lack the resumed row; that is not grounds to drop the pending bit. Cover a pre-existing section refresh and preserve serialization when an explicit Load more is already in flight; Load more keeps using its own cursor and map, never a new cursor fetch.
- **C3 — Execution state adds no trigger.** `session.execution_state_changed` alone issues zero session-list requests.
- **C4 — Collapsed and not-loaded sections issue no request.** Eligibility requires a loaded usable section snapshot (`state.hasUsableSnapshot`) and workspace expansion; first-load `loading` with no prior page is not eligible.
- **C5 — Follow-ups stay separate.** Transport in-flight dedup preservation across `_invalidateSessionsSnapshot` and superseded `_finishSectionRequest` cleanup remain follow-up items, out of this task.
- **Eligibility, lifecycle, and zero-fetch boundary:**
  - Apply the local bump/draft/anchor work first and propagate found/not-found through `ConversationCacheStore.applyUserMessageAccepted`; admit only a qualifying live `user_message`.
  - Accepted `session.pending_steer_changed` keeps its local updates but is not a fetch trigger.
  - A Client-echoed send is not external activity: absence from the page is not proof of external origin. Preserve zero for that echo using existing local acceptance/request ownership captured before draft clearing (`ConversationDraftCache` session/new-conversation pending request id); prove it through real event wiring, not an assumed known row.
  - At dispatch and drain re-check the originating device's current readiness, saved section, expansion, and active visibility; `state != notLoaded` alone is insufficient. Keep intent device/section scoped: switching A→B must not transfer A's work to B, cause background traffic for the now-hidden A sidebar, or repopulate a cleared device. Retire stale pending callbacks on device clear and dispose.
  - If a valid pending intent is blocked by disconnect, a proven-ready reconnect can satisfy that intent with a post-event scoped request or drain it once. Never arm new intent on reconnect or add a duplicate if reconnect already admitted the qualifying read; a reconnect without pending intent keeps its existing counts.
  - Reuse the existing first-page apply, generation guard, and failure surface, but bound the `_recoverStaleAfterSuccess` side effect for this trigger so a success never indirectly fetches a collapsed stale page or refreshes workspaces, without changing legacy recovery counts.
- **Boundedness laws preserved:** no path walks the corpus; a section costs one bounded first page (6) with further rows only by Load more; local delete, send, create, rename, and preference changes still trigger zero session-list fetches; collapsed and not-loaded sections are never fetched; startup and resume/reconnect counts are unchanged; a refresh always terminates in its existing visible state (ready or `staleError` with retry).
- **Scope note:** an external live event for a session absent from the local projection is a bounded revalidation trigger for loaded visible sections, not a local mutation; the owning contracts must state this distinction and that no row is synthesized without an authoritative reply.
- **Out of scope:** Agent `session_updated` emission for resumed turns, extending `session_updated` payloads, transport in-flight dedup preservation across `_invalidateSessionsSnapshot`, `_finishSectionRequest` cleanup, sidebar search, media, and visual redesign.
- **Local-main anchors (`8f53a482`):** `client/lib/features/conversations/presentation/bloc/session_cubit.dart:192-205` routes the event (and `session.pending_steer_changed`), `:885-890` drops unknown `session_updated`, `:1013-1057` keeps attention by `(deviceId, sessionId)`, `:104-111` triggers sidebar refresh on device switch; `client/lib/features/conversations/data/repositories/conversation_cache_repository.dart:264-290` section admission/debounce, `:293-320` `_runRefreshSection`/stale recovery, `:210-230` resynchronization, `:234-245` dispose, `:769-781` acceptance forwarder, `:787-797` clear device; `client/lib/features/conversations/domain/stores/session_section_cache.dart:152-162` loading/state, `:164-186` first-page apply/generation guard, `:342-400` acceptance scan/bump, `:534-537` `_finishSectionRequest`; `client/lib/features/conversations/domain/stores/conversation_cache_store.dart:259-270` acceptance forwarder; `client/lib/features/conversations/data/clients/socket_conversation_client.dart:775-782` snapshot invalidation and `:876-880` live-event invalidation; `client/lib/features/conversations/data/AGENTS.md` and `client/lib/features/conversations/AGENTS.md` for the existing refresh-count laws. All anchors were re-checked against local `main`; no intervening change in scope.
- **Delivery mode:** local delivery only. Local `main` is the integration base (never `origin/main`); do not run `gh` or push to `origin`. After every gate-closing commit, back up the branch with `git push gitlab <branch>` (failure is a warning). Only the coordinator queues verification/enqueues test-queue jobs; the writer runs focused tests one file per process with `TMPDIR=/Volumes/Storage/development/.tmp-tests`.
- **Testing preference:** deterministic fake-socket tests count captured `get_sessions` command deltas by device/section (limit 6, no cursor, `unscoped_only` for unscoped) and assert rows in the sidebar snapshot; controlled replies/time, never production timeout sleeps.

## Execution gates

### G0 — Plan intake and alignment
- [x] Confirm `STUDY.md` findings on current `main` against `session_section_cache.dart`, `conversation_cache_store.dart`, `conversation_cache_repository.dart`, `session_cubit.dart`, and `socket_conversation_client.dart`; record local-main anchors and any intervening change above.
- [x] Lock coordinator decisions C1–C5 and design-critique changes 1–4 into this plan (trailing coalescing contract, eligibility/lifecycle/zero-fetch boundary, red-first evidence requirements, local delivery/docs scope).
- [x] This task plan is tracked in `docs/plans/tasks/` and referenced in `docs/llms.txt`.

### G1 — Red-first tests
- [x] Add `client/test/unit/repositories/conversation_cache_repository_resumed_session_visibility_test.dart` using the real fake-socket→SessionCubit→cache repository path and count command deltas by device/section (`limit=6`, no cursor, `unscoped_only` for unscoped). Cover:
  - lone unknown-session live `user_message` on loaded expanded sections issues exactly one bounded first page per eligible section and shows the authoritative row at the top with retained running attention after `session.execution_state_changed`;
  - execution state first in a control issues zero requests until `user_message`;
  - a held first reply followed by a second unknown-session event issues zero parallel requests, then exactly one trailing request after the first slot releases and the later row appears after its reply (first reply lacking the later row), with no further requests;
  - a second event after completion but within the production 500 ms debounce window still triggers its own bounded request/trailing read;
  - a pre-existing in-flight section refresh plus an unknown event issues exactly one trailing read after that refresh releases, and an in-flight explicit Load more is serialized without a new cursor fetch;
  - collapse, device switch A→B, or clear before drain issues zero additional requests and never repopulates/transfers intent;
  - disconnect→ready with pending work drains/satisfies the pending intent once, while a reconnect without pending intent keeps existing counts and never arms new intent;
  - functional failure settles the section to `staleError` with retry (no silent frozen or endless state);
  - known-session live `user_message` issues zero requests and still bumps locally; a match in a loaded collapsed page issues zero; collapsed/not-loaded sections issue zero;
  - accepted `session.pending_steer_changed` keeps local updates and issues zero requests;
  - a Client-echoed send for an off-page session (local acceptance pending request id captured before draft clearing) issues zero requests;
  - local create/delete/send remain zero at the event/action boundary.
- [x] Extend `client/test/unit/stores/session_section_cache_test.dart` (and `conversation_cache_store_test.dart` as needed) so `applyUserMessageAccepted` reports found/not-found in a loaded section while preserving bump, draft-clear, and anchor-clear behavior.
- [x] Record defect-specific red-before evidence (failing tests against current production code) before production changes; regression controls may already be green.

### G2 — Implementation
- [x] `SessionSectionCache.applyUserMessageAccepted` returns whether the session was found in a loaded section; draft and anchor clearing are unchanged.
- [x] `ConversationCacheStore.applyUserMessageAccepted` propagates found/not-found.
- [x] `ConversationCacheRepository.applyUserMessageAccepted` admits only qualifying live `user_message` acceptance when not found and not a locally owned acceptance; schedules per-section trailing coalescing (one in-flight plus one pending bit) for loaded+expanded active sections through `_refreshSection`, bypassing debounce only for this trigger, clearing the bit at admission, with no new timer/polling.
- [x] Dispatch and drain re-check originating device readiness, active visibility, saved section (`state.hasUsableSnapshot`), expansion, and both section refresh and Load more in-flight slots; pending intent survives disconnect and is satisfied by proven-ready reconnect or drained once without arming new intent or duplicating an already-admitted read; pending callbacks retire on device clear/dispose.
- [x] Success of this trigger does not call the stale-resource sweep (no indirect collapsed-section fetch or workspace refresh); legacy recovery counts are unchanged; existing generation guard and `staleError` surface are reused; no new widget, flag, event, or duration.
- [x] All red-first tests are green; existing focused suites stay green: `conversation_cache_repository_unscoped_resume_test.dart`, `conversation_cache_repository_unscoped_resume_wiring_test.dart`, `conversation_cache_repository_volume_bounds_test.dart`, `conversation_cache_repository_pagination_efficiency_test.dart`, `conversation_cache_repository_stale_recovery_test.dart`, `session_sidebar_cubit_pagination_ordering_test.dart`, `session_sidebar_cubit_workspace_expand_revalidation_test.dart`, `session_section_cache_test.dart`, and `conversation_cache_store_decomposition_test.dart`.
- [x] `fvm flutter analyze` is clean in `client/`.

### G3 — Contract and documentation
- [x] `client/lib/features/conversations/AGENTS.md` states the distinction between local mutations (zero session-list fetch) and an external live `user_message` for a session absent from the local projection (bounded revalidation of loaded, expanded sections; per-section one in-flight plus one trailing, pending bit cleared at admission; collapsed/unloaded sections untouched; no row synthesized without an authoritative reply; reconnect satisfies existing intent only).
- [x] `client/lib/features/conversations/data/AGENTS.md` states the repository-level revalidation trigger, its eligibility/local-acceptance zero-fetch boundary, device/section scoping, and that it reuses the section refresh admission, generation guard, and failure surface without adding stale-resource recovery side effects.
- [x] Update `docs/technical/client_conversation_navigation.md` refresh-trigger inventory to include the unknown-session live-activity trigger (bounded, loaded+expanded sections only).
- [x] Update `docs/qa_maintenance/device_workspace_sidebar_qa.md` with the off-page resumed row scenario: row at top, running state, no reload, and request counts including bursts/trailing reads.
- [x] State which responsibility moved where if any `lib/` file is split; no file exceeds the size ratchet. No `lib/` file was split; `conversation_cache_repository.dart` remains 963 lines.

### G4 — Live acceptance
- [ ] Coordinator-run only: on a Test Home with a fixture whose workspace holds more than one first page (for example at least 20 sessions in one workspace), open the signed-in macOS Client with that workspace expanded and loaded.
- [ ] Start older-session turns one at a time for the row-at-top checks; bounded Client log shows the resumed rows appear at the top of the section with running state, and the `get_sessions` count is bounded by one request per loaded expanded section per event window (count bursts separately by request ID, including the allowed trailing read; no serial chain, no polling).
- [ ] Repeat with one local send and one delete to confirm `0` session-list requests; shut down the Test Home afterward.

### G5 — Review, verification, and closure
- [ ] Independent review approves; findings fixed and re-verified.
- [ ] Coordinator verification: diff is client-only plus docs; request counts match the protocol; plan 548 / #522 / #548 invariants still hold; only the coordinator enqueues verification on local `main`.
- [ ] Coordinator-owned local integration and exact-tested-head verification before closure (commit(s) backed up to GitLab only; no `gh`, no `origin` push, no PR/CI/squash route).
- [ ] Move this plan to `docs/plans/tasks/done/` and update `docs/llms.txt`.

- **G5 — Review, verification, and closure:** open coordinator review at `26d1ee74` returned REQUEST-CHANGES; see G6 below for writer remediation.

### G6 — Independent review remediation (reopened gate)
- [x] Blocker 1 — readiness check is read-only against the existing registry client and never reinstalls a stale config or changes its socket; red-first real-path regression covers Offline with the cloud socket held connected and Online drain once.
- [x] Blocker 2 — reconnect while an unscoped Load more cursor reply is held defers its own unscoped first page and admits one trailing first page after the cursor slot releases; red-first real-path regression counts parallel and final requests without changing no-pending reconnect counts.
- [x] Warning 3 — lifecycle tests cover clear and dispose with a held reply; an actual off-page submission coordinator send records acceptance ownership before its echo; event-trigger success with a collapsed stale page and stale workspace list issues zero indirect stale-resource fetches.
- [x] `fvm flutter analyze` clean in `client/`; focused suites pass with `TMPDIR=/Volumes/Storage/development/.tmp-tests`, one file per process.
- [x] Owning docs updated for read-only readiness and reconnect/Load more coordination.

## Acceptance Criteria

- [ ] Given a loaded expanded workspace section whose first page does not contain session `S`, when a live `user_message` for `S` arrives, then the Client issues exactly one bounded first-page request for each eligible section and, after the authoritative reply, `S` is present at the top of its section with retained running attention.
- [ ] Given a second unknown-session event while the first refresh is in flight (and its reply lacks the later row), then the Client issues zero parallel requests and exactly one trailing bounded first-page request after the first slot releases; the later row appears after the trailing reply, with no further request.
- [ ] Given a second event after completion but within the production 500 ms debounce window, then it still schedules its bounded first-page request/trailing read.
- [ ] Given a pre-existing section refresh or explicit Load more in flight, then the trailing read is serialized after the slot releases and no cursor fetch is introduced.
- [ ] Given the same event for a session already in a loaded section (including a loaded collapsed page), then the Client issues `0` `get_sessions` requests and still bumps the row locally.
- [ ] Given a collapsed, `notLoaded`, or first-load `loading` section, then no request is issued for it by this trigger.
- [ ] Given `session.execution_state_changed` alone, then `0` session-list requests are issued.
- [ ] Given accepted `session.pending_steer_changed`, then local updates apply and `0` session-list requests are issued.
- [ ] Given a Client-echoed send for a session absent from the loaded page, then local acceptance ownership is captured before draft clearing and `0` session-list requests are issued.
- [ ] Given collapse, device switch A→B, or device clear before drain, then no request is issued for the hidden/cleared intent, intent is not transferred to another device, and a cleared device is not repopulated.
- [ ] Given disconnect→ready with pending intent, then the pending intent is satisfied once (or drained once) by proven-ready reconnect; a reconnect without pending intent keeps existing counts and never arms intent.
- [ ] Given a functional failure of the revalidation, then the section ends in the existing `staleError` surface with its retry; no silent frozen or endless `refreshing` state.
- [ ] Given a successful revalidation, then no stale workspace or collapsed stale section is indirectly fetched and legacy recovery counts are unchanged.
- [ ] Given a local delete, send, create, rename, or preference change, then `0` session-list requests are issued.
- [ ] Cold start, resume/reconnect, Load more, and device-switch request counts are unchanged from the plan 548 bounds.
- [ ] Automated coverage proves the above through the real fake-socket→Cubit→repository path with captured commands, never by waiting through production timeouts.
- [ ] `fvm flutter analyze` and the focused suites pass.

## Definition of Done

- [ ] `fvm flutter analyze` clean in `client/`.
- [ ] Focused tests and named existing suites pass with red-before/green-after evidence; tests run one file per process with `TMPDIR=/Volumes/Storage/development/.tmp-tests`, and the writer never enqueues test-queue jobs.
- [ ] Owning documentation updated in the same change (`client/lib/features/conversations/AGENTS.md`, `client/lib/features/conversations/data/AGENTS.md`, `docs/technical/client_conversation_navigation.md`, `docs/qa_maintenance/device_workspace_sidebar_qa.md`).
- [ ] Graph maintenance: run `graphify update .` if the repository graph index exists and code changed.
- [ ] Live verification performed by the coordinator on a Test Home and resources shut down afterward.
- [ ] Commit text has no AI attribution lines; author identity is `Sanad Agent <sanad-agent@eaststarai.com>`.
- [ ] Local delivery: branch cut from local `main`, never `origin/main`; no `gh`, no `origin` push; every gate-closing commit backed up with `git push gitlab <branch>`.
- [ ] This plan moved to `docs/plans/tasks/done/` with `docs/llms.txt` updated (coordinator-owned closure).

## Current status

Current gate: **G5 re-review** — independent review remediation (G6) completed by the writer after REQUEST-CHANGES at `26d1ee74`. Both blockers and the warning test gaps have red→green evidence, contracts/docs are updated, and all remediation commits are backed up to GitLab; G4 live acceptance and G5 re-review/closure remain coordinator-owned. No `lib/` file was split (largest touched file `conversation_cache_repository.dart` is 973 lines, under the 1000-line ratchet).
