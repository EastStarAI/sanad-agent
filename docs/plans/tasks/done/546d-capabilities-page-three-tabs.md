---
title: "Task 546d — Capabilities Page With Three Tabs"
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

- [x] Enumerate the current capability destinations, their keys, and every navigation entry and
      deep link that reaches them.
- [x] Confirm the compact breakpoint and the existing push-based navigation pattern.
- [x] Identify client tests that assert current navigation.

Evidence: the destination inventory and redirects live in `app_routes.dart` and
`settings_navigation.dart`; the compact breakpoint and push pattern in `capabilities_page.dart`;
`settings_capabilities_round_trip_test.dart` asserts navigation.

### G1 — Page shell

- [x] Add the page with a tab host and three tab children.
- [x] Keep each tab's existing state ownership; no new global state.
- [x] Preserve the existing protocol keys and widget keys used by tests and automation.

Evidence: `capabilities_route_surface.dart` and `capabilities_page.dart` host Skills,
Connectors (`connectors_tab_screen.dart`), and Tools (`capabilities_tools_tab.dart`); the keys stay
byte-identical (`connectors_*`, `mcp_*`, `segmented_pill_bar`), pinned by
`capabilities_page_test.dart` and the driver key tests.

### G2 — Navigation

- [x] Replace the previous destinations with the single capabilities entry.
- [x] Update every deep link and automation key that pointed at a removed destination.
- [x] Update the localization keys and remove orphaned strings.

Evidence: one capabilities entry in `settings_navigation.dart`; the legacy `/settings/mcp/...`
routes redirect there (`app_routes.dart`, `connectors_tab_screen.dart` host); `app_en.arb` and
`app_ar.arb` carry the tab strings and the round-trip test opens each owning tab.

### G3 — Compact layout

- [x] Scroll the tab strip horizontally on compact widths.
- [x] Push detail views on compact widths instead of rendering a side pane.

Evidence: `segmented_pill_bar.dart` scrolls the strip and `capabilities_page.dart` pushes the
detail route on compact widths; `segmented_pill_bar_semantics_test.dart` and
`capabilities_page_test.dart` cover both.

## Acceptance Criteria

- [x] Given device settings, when the user opens capabilities, then three tabs are reachable and
      each renders its existing content.
- [x] Given a removed destination, when the user navigates by key, then the capabilities page
      opens on the owning tab.
- [x] Given a compact width, when the user switches tabs and opens a detail, then the strip
      scrolls and detail is pushed.
- [x] Widget coverage proves tab switching, compact behavior, and the absence of duplicate
      entries.

Evidence: `capabilities_page_test.dart`, `settings_capabilities_round_trip_test.dart`, and
`segmented_pill_bar_semantics_test.dart` (71-test client batch with the guards, 9.8 s).

## Definition of Done

- [x] `fvm flutter analyze` clean in `client/`.
- [x] Focused widget tests pass; the client contract for the owning feature is updated.
- [x] Localization added for `en` and `ar`; no literal Arabic in source.

Evidence: `fvm dart analyze` reports no issues; the three widget suites above pass; `app_en.arb`
and `app_ar.arb` carry the strings and `client/lib/features/settings/AGENTS.md` records the page
ownership.
- [x] Delivered in [PR 552](https://github.com/EastStarAI/sanad-agent/pull/552).
