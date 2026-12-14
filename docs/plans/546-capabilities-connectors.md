---
title: "Capabilities Page, Connector Catalog, and Deferred Tool Search"
description: "One capabilities surface with Skills, Connectors, and Tools tabs; a review-gated connector catalog with one-tap authorization; per-connector tool control; and deferred tool exposure that stays executable."
status: active
current_gate: G0
remaining_estimate: 100%
issue: "https://github.com/EastStarAI/sanad-agent/issues/546"
reference_grounding: "required"
evidence_id: "E546"
---

# Plan 546 — Capabilities Page, Connector Catalog, and Deferred Tool Search

## Goal

Make external services a product feature rather than a configuration exercise. A user opens one
capabilities surface, browses a curated connector directory, connects a service with one consent,
sees exactly which tools it contributes, and keeps the model's tool payload bounded while the
number of connected services grows.

## Starting point

Sanad already owns the protocol layer: an MCP client over stdio, SSE, and streamable HTTP with
persistent sessions, a fingerprint-keyed tool cache, managed reconnect, daemon-owned OAuth
(discovery, PKCE, dynamic client registration, refresh, loopback callback with the resource
parameter), vault-backed secrets, per-server tool disabling, inspection, import with preview, and
one-server advanced JSON. What is missing is the product layer, the tool-group control surface, and
a deferred tool path that a model can actually execute.

## Locked decisions

- One capabilities page hosting **three** tabs: Skills, Connectors, Tools. A Plugins tab is
  deferred until that concept exists in the product.
- MCP is neither removed nor renamed in code or protocol. The UI label becomes Connectors, and the
  existing server screens move inside that tab as the custom-server section.
- Connector catalog entries are review-gated data files. They may describe transport and
  non-secret metadata only; they may not install software, clone repositories, or run commands.
- Providers without dynamic client registration use a client the user creates and stores locally
  in the Agent vault. No OAuth client secret is committed.
- Execution policy is unchanged: default mode asks before executing, full access executes
  directly. Read-only connector tools may run without a prompt, write tools follow the active
  mode, and an unclassified tool is treated as a write.
- Tool groups are a presentation over existing capability ownership; a disabled group is removed
  from both the model-facing catalog and the executor, and fails closed when unknown.
- Workspace-scoped settings, including effective connector configuration, live under the resolved
  Agent Home, never inside the user's project folder.
- Tool search exposure is deferred but always executable: a deferred tool must pass the same
  permission, approval, and schema validation path as a registered tool.

## Work packages

| ID | Work package | Depends on | Delivery |
|---|---|---|---|
| 546a | Workspace settings storage moves under the Agent Home | — | Own PR |
| 546b | Deferred tool search bridges and bounded catalog listing | — | Own PR |
| 546c | Connector catalog schema and daemon commands | 546a | Shared PR |
| 546d | Capabilities page with three tabs | — | Shared PR |
| 546e | Connectors tab: directory, connect flow, tool panel | 546c, 546d | Shared PR |
| 546f | Core tool-group toggles and computer-use relocation | 546a, 546d | Shared PR |
| 546g | Pre-registered OAuth client and authorization revocation | 546e | Shared PR |

Ordering rationale: 546a and 546b are foundations that stand alone and make the repository better
even if the rest never lands. 546d must precede 546e so the connector surface is built once, in
its final home, instead of being built inside the old MCP screen and then moved.

## Delivery

- 546a and 546b merge to main independently, in that order, each with its own verification.
- 546c through 546g are implemented as one branch and delivered as a single pull request.
- Every work package updates its owning documentation and contracts in the same change.

## Acceptance criteria

- [ ] A user connects a catalog connector without pasting a URL, and the consent returns to the
      running Client.
- [ ] The tools a connector contributes are visible, named, and toggleable; a disabled tool is
      absent from the model-facing catalog and rejected by the executor.
- [ ] The per-turn tool payload stays bounded as connectors are added, and the model can still
      discover and execute a tool that is not in the initial payload.
- [ ] Read-only connector tools execute without a prompt in default mode; write tools follow the
      active mode; unclassified tools behave as writes.
- [ ] A provider without dynamic client registration can be connected using a user-supplied
      client, and its authorization can be revoked from the same surface.
- [ ] No connector metadata, token, or secret is written inside a user workspace folder or a
      repository file; the previous location is migrated once and read for compatibility.
- [ ] Analyzers, focused suites, and the affected fast suite pass for every merged change.

## Risks

- Tool-payload growth outrunning the deferred path: mitigated by landing 546b before any catalog
  data exists.
- Duplicate controls for one setting during migration: mitigated by the single-switch rule and by
  removing the old control in the same change that adds the new one.
- Scope creep from catalog entries for providers that need review work: mitigated by catalog
  curation being a data change, not a code change.

## Tracking

Work-package plans live in `docs/plans/tasks/546a` … `546g`. Gate and estimate status in this file
is updated as each package closes.
