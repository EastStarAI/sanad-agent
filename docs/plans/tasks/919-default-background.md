---
title: "919: Default background and primary"
description: "Restore the blue default primary and move the dark app background to #252525 (Card 586)."
status: done
current_gate: "G2"
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 110
estimate_time: 45m
estimate_rationale: "S by one appearance enum, the dark chrome and its surface ladder; weight 2 by the two affected test files and the docs."
---

# 919 — Default background and primary

## Goal

The default primary is the Sanad blue again in all four theme styles, and the
dark style's main background is `#252525`, with no other look change.

## Locked decisions and scope

- `31501e0f1` changed the default PRIMARY swatch to neutral; it is not reverted
  as a whole. Its other surfaces, tab/pill contrast handling and unified cards
  stay.
- Default primary: `AppPrimaryColor.blue('Default', 0xFF2563EB, 0xFF60A5FA)`,
  resolved by brightness for every style. A stored `blue` selects it; `neutral`
  or an unknown id resolves to it through `orElse`, with no migration.
- The themed map, `colorForStyle`, `neutralPrimary` and the `blue` special case
  are removed as neutral-only code. The static schemes get their previous
  primary/onPrimary back.
- Dark `_ThemeChrome.dark` scaffold and app bar move from `0xFF1E1E1E` to
  `0xFF252525`; Light, Midnight and Sepia backgrounds stay.
- `surfaceContainerHigh` follows the background to `0xFF252525`;
  `surfaceContainer` `0xFF232323` -> `0xFF2A2A2A` and `surfaceContainerHighest`
  `0xFF2B2B2B` -> `0xFF323232` move by the same +7 step and no further.
- The dark border roles take the same +7 step, because they sit on that background and on
  those surfaces: `outline` `0xFF3B3B3B`, `outlineVariant` `0xFF2D2D2D`, divider `0xFF333333`,
  tooltip `0xFF2C2C2C`. Without it the thumb of a switched-off switch disappears.
- Secondary colours no longer follow the primary since `31501e0f1`; their
  visible readers are reported, not changed.
- The Agent side has no neutral reference: `agent/lib/core/appearance/appearance_store.dart`
  already defaults `primary_color` to `blue`.

## Gates

### G0 — Discovery
- [x] Confirm `31501e0f1` changed the primary default and enumerate every reader of the id.
- [x] Record the dark chrome and surface values before / at `main`.

### G1 — Implement
- [x] Restore `AppPrimaryColor.blue` and the brightness resolution; remove neutral-only code.
- [x] Restore the four static schemes' primary/onPrimary.
- [x] Move the dark scaffold, app bar, `surfaceContainerHigh` and the two neighboring surfaces.
- [x] Settings swatch reads `blue` and `colorForBrightness`.

### G2 — Verify and document
- [x] Focused tests corrected and extended (default primary per style, dark background).
- [x] `fvm flutter analyze` clean; client guards pass.
- [x] `docs/product/settings_hub.md` and `docs/technical/design_system.md` corrected.

## Acceptance Criteria

- [x] Given no saved appearance, when the Client starts, then the primary is blue in every style and the dark background is `#252525`.
- [x] Given a stored `neutral` or unknown primary id, then it resolves to blue without a migration.
- [x] Given the dark style, then `surfaceContainerHigh` equals the background and the hover/highest surfaces stay visibly apart.
- [x] Given Light, Midnight or Sepia, then its background is unchanged.

## Definition of Done

- [x] Analyzer, focused tests and client guards pass.
- [x] Owning docs updated in the same change.
- [x] Committed locally without attribution lines; no push.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4 (terminal) | 5.8 | 0.0 | - | route terminal-only |
| reviewer r1 [review-920-default-background] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 5.9 | 0.0 | - | route terminal-only |
| reviewer r1 [review-921-default-background-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 1.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 30.6m wall; lines 110 vs 258; weight 2 vs -; review rounds 2
