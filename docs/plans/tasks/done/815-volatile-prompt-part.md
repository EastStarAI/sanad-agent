---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_time: 45m
estimate_lines: 70
estimate_rationale: "S by one owner method plus one test group; weight 3 by the prefix-cache invariant the change must not move and the three prompt shapes it must prove."
---

# 815 - Know the changing prompt part by its source (card 349)

## Goal

The per-turn volatile tail of the system prompt is removed from baseline
material because it sits after the stable prefix `AgentContextAssembler`
assembled, not because its text was rebuilt and compared; a missing, doubled,
or durable look-alike tail can no longer be counted or removed wrongly, and the
prompt sent to the provider stays byte for byte the same.

## Locked decisions and scope

- **One owner:** `AgentContextAssembler.assemble()` builds the stable prefix and
  the volatile tail once and keeps the prefix as its own value;
  `withoutVolatileTail` consumes that value and never rebuilds the volatile text
  (the previous second copy).
- **Removal is positional:** a leading system message is normalized only when it
  starts with the carried prefix followed by the blank-line separator; the
  remainder is the volatile region by origin. Anything else is returned
  unchanged (fail closed), as before.
- **Missing tail:** a system message whose volatile values changed after
  assembly (a memory write, a date change, a route switch) is still normalized,
  because the prefix did not move.
- **Doubled tail:** every copy after the prefix is removed, not just the last
  one.
- **Durable look-alike:** workspace/user text that happens to equal the volatile
  text lives inside the prefix and is never removed.
- **No prompt change:** the string `assemble()` returns is unchanged; the
  provider prefix cache depends on it and a characterization test pins it.
- Delivery is local: commit only, no push, no PR, no tracker, no runtime.

## Execution gates

### G0 - Discovery

- [x] Read the assembler, its three orchestrator call sites, and the 745
      decisions that introduced `withoutVolatileTail`.
- [x] Prove each prompt shape against the current code before writing code:
      the stale tail and the doubled tail were removed incompletely, and a
      durable copy at the end was removed as if it were the tail.

### G1 - Red-first tests

- [x] Add one `withoutVolatileTail` group to
      `agent/test/engine/agent_context_assembler_test.dart`: stale volatile
      values, doubled volatile part, durable look-alike text, and the unchanged
      no-tail message.
- [x] Record the three failing results against the pre-fix code (re-proved with
      the final test file) while the byte-identity test passed.

### G2 - Implementation

- [x] Carry the stable prefix assembled by `assemble()` as one owner value.
- [x] Remove the volatile region from the leading system message by that
      value; delete the rebuild of the volatile text in
      `withoutVolatileTail`.

### G3 - Verification

- [x] Focused test file green with durations (21 tests, 3002 ms);
      `fvm dart analyze` clean; `agent/test/guards` green (43 tests,
      14156 ms); related `agent_context_date_zone_test` and
      `compaction_preflight_integration_test` green (50 tests, 9006 ms), all in
      the foreground with `TMPDIR=/Volumes/Storage/development/.tmp-tests`.
- [x] `ruby scripts/ci/check_plan_numbers.rb` and
      `ruby scripts/ci/check_done_gates.rb main` from the root with
      `LC_ALL=en_US.UTF-8`.

### G4 - Delivery

- [x] Owning documentation updated: `agent/lib/engine/AGENTS.md` and
      `docs/technical/context_compaction.md`.
- [x] Archive this file to `docs/plans/tasks/done/` and update `docs/llms.txt`.
- [x] Commit locally; no push, PR, tracker, or runtime.

## Acceptance Criteria

- [x] Given a leading system message assembled before the volatile values
      changed, when it is normalized, then the volatile part is gone.
- [x] Given the volatile part appears twice after the stable prefix, when it is
      normalized, then no volatile copy remains.
- [x] Given durable text that ends with the volatile part and no volatile part
      of its own, when it is normalized, then it is returned unchanged.
- [x] Given the same inputs as before the change, when `assemble()` runs, then
      it returns exactly the same string.
- [x] Automated coverage for all four lives in the owning test file.

## Definition of Done

- [x] Analyzer clean, focused tests green with durations, guards green.
- [x] Landing checks pass from the root.
- [x] Owning documentation updated in the same change.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Committed locally; no push, PR, tracker, or runtime started.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4 (terminal) | 9.6 | 0.9 | unclassified | cause provider_unavailable; cause retrying; cause provider_unavailable; cause retrying; route terminal-only; unclassified 0.9m |
| reviewer r1 [review-815-volatile-prompt-part] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 3.5 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 14.7m wall; lines 70 vs 240; weight 3 vs -; review rounds 1
