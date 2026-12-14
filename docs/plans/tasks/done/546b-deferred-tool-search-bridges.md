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

Open exception: `graphify update .` was not run — the `graphify` CLI is not installed in this
environment and no `graphify-out/` graph exists in this worktree.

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

- [ ] Trace execution resolution end to end: registry lookup, scope checks, schema probe, approval,
      and concurrency classification.
- [ ] Decide which tools stay always-present and which become deferrable, and record the rule.
- [ ] Measure the current per-turn tool payload for a realistic connector set as the baseline.

### G1 — Catalog and ranking

- [ ] Build the deferrable catalog from registered specs with source and owner metadata preserved.
- [ ] Implement tokenized ranking with a selectivity gate and a documented result cap.
- [ ] Produce a deterministic budgeted listing for the model.

### G2 — Bridges and routing

- [ ] Implement search, describe, and call with reserved-name protection.
- [ ] Route a deferred tool name emitted by the model through the call bridge.
- [ ] Cut the deferrable set out of the initial payload once the bridges exist.

### G3 — Safety

- [ ] Ensure a bridge call passes the same approval and permission checks as a direct call.
- [ ] Fail closed when the target tool is unknown, disabled, or removed between turns.

### G4 — Verification

- [ ] Add regression coverage for ranking, admission, listing determinism, routing, and
      fail-closed behavior.
- [ ] Re-measure the payload and record the delta against the G0 baseline.

## Acceptance Criteria

- [ ] Given a tool absent from the initial payload, when the model searches for it and calls it,
      then the call executes and returns the tool's real result.
- [ ] Given a query that no tool covers, when search runs, then it returns no false admission.
- [ ] Given identical inputs, when the listing is generated twice, then it is byte-identical and
      within budget.
- [ ] Given a reserved bridge name, when a connector or skill tries to register it, then
      registration is rejected.
- [ ] The measured per-turn payload for the baseline connector set drops, with no loss of
      discoverability.

## Definition of Done

- [ ] `fvm dart analyze` clean in `agent/`.
- [ ] Focused suites pass; the previously disabled tool's tests are replaced, not skipped.
- [ ] The tool-discovery documentation describes the three tools and the deferral rule.
- [ ] `graphify update .` — the `graphify` CLI is not installed in this environment and this
      worktree has no `graphify-out/` graph, so the graph refresh is an open item.
- [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552) after 546a, on
      `plan/546-capabilities-connectors` rather than independently to `main`.
