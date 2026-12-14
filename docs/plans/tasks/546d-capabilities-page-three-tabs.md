---
title: "Task 546d — Capabilities Page With Three Tabs"
issue: "https://github.com/EastStarAI/sanad-agent/issues/546"
status: planned
reference_grounding: "required"
evidence_id: "E546"
---

## Goal

Replace the separate capability destinations inside device settings with one capabilities page that
hosts three tabs: Skills, Connectors, and Tools. Existing behavior moves into the tabs; nothing is
lost.

## Locked decisions

- One page, three tabs, desktop-first with an explicit compact layout.
- Skills tab renders the existing skills content unchanged.
- Connectors tab initially renders the existing connector management content unchanged; the
  directory arrives in 546e.
- Tools tab initially renders the tool groups that are already supported (one group per connector
  with its enable state) and marks core groups as view-only until 546f.
- Old destinations are removed from navigation in the same change that adds the tabs, so no setting
  has two entries.
- The tab selection is not persisted across launches; the page opens on Skills.
- On compact widths the tab strip scrolls horizontally and a detail view is pushed rather than
  shown beside a list.

## Gates

### G0 — Discovery

- [ ] Enumerate the current capability destinations, their keys, and every navigation entry and
      deep link that reaches them.
- [ ] Confirm the compact breakpoint and the existing push-based navigation pattern.
- [ ] Identify client tests that assert current navigation.

### G1 — Page shell

- [ ] Add the page with a tab host and three tab children.
- [ ] Keep each tab's existing state ownership; no new global state.
- [ ] Preserve the existing protocol keys and widget keys used by tests and automation.

### G2 — Navigation

- [ ] Replace the previous destinations with the single capabilities entry.
- [ ] Update every deep link and automation key that pointed at a removed destination.
- [ ] Update the localization keys and remove orphaned strings.

### G3 — Compact layout

- [ ] Scroll the tab strip horizontally on compact widths.
- [ ] Push detail views on compact widths instead of rendering a side pane.

## Acceptance Criteria

- [ ] Given device settings, when the user opens capabilities, then three tabs are reachable and
      each renders its existing content.
- [ ] Given a removed destination, when the user navigates by key, then the capabilities page
      opens on the owning tab.
- [ ] Given a compact width, when the user switches tabs and opens a detail, then the strip
      scrolls and detail is pushed.
- [ ] Widget coverage proves tab switching, compact behavior, and the absence of duplicate
      entries.

## Definition of Done

- [ ] `fvm flutter analyze` clean in `client/`.
- [ ] Focused widget tests pass; the client contract for the owning feature is updated.
- [ ] Localization added for `en` and `ar`; no literal Arabic in source.
- [ ] `graphify update .` run after the change.
- [ ] Delivered in the shared feature pull request.
