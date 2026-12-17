---
title: "Derive Provider Display Names from the Model Snapshot Owner (Issue 614)"
status: "in_review"
current_gate: "G5 — Delivery"
remaining_estimate: "Draft PR #618 opened; awaiting review"
---

# Goal

Derive provider display names from the single app-scoped `ProviderModelSnapshotOwner` entry per canonical logical device, so display names and thinking snapshots share one cache identity, one acceptance decision, one `provider.instances.list` fallback owner, and one invalidation path without extra steady-state requests.

## Locked decisions and scope

1. **Mutation sync is owner-owned and request-free.** Authoritative provider-instance display names supplied by a successful setup load/mutation live in the same owner entry until the next accepted `model.snapshot`; no extra `model.snapshot` or `provider.instances.list` request is issued and immediate rename stays.
2. **Targetless `model.cache_updated` invalidates the entry.** A capability update for a targetless owner entry clears its snapshot and display names; the next catalog ensure refetches once.
3. **Fallback retry matches snapshot failure suppression.** Empty-snapshot `provider.instances.list` failures (including an empty list) are suppressed once per accepted snapshot authority until explicit force, invalidation, or an Offline->Online edge; the old 30-second clock cooldown is removed.
4. **Invalidation API compatibility.** `ProviderUsageCubit.invalidateProviderDisplayNames` remains a thin delegation to owner invalidation (no rename).
5. **LRU eviction includes names.** Display names live in bounded logical-device slots (`maxCachedDevices`, default 32) and are evicted with the slot.
6. **Name-only updates never bump `snapshotRevision`.** Fallback and authoritative mutation name updates keep `snapshotRevision` unchanged so thinking selection is not re-applied.

Scope exclusions: no `ProviderSetupCubit` growth, no `ProviderSetupClientImpl` changes, no new timers/polling, no usage-entry identity change (usage/support remain row-keyed).

## Gates

### G0 — Alignment and baseline evidence
- [x] Read Issue #614, root and `client/` contracts, provider_setup contracts, source, and affected tests.
- [x] Write approved STUDY with evidence, root cause, minimal design, ownership, tests, docs, and decisions.
- [x] Record red-before evidence for removed catalog/acceptance API compilation and old row-keyed expectations.

### G1 — Single owner entry and catalog plumbing
- [x] Add `displayNames` projection to `ProviderModelSnapshotState` and read `displayNamesFor(canonicalLogicalKey)` from the owner entry; remove `ProviderUsageState.providerDisplayNames`.
- [x] Derive names inside `ProviderModelSnapshotCache.acceptWithProvenance` on every accepted snapshot (future or publication) and preserve names on degraded identical-current acceptance.
- [x] Remove `onAcceptedSnapshot`, `updateDisplayNames`, `rowKey`, `rowDeviceIdFor`, `fetchAcceptedSnapshotForCatalog`, and `ModelSnapshotCatalogAcceptance` plumbing from cache/scheduler/owner/event-router/types.
- [x] Add owner catalog ensure that reuses an existing snapshot/flight without a synthetic target or freshness revalidation.
- [x] Add cohesive `ProviderDisplayNameFallback` owner for empty-snapshot `provider.instances.list` with in-flight dedup and once-per-authority failure suppression.
- [x] Add owner authoritative display-name sync storing names in the same entry and retiring snapshot authority (epochs/cutoff) with `snapshotRevision` kept at 0.
- [x] Add targetless capability-update invalidation and owner clear/removal invalidation covering snapshot and names together.
- [x] Verify analyzer is clean on changed source paths.
- [x] Update `ProviderModelSnapshotCache`/`ProviderModelSnapshotOwner` tests for removed APIs and new owner behavior.

### G2 — Cubit facade and canonical presentation identity
- [x] Delete cubit catalog maps, retry cooldown, invalidation flags, catalog revisions, and parallel load/derive methods; delegate ensure/invalidate/update/clear/removal through the owner.
- [x] Resolve composer/model-chip and bottom-action display names from `activeAgent?.canonicalDeviceKey ?? localDeviceId` while keeping usage/support row-keyed.
- [x] Verify `ProviderUsageCubit` line count shrinks by responsibility removal and remains below ratchet bound (662 lines from 907 before; 338 lines under the 1000 bound, with clarifying comments included).
- [x] Confirm `provider_setup_cubit.dart` stays at or below its allowlisted size (1111 vs 1113).

### G3 — Failing-first and regression tests
- [x] 1. Single acceptance (future and publication) updates names and thinking together from one request; mounted chip + thinking selector stay at one snapshot request (`provider_usage_cubit_test.dart:529`, `conversation_input_composer_toggle_test.dart:1123`).
- [x] 2. Provider mutation sync updates names through the owner without extra snapshot/list requests, retires thinking authority, next ensure refetches once, and identical names remain a zero-emit no-op (`provider_usage_cubit_test.dart:923`, `provider_model_snapshot_owner_test.dart:476`).
- [x] 3. `clearDevice` removes names and thinking snapshot; late pre-clear future/fallback cannot repopulate either (`provider_usage_cubit_test.dart:1727`, `1759`, `provider_model_snapshot_owner_test.dart:508`, `612`).
- [x] 4. `onInstanceRemoved` invalidates both through the owner and a later accepted snapshot reflects remaining instances (`provider_usage_cubit_test.dart:1000`).
- [x] 5. Cold empty-snapshot list fallback publishes names, newer accepted publication/capability update discards pending fallback, blank/empty fallback fails closed with once-per-authority suppression + Online retry, and thinking-only ensure issues no list request (`provider_usage_cubit_test.dart:573`, `2077`, `2105`, `1835`; `provider_model_snapshot_owner_test.dart:350`, `370`, `417`, `581`).
- [x] 6. Canonical logical identity shares names/thinking between cloud alias and merged local row while distinct account devices with coincident hardware id stay separate (`provider_usage_cubit_test.dart:658`, `820`).
- [x] 7. Cache/owner tests verify publication-derived names, stale ordering rejection, closed/disposed no requests, and token-authoritative fallback behavior (`provider_model_snapshot_cache_test.dart`, `provider_model_snapshot_owner_test.dart:136-648`).
- [x] 8. Existing widget regressions pass: `provider_setup_flow_test`, `conversation_input_panel_rebuild_test` (20-cycle zero request + immediate rename/removal), and `route_thinking_mode_selector_test` invalidation path.
- [x] Run each changed test file separately with bounded output and preserve exit status.

### G4 — Contracts, documentation, and repository guards
- [x] Update `client/lib/features/provider_setup/AGENTS.md` catalog/owner wording to the single canonical logical-device owner entry, fallback owner, mutation sync, and unified invalidation.
- [x] Update `client/AGENTS.md` Provider and Configuration Ownership bullets to remove row-keyed catalog/acceptance-token duplication language.
- [x] Rewrite `docs/technical/provider_protocol.md` catalog freshness section for canonical owner authority and fallback behavior.
- [x] Review and update stale request-ownership wording in `docs/qa_maintenance/windows_first_performance_qa.md` if needed.
- [x] Run client analyze cleanly, file-size ratchet guard, and locale/other relevant guards.
- [x] Update Graphify index after code changes (`graphify update .`: 55167 nodes, 78683 edges, 1553 communities).

### G5 — Delivery
- [x] Commit changes with no attribution lines, push `refactor/614-provider-names-from-owner`, and open a draft PR titled `refactor(client): derive provider display names from the model snapshot owner` with `Closes #614.`, required labels, red-before evidence, gates, and responsibility moves. PR: https://github.com/EastStarAI/sanad-agent/pull/618

### Review fixes (review-618)
- [x] (1) Empty-snapshot list fallback retries a suppressed or pending names list once per accepted snapshot authority on an Offline->Online edge independently of a thinking target; the edge is delivered from a stable device/composer owner covering catalog-only devices without duplicate forwarding, and thinking-only consumers never trigger list work. Red-first test reproducing the review: thinking ensure -> catalog ensure (one empty list) -> Online leaves list calls at 1 (expected 2) with no second snapshot, plus a composer device-owner edge test.
- [x] (2) Setup-supplied authoritative display-name projection (including an authoritative empty map after last-instance removal) is reused by non-forced catalog ensure until invalidation, eviction, or a separately admitted snapshot, while thinking ensure still re-fetches once after name sync retires snapshot authority. Red-first test reproducing the review: authoritative sync `{a: Provider A}` then ordinary `ensureDisplayNames` leaves 1 snapshot call (expected 0), plus rename/last-instance-removal catalog remount and thinking ensure.
- [x] (3) Fallback failure suppression is retired on slot eviction so an evicted slot leaves no stale per-device suppression bookkeeping behind, while the post-await acceptance-token check still rejects late results. Red-first test reproducing the review: eviction after a failed list, then re-entry on the new slot with an accepted empty snapshot; on an Online edge stale suppression from the evicted slot causes a fallback list in the new slot that never attempted it (2 list calls, expected 1).

### Re-check fixes (review-618)
- [x] (1) Targetless matching `updated` events invalidate an authoritative-empty display-name projection as well as entries with snapshots, names, loading, or errors, using a shared accepted-authority predicate in both event routing and cache clearing; the next catalog ensure refetches once. Red-first event-case test: setup sync names, remove the last instance, receive matching `updated`, then catalog ensure leaves 0 snapshots (expected 1).
- [x] (2) An Offline->Online edge preserves thinking recovery and list recovery together: when thinking must recover, record or run that recovery intent and then re-evaluate catalog fallback against the authority it leaves; otherwise retry just the existing list. An active thinking read records its recovery intent before the list path is considered, while a list-only consumer still retries without snapshots. Red-first tests: simultaneous eligibility (empty thinking read -> empty list -> failed forced thinking read -> Online leaves 2 total snapshots, expected 3) and Online-before-failure variant.
- [x] (3) Correct the prior `Review fixes (review-618)` item (3) wording to the test's actual assertion: stale suppression bookkeeping from an evicted slot causes a new slot to issue a fallback list on Online (2 list calls, expected 1), not staying suppressed, while late results remain rejected by the token guard.
- [x] (4) When thinking recovery is eligible on an Online edge, record only the deferred list intent and do not arm the pending list flight's immediate post-flight retry; re-evaluate list fallback only after thinking settles, while the list-only case keeps its immediate retry. Red-first two-pending-flights test: list and thinking refresh both pending, Online delivered, original list completes empty while thinking stays gated, then thinking returns names -> exactly 1 list call (currently 2 before thinking settles).

## Acceptance Criteria

- [x] One accepted `model.snapshot` snapshot (future or stream publication) updates provider display names and thinking-control snapshots from the same owner entry, with no extra `model.snapshot` or `provider.instances.list` requests.
- [x] Provider mutation sync, device clear, and instance removal invalidate names and thinking snapshots through the owner without a parallel cubit catalog state machine.
- [x] Empty-snapshot list fallback is owned once, validates owner acceptance authority, suppresses failures once per authority until force/invalidation/Online, and is never triggered by thinking-only ensure.
- [x] Display names resolve by canonical logical device identity in composer surfaces; usage/support entries remain row-keyed.
- [x] Name-only updates (fallback/authoritative sync) do not bump `snapshotRevision`.
- [x] `ProviderModelSnapshotCache`/`Owner`, `ProviderUsageCubit`, and widget regressions cover tests 1–8 and pass without behavior regressions.
- [x] `ProviderUsageCubit` shrinks by removing catalog responsibilities; no ratchet allowlist bound is raised (662 lines vs 907 before; no new allowlist entry).
- [x] Client analyzer, file-size ratchet guard, and locale/other relevant guards pass.
- [x] Contracts/docs listed in G4 reflect the owner-derived display-name model.

## Definition of Done

- [x] Focused changed test files run separately and pass with bounded verification output.
- [x] `fvm flutter analyze` clean for client changes.
- [x] `file_size_ratchet_guard_test` and locale/other relevant guards pass.
- [x] Documentation and local contracts updated in the same change.
- [x] Graphify updated.
- [x] Changes committed (no attribution lines), branch pushed, and draft PR opened with required title, `Closes #614.`, labels, PR URL/head, red-before lines, gate results, and responsibility moves reported. PR #618 head `0eb561f3dc4e9abf37073f3ffc2eeaea209ea8df`.
