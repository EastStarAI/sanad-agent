---
title: "Task 546e — Connectors Tab: Directory, Connect Flow, Tool Panel"
issue: "https://github.com/EastStarAI/sanad-agent/issues/546"
status: planned
reference_grounding: "required"
evidence_id: "E546"
---

## Goal

Turn the connectors tab into a directory a non-technical user can act on: browse, connect with one
consent, see what the connector contributes, and adjust which of its tools the agent may use.

## Locked decisions

- The directory is grouped by outcome (mail and calendar, files and docs, chat, work tracking, code,
  data), not by transport or vendor size.
- A connected entry shows its connection state on the card; connecting opens the authorization URL
  and returns automatically to the running client.
- The existing manual configuration remains reachable as a secondary custom-server section inside
  the tab. It is not removed.
- The tool panel lists the real tools reported by the server with plain-language names, a
  read/write classification from the catalog, and a per-tool switch.
- A server that cannot be reached shows a bounded error and keeps the previous selection.
- No secret material is rendered; an edit view receives configured markers only.
- Cloud and local management continue to share one command client with an explicit target device.

## Gates

### G0 — Discovery

- [ ] Confirm the daemon snapshot shape for connected entries and tool lists, and what is missing
      for a directory.
- [ ] Identify the localization and key conventions for the new surfaces.
- [ ] Decide the empty, offline, and authorization-failure states.

### G1 — Directory

- [ ] Render the catalog with search and category grouping plus connection state.
- [ ] Connect an entry through the daemon command and follow the authorization flow to completion.
- [ ] Show a bounded failure message with a retry that does not duplicate the configuration.

### G2 — Tool panel

- [ ] List tools with classification and per-tool switches, writing through the daemon.
- [ ] Reflect disabled state immediately and reload the snapshot on failure.
- [ ] Keep the previous selection when the server is unreachable.

### G3 — Custom servers

- [ ] Move the existing add/edit/import/advanced screens into the custom-server section without
      behavior change.
- [ ] Keep the reviewed-preview rule for advanced editing.

## Acceptance Criteria

- [ ] Given a catalog entry, when the user connects it, then consent completes and the entry shows
      as connected without a manual reload.
- [ ] Given a connected connector, when the user disables one tool, then it disappears from the
      model-facing catalog and the executor rejects it.
- [ ] Given an unreachable connector, when the user opens its tools, then a bounded error appears
      and the previous selection is unchanged.
- [ ] Given a manual server, when the user adds it, then the existing flow works from inside the
      tab.
- [ ] Widget and integration coverage proves connect, tool toggling, and failure states.

## Definition of Done

- [ ] `fvm flutter analyze` clean in `client/`; `fvm dart analyze` clean in `agent/` if the
      snapshot shape changed.
- [ ] Focused widget and command tests pass.
- [ ] Connector documentation written for users and for maintainers.
- [ ] Localization for `en` and `ar` complete.
- [ ] `graphify update .` run after the change.
- [ ] Delivered in the shared feature pull request.
