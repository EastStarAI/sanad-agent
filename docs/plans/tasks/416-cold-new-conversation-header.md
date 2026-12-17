---
title: "Cold New Conversation shows only the model (Issue 416)"
status: "complete"
current_gate: "G6 — Delivery"
remaining_estimate: "None — all gates complete; G6 merge/rerun/push complete, PR evidence current, PR remains Draft per owner gate G7 closed"
---

## Goal

On a Client with no stored per-device route values, opening **New Conversation** renders the same provider display name, model, and thinking level the next send will carry, without visiting another conversation first or showing an unmapped provider UUID, while keeping labels projections of the single `ProviderModelSnapshotOwner` entry and not writing thinking preferences.

## Locked decisions and scope

1. **Direction A — Client-only; no protocol or readiness payload change.** Direction B is out of scope.
2. **No readiness DTO/seed change.** `ProviderReadinessDto` stays provider + model; `home_screen.dart` readiness seeding keeps writing only that pair. Leave Home, readiness, and session seed untouched.
3. **One owner for snapshot qualification.** At `ProviderModelSnapshotOwner` (`ProviderModelSnapshotScheduler`/`ProviderModelSnapshotCache`), qualify both thinking fresh hits and catalog authority/token reuse with the accepted endpoint scope + protocol device + transport generation (using actual response/publication transport provenance). Compare with a side-effect-free current binding identity read from existing Client-only endpoint resolution, not the connect-capable binding lookup. Agentless-to-explicit is not itself a mismatch when both are proven to use the same binding; without proof, do not equate calls solely because they share a canonical key. Where no transport key is supported, use stable caller identity for the existing legacy path. Distinguish lookup failure from no-key support: retain same-caller fresh authority when no change is established; never bless mismatched authority on an unknown lookup, never install `''` over a known binding, and never retry per rebuild. Use existing ordered retirement/token and single-flight boundaries, including when A is still in flight; one lookup/attempt per transition or existing retry trigger, no timers. Do not invalidate a matching catalog solely because it had no route registered. Reject incomplete thinking pairs before mutating the slot or dispatching; catalog may still load without a route. Composer widgets never own fetches, caches, or fallback state.
4. **Labels stay projections.** The cold provider UUID gets its human name only from the owner's display-name map; existing matching session metadata and legacy label behavior stay intact, and an unmapped UUID is never shown. Thinking label comes only from the resolved descriptor and in-memory native default admission (declared default valid only when present among its native options). No cold-only label default, no thinking preference/draft write, no invented tier. Keep the actual states: `Loading…` when in flight, retry on failure, `Not reported` for genuinely unknown, `No control` for unsupported.
5. **Keep one focused cold success/send test and one no-default send case**; use existing selector/label unit coverage for unsupported and UUID rules rather than duplicating cold fixtures. Keep the pre-resolution UUID assertion in the cold replay.
6. **Unchanged behavior:** existing-conversation rendering, route-change/borrowing behavior, Task 122 draft admission rules (in-memory only), and unchanged same-target zero-request guarantees (including no connect/presence work on hits) stay intact.
7. **Issue drift:** the Issue trace references pre-#612/#614 symbols; evidence and tests target the current owner/scheduler/cache/fallback architecture.
8. **Cold send while unresolved — owner decision 2026-12-17 (no send gate):** The first send of a cold New Conversation is not blocked while the route is unresolved. While the route is unresolved the send omits `thinking_mode` (the provider's own default applies), and the composer header keeps its truthful pending state (`Loading...`/retry) rather than showing a tier that was not sent. Focused test coverage proves a send during pending resolution omits `thinking_mode` and that after resolution the admitted mode is sent.

Out of scope: adding display name or thinking selection to `provider.runtime_check`/`ProviderReadinessDto`; ARB copy changes; new fallback requests or timers; provider setup UI changes; live runtime launches; speculative C2 production retry (one-line follow-up only if evidence warrants).

## Gates

### G1 — Plan intake and commit
- [x] Create `docs/plans/tasks/416-cold-new-conversation-header.md` with goal, locked decisions, ordered gates, acceptance, and DoD.
- [x] Commit the task file in `fix/416-cold-new-conversation`, push, and open a Draft PR closing #416 (PR #647).

### G2 — Cold timeline reproduction (failing first)
- [x] Run one cold composer timeline with real request targeting (real `ProviderSetupClientImpl` plus controlled coordinator/transport, or equivalent endpoint-recording seam). Mount with no session, route, or cache. Allow an agentless catalog snapshot A to become authoritative in the local logical slot; apply the readiness pair and active agent B in the cold ordering. Keep the logical key equal but give A and B demonstrably different wire bindings. Record elapsed ordering, logical key, actual endpoint/generation, readiness provider UUID (from Client state, not request payload), returned instance membership and route descriptor, owner acceptance, and fallback outcome/count. Make list fallback neutral (empty on both); only B's snapshot has the seeded instance/name and descriptor. Red is the missing B snapshot request and the settled model-only/`Not reported` state, not a pending future or a fixture handing the first request a good result. Green is one B snapshot and both projections, without a session visit.
- [x] Negative/control case: keep the accepted endpoint correct and the snapshot descriptor missing; make list fail/return empty and verify suppression, then let a permitted list retry succeed. The name changes, thinking does not. Classify a correct-binding missing descriptor as separate evidence, not C1. If the cold timeline does not demonstrate C1 (or another mechanism accounting for both symptoms), stop and report the trace before changing admission.
- [x] Prove a late A result/token cannot win over B and cover both catalog-first and thinking reuse. Matching unchanged callers/remounts add zero model/list commands and no connect/presence work. Repeated failed lookups add no requests, do not erase the accepted binding or treat A as B; a subsequent valid transition admits one B snapshot. Distinguish zero incomplete-thinking requests from catalog reads; assert one B raw request shared by overlapping catalog and thinking intents (or reused on later same-binding catalog hit).
- [x] If the replay changes binding while the explicit device and pair remain equal, exercise the actual arrival callback in the replay so the existing owner intent wakes; do not add a widget cache or polling.
- [x] Keep pre-resolution cold assertions: provider UUID never rendered; thinking control renders an explicit state (`Loading…`/existing unknown) rather than an invented level.
- [x] Add focused cold send success (explicit `high` carried) and no-default send case (resolved no-default route omits the key). Do not duplicate unsupported/UUID cases already covered by selector/label unit tests.
- [x] Add focused owner-decision send tests: a send during pending resolution omits `thinking_mode`, and after resolution the admitted mode is sent (no send gate; header keeps truthful pending state).

### G3 — Minimal client fix
- [x] Add accepted transport provenance storage at the owner cache/slot from actual response/publication provenance and a side-effect-free current binding identity read from existing endpoint resolution (not the connect-capable lookup).
- [x] Qualify thinking fresh hits and catalog authority/token reuse against that provenance; preserve unchanged same-target zero-request/zero-connection-work behavior, legacy no-key caller-identity path, no invalidation of matching targetless catalogs, and no `''` overwrite/retry on failed lookup.
- [x] Ensure one B raw request is shared by overlapping catalog and thinking intents and reused on later same-binding catalog hits; keep ordered retirement/token boundaries so late A cannot win.
- [x] Reject incomplete thinking pairs before mutating the slot or dispatching; catalog reads without a route remain allowed. Keep widgets free of fetch/cache state.
- [x] Verify no growth in `home_screen.dart` (971 lines), no new state in composer widgets, and `session_messages_cubit.dart` stays at or below its 1422-line allowlist; name any extracted responsibility and location.

### G4 — Regression and verification
- [x] Run focused tests separately with bounded output preserving exit status: new cold composer test; `route_thinking_mode_selector_test.dart`; `route_thinking_mode_carried_selection_test.dart`; `route_thinking_mode_real_preference_test.dart`; `composer_model_chip_test.dart`; `conversation_input_panel_rebuild_test.dart` (zero extra requests); `provider_usage_cubit_test.dart`; `provider_model_snapshot_owner_test.dart`; `provider_route_label_test.dart`; `route_thinking_control_test.dart`; plus any directly touched suite.
- [x] Run `fvm flutter analyze` on touched files (or client package) and the file-size ratchet guard plus locale/no-hardcoded-strings guards; all pass.
- [x] Verify existing-conversation label/rendering and route-change behavior unchanged, and zero extra requests on rebuilds/remounts.

### G5 — Contracts, documentation, and graph
- [x] Update closest contracts where an invariant changes: `client/lib/features/provider_setup/AGENTS.md` (accepted provenance, side-effect-free fresh-hit qualification, incomplete-pair rejection, fallback boundary unchanged), `client/lib/features/conversations/presentation/AGENTS.md` (cold seeded pair resolves provider name + thinking from owner; unmapped UUID hidden; admission memory-only), and `docs/technical/provider_protocol.md` (Client snapshot reuse and cold composer send behavior).
- [x] Drop mandatory Home and duplicate top-level Client edits unless a durable invariant changes there.
- [x] Update Graphify index (`graphify update .`) after code changes.

### G6 — Delivery
- [x] Commit changes in the worktree with repository identity and no attribution lines, then merge latest `origin/main` into the branch (never rebase) and resolve conflicts.
- [x] Rerun the changed test files one per process, analyzer on touched files, and ratchets after the merge; confirm green (bounded output).
- [x] Push `fix/416-cold-new-conversation`; PR #647 remains Draft by owner decision (G7 closed); updated with problem/goal, technical changes, red-before lines, exact verification results, and `Closes #416.`.
- [x] Mark task checkboxes/current gate and report remaining estimate; remove the worktree only after merge or owner instruction.

### G7 — Cold send blocking (closed — not implemented — owner decision)
- [x] **Not implemented — owner decision 2026-12-17.** The owner decided not to block the first send of a cold New Conversation. While the route is still unresolved, the send omits `thinking_mode` (the provider's own default applies) and the header keeps showing its truthful pending state (`Loading...`/retry), never a tier that was not sent. The focused send tests live in G2.

## Acceptance Criteria

- [x] Given a cold Client (empty preferences, empty catalog cache, no session, readiness-seeded provider + model), opening New Conversation shows provider display name, model, and the thinking level the next send will carry after the matching owner snapshot resolves.
- [x] Labels never depend on a previously opened conversation.
- [x] An unmapped provider UUID is never displayed; existing matching session metadata/legacy labels unchanged.
- [x] A route with no selectable thinking control renders its explicit state (`No control`, `Loading…`, `Not reported`, retry on failure), never an empty or misleading level.
- [x] Widget coverage mounts the composer in the cold state and asserts all three labels plus pre-resolution explicit state and no preference writes.
- [x] Cold timeline proves C1 (or reports trace and stops): A cannot be reused for B across different wire bindings; late A result/token cannot win over B; catalog-first and thinking reuse covered.
- [x] Matching unchanged callers/remounts add zero model/list commands and no connect/presence work; repeated failed lookups add no requests, do not erase accepted binding or treat A as B; a valid transition admits one B snapshot shared by catalog/thinking intents.
- [x] Incomplete thinking pairs are rejected before slot mutation/dispatch; catalog still loads without a route.
- [x] Rendering of existing conversations and route-change behavior are unchanged; Task 122 in-memory admission rules hold.
- [x] No protocol/readiness DTO change; no new timers/polling/parallel catalog state; File Size Ratchet respected.

## Definition of Done

- [x] Focused tests and analyzer on touched files pass with bounded verification output.
- [x] File-size ratchet, locale, and no-hardcoded-strings guards pass in `client/`.
- [x] Contracts/docs listed in G5 updated in the same change.
- [x] Graphify updated.
- [x] Branch merged with latest `origin/main` (never rebase), changed tests rerun one per process after merge, pushed; PR updated with `Closes #416.` and evidence; PR left Draft only while an owner gate remains open (G7 was closed by owner decision on 2026-12-17).
- [x] No out-of-scope changes included; C2 speculative retry absent unless evidence warrants a one-line follow-up.
