---
title: "Task 546c — Connector Catalog Schema and Daemon Commands"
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

Add a review-gated connector catalog that the daemon owns, plus the commands a client needs to
list catalog entries and connect one without manual configuration.

## Locked decisions

- Catalog entries are data files in the repository, validated by the daemon at load time. Presence
  in the catalog directory is the approval signal; there is no remote registration service.
- An entry may declare: identity, description, category, transport (remote URL, or a pre-declared
  local command), authorization kind, required scopes as non-secret metadata, default tool
  selection, and advisory post-connection text.
- An entry may not declare install steps, repository clones, bootstrap commands, or executable
  text. Validation rejects unknown keys and unknown values.
- Secret values are never part of an entry. A user-supplied client is referenced by name and
  resolved from the Agent vault.
- Invalid entries are skipped with a bounded diagnostic; an entry with an unsupported schema
  version is skipped without failing the catalog.
- Tool selection supports include and exclude lists with glob patterns, and a reinstall preserves
  the user's prior selection over catalog defaults.
- Connecting a catalog entry creates or updates one ordinary connector configuration; there is no
  second configuration model.

## Gates

### G0 — Discovery

- [ ] Confirm the existing configuration model absorbs catalog-declared fields without a parallel
      type.
- [ ] Enumerate the required commands and their protocol events.
- [ ] Decide the catalog asset layout and its validation entry point.

### G1 — Schema and validation

- [ ] Implement the entry model, parser, and strict validation with forward-compatible version
      handling.
- [ ] Reject execution authority, unknown keys, and secret material.
- [ ] Seed the catalog with entries covering: OAuth with dynamic registration, no-auth, and one
      provider that requires a user-supplied client.

### G2 — Commands

- [ ] Add a command that lists catalog entries with connection state, without secret material.
- [ ] Add a command that connects an entry, reusing the existing authorization flow.
- [ ] Persist through the same settings owner used by runtime discovery, under the Home-owned
      location from 546a.

### G3 — Tool selection

- [ ] Implement glob-aware include/exclude application with the documented precedence:
      user selection, then catalog default, then all tools.
- [ ] Keep the previous selection when a probe fails or the server is unreachable.
- [ ] Never widen an explicit empty selection on a later turn.

## Acceptance Criteria

- [ ] Given a valid entry, when the client lists the catalog, then the entry appears with its
      connection state and no secret values.
- [ ] Given an entry declaring an install command or a secret, when the catalog loads, then the
      entry is rejected and the rest of the catalog still loads.
- [ ] Given a connected entry, when its configuration is saved, then it is an ordinary connector
      configuration written under the Home.
- [ ] Given an unreachable server, when defaults are applied, then the previous tool selection is
      preserved.
- [ ] Automated coverage proves validation rejections, forward-compatible skipping, and the
      selection precedence.

## Definition of Done

- [ ] `fvm dart analyze` clean in `agent/`.
- [ ] Focused catalog and settings suites pass.
- [ ] Catalog format documented for future maintainers, including what is forbidden.
- [ ] `graphify update .` — the `graphify` CLI is not installed in this environment and this
      worktree has no `graphify-out/` graph, so the graph refresh is an open item.
- [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552).
