---
title: "Card 283 - An older Sanad never removes or downgrades newer bundled skills"
description: "Order the managed-skill state by a monotone bundle generation so an older build leaves a newer build's skills untouched, and say so once."
base_branch: main
merge_into: main
size: S
weight: 2
estimate_lines: 50
estimate_time: 30m
estimate_rationale: "S by one guard in the manager, one constant in the generated bundle, and one startup line; weight 2 because the order value is a contract shared by every build that writes the same Home."
---

# Card 283 - An older Sanad never removes or downgrades newer bundled skills

## Goal

Two Sanad builds share one Home. The build that starts last must not remove or
downgrade the bundled skills a newer build installed, and an ordinary update
must keep working.

## The order: bundle generation, not version or revision

`skills/.sanad-managed.json` recorded only `bundle_revision`, a SHA-256 digest.
A digest has no order, so the last binary that started always won.

The state now also records `bundle_generation`: the number the generator emits
as `bundledSkillsGeneration`, compared as
`state.bundleGeneration > bundleGeneration`.

- **Why not the app version:** two builds of one version exist (development,
  and a hotfix cut from an older commit). A version alone cannot order them,
  and a hotfix with a higher version can still carry an older bundle, so a
  version-first order would let it downgrade newer skills.
- **Why not the revision:** it is a digest; equal or different says nothing
  about which bundle came first.
- The generation describes the bundled *content*, so whoever has the higher
  generation has the newer content, whatever its version.

The generator owns the number: when the content digest differs from the one in
the present generated file it writes that file's generation plus one, and the
same content keeps the number, so nobody types it.

Two branches that regenerate conflict in the generated file. Regenerating after
the merge scans every generation left in the conflicted file, takes the highest,
and writes one above it; a hand-resolved file must keep the higher side.

Two builds with the same number and different content behave as today: the one
that starts last wins. The committed `--check` output keeps that combination a
mistake, not a normal state.

**Decided by the coordinator after the review (2026-12-22):** `--check` compares
content and does not judge the number. The file is generated and never typed, a
number that is too high stays monotone and removes nothing, and a tie keeps
today's behaviour. A trusted baseline for the number in CI would cost more than
the case is worth.

## Compatibility

- **No valid value in the state:** a missing, non-integer, or non-positive
  field reads as generation `0` and leaves skill ownership intact. A matching
  revision restores the generation without scanning skill folders; otherwise
  the manager reconciles normally. The schema stays `schema_version: 1`.
- **Older build after newer:** it changes nothing in the skills folder, writes
  no state, and prints one line naming the generation it found.
- **Already released binaries cannot be repaired:** a binary shipped before
  this change has no guard and can still overwrite and drop the generation
  when it rewrites state. Only builds containing this change protect the folder.
- **Interrupted run:** progress writes clear `bundle_revision` (unchanged), but
  keep the upgrading generation so a lower-generation build does not reconcile.

## Intended downgrade

Stop both builds, back up `<SANAD_HOME>/skills/.sanad-managed.json`, and remove
only `bundle_generation` from that JSON file. Leave the `skills` records and
folders intact so normal reconciliation respects user edits and deletions.
Start the intended older build first.

## Gates

### G0 - Order and guard
- [x] The generator derives the generation from the present generated file
      (same content keeps it, changed content raises it) and emits it to
      `generated_bundled_skills.dart`; the manager reads it.
- [x] A lower-generation build returns before any write and leaves the state
      file intact.
- [x] The startup line reports the newer generation once.

### G1 - Coverage
- [x] Test: newer state, then older generation -> nothing changed on disk or in
      state.
- [x] Test: an ordinary update from an older generation still updates and
      installs.

### G2 - The generator owns the number
- [x] `generation` removed from `agent/bundled_skills.json`.
- [x] Same content keeps the number; changed content is one above the present
      generated file.
- [x] A conflicted merge regenerates above both sides by scanning every number
      in the file, covered by a test.
- [x] `--check` still compares content only and never asks for another number.

## Acceptance Criteria

- [x] Running an older build after a newer one leaves every skill file and the
      state file byte-identical.
- [x] An ordinary update still updates unchanged managed skills and installs
      new ones.
- [x] The state file keeps `schema_version: 1` and remains readable by a build
      that does not know `bundle_generation`.

## Definition of Done

- [x] `fvm dart analyze` on the changed sources: no issues.
- [x] Focused tests in `bundled_skill_manager_test.dart` and
      `generate_bundled_skills_test.dart` pass; `generate_bundled_skills.dart
      --check` is clean.
- [x] `docs/agent_engine/capability_runtime.md` states the order and the
      compatibility rules.
- [x] Local commit only; no push, no runtime, no Home mutation.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 16.6 | 0.4 | rework round | 2 attempts; route terminal-only |
| reviewer r1 [review-283-older-skills] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 6.3 | 0.0 | - | route terminal-only |

Estimate vs actual: time 30m vs 23.6m wall; lines 50 vs 352; weight 2 vs -; review rounds 1
