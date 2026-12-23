---
base_branch: plan/619-compaction-first-class-operation
merge_into: plan/619-compaction-first-class-operation
size: M
weight: 4
estimate_lines: 110
estimate_time: 3h
estimate_rationale: "M by surface (context assembler seam, compaction orchestrator, one adapter-agnostic normalization helper, the preflight integration file and its owning docs page); weight 4 by the one invariant the repair must keep (fail closed for real drift) and the live evidence it must match. No stored format changes and no adapter edits."
---

# 745 - Pressure baseline after a user turn (card 339)

## Goal

A fresh provider-confirmed input value of the same route stays usable when the
next user turn is appended, so admission is `mixed` (confirmed value + only the
new suffix) instead of the full wire estimate. A real change of route, stable or
context prompt material, tool schema, wire-visible request option, or historical
message content still fails closed to the full estimate.

## Diagnosis (Gate 1)

Live evidence from the row-6 session (`9e25a6e6-...`) request dumps in the QA
Home, not a guess:

- The last confirmed request (04:35:47) carried system prompt 7533 chars and
  returned `prompt_tokens: 31497`; its assistant row persisted
  `context_usage.input_tokens: 31497` with `wire_proof: v1:4007...`.
- The step before it ran the `memory` tool, which wrote
  `User asked to remember code word ZEBRA42 for later.` into the user profile.
- The next auto preflight (04:35:50) assembled system prompt 7588 chars: the
  same prompt plus that memory line and a changed profile percentage. It
  estimated 108336 tokens (`estimated`), crossed the 89500 threshold
  (0.25 x 358000) and compacted.
- The ordinary request after the compaction measured 31866, and the later
  manual `/compact` restored a receipt as 40906 `mixed` from 40882.

Cause: `RunnerCompactionOrchestrator.restoreConfirmedInputUsageBaseline` accepts
a persisted receipt only when `ConfirmedUsageReceipt.provenBy` matches the
active adapter's remeasurement, and `RequestPressureEvaluator.wireProof` binds
the stable material and every ordered wire item - the system message is item 0.
The volatile tier of the system prompt (date line, session/model/provider
identity, memory) is rebuilt every turn by design
(`AgentContextAssembler`), so one memory write changes item 0, the proof fails,
no baseline is restored, `_baselineDeltaTokens` returns null, and admission uses
the full wire estimate. Appending a user turn alone is not the trigger: a pure
append extends the measurement, but every turn can change the volatile tail.

## Locked Decisions

- The volatile tier is per-turn metadata and is excluded from the baseline wire
  proof. Stable identity, context (workspace, AGENTS.md, skills, runtime
  context), tool schemas, request options, route identity and historical
  messages stay inside it.
- No new stored format: the proof payload shape is unchanged; the material is
  normalized before it is measured and hashed.
- The explicit fallback estimate stays exact: the unnormalized measurement is
  still taken for admission when no baseline applies.
- The baseline delta comes from normalized material, and the volatile tail is
  priced separately: positive growth when its earlier cost is known (the live
  baseline), the full current tail when it is not (a restored baseline or a
  pre-normalization proof), and zero for a shrinking tail. The estimate may be
  a little high, never low; documented on the owning page.
- A system message that does not end with the current volatile tail is measured
  unchanged, so an unexpected prompt shape keeps failing closed.

## Gates

### G1 - Diagnosis and task file

- [x] Cause checked in code and against live request dumps, not assumed.
- [x] `745` free on `main` and every local branch; task file written with gates
      and an empty Timing section; committed.

### G2 - Red preflight integration test

- [x] One integration test in
      `agent/test/engine/runtime/compaction_preflight_integration_test.dart`
      reproduces the live shape: a real `BaseOpenAIAdapter` answer confirms
      about 31k input, memory changes, a new user turn is appended, and the next
      preflight must report `mixed` with the confirmed value and an estimate
      below 89500.
- [x] The test fails on the current code and its failure is recorded before the
      repair: `confirmedInputTokens` null, `estimated`, 105039 tokens.

### G3 - Smallest repair

- [x] The baseline material is normalized (volatile system tail removed) at
      stage, preflight and restore, so a same-route confirmed value survives a
      volatile change and only the appended suffix is estimated. After the
      repair the G2 test reports `mixed` with confirmed 31497 and an estimate
      below 89500.
      Review round 2 found this incomplete and it was re-ticked after the
      repair: the delta initially dropped the whole volatile tail, so real
      tail growth went unpriced (a 2200 + 1375 CJK write still admitted 88306,
      below the 89500 trigger). Positive growth is now priced from the live
      baseline, an unknown earlier cost reserves the current tail in full, and
      a shrinking tail clamps to zero; covered for live, restored, shrinking
      and pre-normalization-proof baselines.
- [x] A drift case still falls back: the existing table keeps route, context
      prompt, tool schema, request option, foreign identity and historical
      message drift red, and the new case proves the volatile change is the only
      tolerated difference.

### G4 - Docs, verification and close

- [x] Owning docs page updated (`docs/technical/context_compaction.md`).
- [x] Analyzer and the affected test files run in one command.
- [x] Task file moved to `docs/plans/tasks/done/`.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 87.0 | 20.9 | provider limit or slowness, resources or environment, rework round, unclassified | 2 attempts; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; cause retrying; route terminal-only; provider limit or slowness 6.6m; resources or environment 0.3m; rework round 9m; unclassified 5.1m |
| reviewer r1 [review-339-pressure] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 4.8 | 0.7 | provider limit or slowness, resources or environment, unclassified | cause retrying; cause retrying; route terminal-only; provider limit or slowness 0.3m; resources or environment 0.3m; unclassified 0.2m |
| reviewer r1 [review-339-pressure-r2] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 6.4 | 0.0 | - | route terminal-only |

Estimate vs actual: time 180m vs 114.6m wall; lines 110 vs 573; weight 4 vs -; review rounds 2
