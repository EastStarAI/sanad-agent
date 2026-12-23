---
title: "Task 546b — Deferred Tool Search Bridges"
issue: "https://github.com/EastStarAI/sanad-agent/issues/546"
status: completed
reference_grounding: "required"
evidence_id: "E546"
delivery: "[PR 552](https://github.com/EastStarAI/sanad-agent/pull/552)"
---

## Completion — 2026-12-14

Delivered on `plan/546-capabilities-connectors` in
[PR 552](https://github.com/EastStarAI/sanad-agent/pull/552), together with the rest of Plan 546,
after independent review of this package. Analyzer and test evidence for the package is recorded
in that review and in the pull-request checks on the branch; no number is restated here. The gate
and acceptance checklists below are the authored scope record rather than a remaining-work list.

## Goal

Make tool search real: a bounded, documented path by which the model discovers a tool that is not in
its initial payload and then executes it through the normal validation, permission, and approval
path.

## Why this is a defect fix, not a feature

The current `tool_search` returns metadata without schemas, exposes no execution bridge, and every
tool is registered regardless, so the tool cannot influence what the model sees and cannot enable
execution of anything it finds. Searching without an invocation path is inert.

## Locked decisions

- Three cooperating tools: search, describe, and call. Search alone is insufficient because the
  executor resolves a tool by registration.
- A model that emits a deferred tool's own name must be routed through the call bridge rather than
  failing lookup.
- Tool definitions are split into an always-present core set and a deferrable set (connector and
  plugin-provided tools).
- The model receives a bounded, deterministic listing of what is deferred, so it knows what exists
  before searching.
- The three bridge names are reserved: no connector, plugin, or skill may register them.
- Retrieval ranks candidates and admits a result only when the query's most selective token
  matches, which bounds false positives on a large catalog.
- Bridge lookups are parallel-safe; bridge calls are restart-replay safe only when the wrapped tool
  is.

## Gates

### G0 — Discovery

- [x] Trace execution resolution end to end: registry lookup, scope checks, schema probe, approval,
      and concurrency classification.
- [x] Decide which tools stay always-present and which become deferrable, and record the rule.
- [x] Measure the current per-turn tool payload for a realistic connector set as the baseline.

Evidence: `docs/agent_engine/capability_runtime.md` records the routing path (registry,
`executeResult`, approval, restart-replay rule) and the deferral rule; `docs/technical/tool_groups.md`
records the deferred set. `agent/test/capabilities/deferred_tool_payload_test.dart` keeps the G0
baseline (36 tools, 15125 chars) and the bounded after payload.

### G1 — Catalog and ranking

- [x] Build the deferrable catalog from registered specs with source and owner metadata preserved.
- [x] Implement tokenized ranking with a selectivity gate and a documented result cap.
- [x] Produce a deterministic budgeted listing for the model.

Evidence: `agent/lib/capabilities/discovery/deferred_tool_catalog.dart` (ranking, selectivity gate,
`defaultResultCap` 8 / `maxResultCap` 25, budgeted listing); determinism is pinned by
`deferred_tool_payload_test.dart` (byte-identical rebuild).

### G2 — Bridges and routing

- [x] Implement search, describe, and call with reserved-name protection.
- [x] Route a deferred tool name emitted by the model through the call bridge.
- [x] Cut the deferrable set out of the initial payload once the bridges exist.

Evidence: `agent/lib/capabilities/discovery/tool_search_bridges.dart` and
`discovery_bridges.dart`; `capability_runtime.md` records the reserved names and the
model-emitted-name routing; `deferred_tool_payload_test.dart` proves the withheld set.

### G3 — Safety

- [x] Ensure a bridge call passes the same approval and permission checks as a direct call.
- [x] Fail closed when the target tool is unknown, disabled, or removed between turns.

Evidence: `capability_runtime.md` (one `executeResult` path, typed fail-closed errors);
`tool_group_deferred_path_test.dart` and `tool_selection_test.dart` cover disabled and removed
targets.

### G4 — Verification

- [x] Add regression coverage for ranking, admission, listing determinism, routing, and
      fail-closed behavior.
- [x] Re-measure the payload and record the delta against the G0 baseline.

Evidence: `deferred_tool_payload_test.dart` (ranking, determinism, growth bound, recorded delta),
`tool_payload_order_test.dart`, `tool_group_deferred_path_test.dart`, `tool_selection_test.dart`.

## Acceptance Criteria

- [x] Given a tool absent from the initial payload, when the model searches for it and calls it,
      then the call executes and returns the tool's real result.
- [x] Given a query that no tool covers, when search runs, then it returns no false admission.
- [x] Given identical inputs, when the listing is generated twice, then it is byte-identical and
      within budget.
- [x] Given a reserved bridge name, when a connector or skill tries to register it, then
      registration is rejected.
- [x] The measured per-turn payload for the baseline connector set drops, with no loss of
      discoverability.

Evidence: `deferred_tool_payload_test.dart` (15125 chars before, less than 75 % after, every deferred
spec still discoverable, byte-identical rebuild, no growth at 48 connectors) and
`capability_runtime.md` (reserved names).

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/`.
- [x] Focused suites pass; the previously disabled tool's tests are replaced, not skipped.
- [x] The tool-discovery documentation describes the three tools and the deferral rule.

Evidence: `fvm dart analyze` reports no issues; the four suites above pass in the 191-test gate
batch (3.6 s); `capability_runtime.md` and `tool_groups.md` document the tools and the rule.
- [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552) after 546a, on
      `plan/546-capabilities-connectors` rather than independently to `main`.
