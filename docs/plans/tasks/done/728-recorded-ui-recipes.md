---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 260
estimate_time: 60m
estimate_rationale: "M across driver extensions, CLI batch runner, sanad_dev flag forwarding, four recipes, key guard test, and two skills; weight 3 by targeted tests and one writer role."
---

## Goal
Make live UI verification fast and resilient by adding recorded JSON recipes with `--var` substitution, fixing batch/driver friction (`optional`, `obscured` false positives, controller-backed `enter_text` verification, post-transition settling, and `batch -h` example), and updating the tester/orchestrator skills.

## Locked Decisions and Scope
- Reuse existing `client/lib/driver/`, `scripts/flutter_driver_cli/`, and `scripts/sanad_dev/` paths; no new package or abstraction.
- Do not add a key-press step, connector recipes, decision-model changes, or product defect fixes.
- `UiVerification` wire values stay unchanged; skipped optional steps report `skipped: true` with `verification: "none"`.
- No runtime started or stopped; live verification belongs to the tester role.

## Gates

### G0 — Task Plan
- [x] Record `docs/plans/tasks/728-recorded-ui-recipes.md` with goal, gates, and acceptance criteria.

### G1 — Driver and CLI Tool Fixes (red first)
- [x] Batch step `"optional": true` skips (counts as skipped, not failed) when its target is absent and continues the batch. _(Reopened R2: skip only when the actual action target is absent, never covered/disabled; do not decide optional scroll before scrolling.)_ _(Reopened R3: the absence marker is structured in the RPC error details; `until_visible` skips only a missing scroll source and still fails an unreached, offstage, or timed-out destination.)_
- [x] `obscured` refuses only when the topmost hit does not belong to the target (fixing ancestor gesture detectors while keeping real overlays/clips/absorbing wrappers refused) and names the covering page or element. _(Reopened R2: require first receiving hit branch, reject disabled/absorbed/ignored/clipped, exact clip check, reverse-order probe to name covering route/dialog.)_ _(Reopened R3: keep the owning-first allowance with its pass-through limit documented; drop the ClipPath/ClipOval branches and the test-only predicates.)_ _(Reopened R4: `live-74-final-r3` row 4 showed `tap --key connectors_add_custom_server` inside `TabBarView` was refused as obscured by `RenderPointerListener` because `Scrollable.ensureVisible(..., alignment: 0.5, duration: 150ms)` scrolled the horizontal `PageView` sideways and activated `IgnorePointer`; `tap`, `reveal`, and `hover` now share `ensureTapTargetVisible`, which jumps with `Duration.zero` only on enclosing viewports where the target is not already visible along that viewport's axis.)_
- [x] `enter_text` verifies the field's controller text without echoing the value, and `inspect_ui` reads non-obscured `TextFormField` controller text.
- [x] A batch reads a settled fresh tree after a step that changed the page before the next step runs.
- [x] `sanad-dev ui batch -h` shows one complete runnable example including `--var` and `optional`.
- [x] `--var name=value` (repeatable) substitutes `{{name}}` placeholders before parsing JSON recipes; malformed entries and missing values fail before connecting; `sanad-dev` forwards `--var` as a value-taking flag.

### G2 — Repository Recipes and Key Guard (red first)
- [x] Add `provider-add-openai.json`, `conversation-send.json`, `settings-language-toggle.json`, and `settings-open-each-page.json` under `client/test/interactive/recipes/`.
- [x] Remove `client/test/interactive/sample_recipe.json` and update its reference in `.agents/skills/sanad-tester/references/interactive-ui-testing.md`.
- [x] Add one unit test reading every recipe under `client/test/interactive/recipes/` and proving each fixed key still exists in `client/lib/`. _(Reopened R2: require real Key/ValueKey constructions, parameterize runtime provider/model ids via --var, drop unused dynamic prefix allowances.)_

### G3 — Skills and Bundled Output
- [x] Update `.agents/skills/sanad-tester/SKILL.md`: recipe first, then batch, single commands only for exploring; Test Home data stays; live report MUST contain `Result`, `Obstacles` (what, minutes lost, how passed, what removes it), and `Time` (per scenario and total), replacing the existing vague line.
- [x] Update `.agents/skills/sanad-orchestrator/SKILL.md` with one line: after each live test the coordinator reads `Obstacles` and decides: small fix, existing card, or new card.
- [x] Regenerate bundled skills via `agent/tool/generate_bundled_skills.dart` and verify `--check`.

### G4 — Verification and Delivery
- [x] Focused tests for driver, `flutter_driver_cli`, `sanad_dev`, and recipes pass; analyzers clean.
- [x] `test/guards` pass for every changed package; `check_plan_numbers.rb` and `check_done_gates.rb main` pass.
- [x] Local commits only, no push, no attribution lines.

## Acceptance Criteria
- [x] Given a batch step with `"optional": true` whose target is absent, when `runBatch` runs, then the step reports `success: true`, `skipped: true`, and subsequent steps still execute.
- [x] Given a target wrapped in a gesture detector with `HitTestBehavior.opaque`, when `describeObstruction` runs, then it returns `null`; given a real overlay or route above the target, it returns `obscured: true` naming the covering element or page.
- [x] Given a `TextFormField` or `TextField` backed by a controller, when `enter_text` runs, then controller text is verified without echoing the entered value.
- [x] Given a batch step that changes the page followed by another step, when `runBatch` runs, then it settles the tree before running the next step.
- [x] Given a recipe containing `{{placeholders}}`, when `batch --file ... --var name=value` runs, then values are substituted safely before parsing, and missing values fail before connecting.
- [x] Every fixed key in `client/test/interactive/recipes/*.json` is verified present in `client/lib/` by a unit test.

## Definition of Done
- [x] All gates G0–G4 checked and verified.
- [x] Updated docs (`scripts/flutter_driver_cli/AGENTS.md` if contract changed) and regenerated bundled skills committed.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 9.0 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 12.5 | 0.0 | - | route terminal-only |
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 19.6 | 2.7 | provider limit or slowness, seat wait, unclassified | cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 1m; seat wait 1.4m; unclassified 0.3m |
| writer | gemini-helium-high (terminal) | 29.9 | 0.0 | - | route terminal-only |
| reviewer r1 [review-316-ui-recipes] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 19.9 | 0.0 | - | route terminal-only |
| reviewer r2 [review-316-ui-recipes] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.0 | 26.3 | rework round, unclassified | route terminal-only; rework round 22.7m; unclassified 3.6m |
| reviewer r3 [review-316-ui-recipes] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 5.7 | 35.9 | rework round | route changed from 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol to a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol; route terminal-only |
| reviewer r1 [review-316-visible-icon] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 11.7 | 2.7 | provider limit or slowness, seat wait, unclassified | cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.5m; seat wait 2.1m; unclassified 0.1m |

Estimate vs actual: time 60m vs 184m wall; lines 260 vs 2393; weight 3 vs -; review rounds 4
