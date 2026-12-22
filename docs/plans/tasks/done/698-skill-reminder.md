---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 45
estimate_time: 1h
estimate_rationale: "S by one additive summary field, one projection line and one extraction helper; weight 3 by the persistence and prompt-boundary tests."
---

# Skill Reminder After Compaction (card 239)

## Goal

After a compaction, the summary the model reads ends with one line naming the
skills whose loaded text this compaction removed, so the model can reload the
ones its current role or task still needs.

## Locked decisions and scope

- Code extracts the names, not the model: every skill loaded with the
  `skill_load` tool inside the source range that THIS compaction removes, no
  duplicates. A skill whose text is still in the retained tail is not named. A
  failed load is not named.
- Names come from the arguments of every tool call in the source range, whatever
  the tool: a `skill_load` call gives its skill name, and any argument text with
  a path ending in `/SKILL.md` gives that path whole and exactly as written. A
  path containing `$` or `*` is skipped; names are deduplicated exactly in first-seen
  order and the retained tail's names are subtracted. No path normalization, no
  name-to-path matching, no file/directory check, no per-tool branch (card 251).
- Known limit: a path containing spaces is listed only after its last space.
- Every compaction works like the first one: only its own source range counts.
  No list is carried over from an earlier compaction. A name that was not read
  again since the last compaction does not appear.
- The reminder is the last line of the summary the model reads
  (`CompactionSummaryProjection.format`), in English, exactly:
  ``Skills loaded earlier in this conversation; compaction removed their text: `A`, `B`. Before you continue, reload the ones that define your current role or that your current task needs. Skip those that only served finished side work.``
- The previous summary handed to the summarizing model never carries that
  line, so the model cannot copy old names forward.
- The context size measurement counts the line.
- No UI, no setting, no automatic reload, no hook, no schema migration. Manual,
  automatic and overflow compactions share one path; nothing is added per
  trigger.

## Gates

### G0 - Discovery

- [x] Owning code read: `CompactionInternalSummary`, `CompactionSummaryProjection`,
      `ContextCompactionEngine`, `CompactionOperationCodec`, `ModelProjectionBuilder`
      and the existing projection/engine tests.
- [x] Red tests written and observed failing before the implementation.

### G1 - Implementation

- [x] Optional additive `loadedSkillNames` field on the internal summary, encoded
      and decoded with the row; an old row without it reads as an empty list.
- [x] One deterministic extractor names successful `skill_load` calls and
      successful `SKILL.md` `file_read` paths in the source range, deduplicated,
      minus everything the retained tail still carries.
- [x] `CompactionSummaryProjection.format` appends the exact reminder as its last
      line only when the list is non-empty; the projected previous summary handed
      to the summarizing model omits it.
- [x] `buildCandidate` attaches only this compaction's extracted list, after
      continuity validation and before the post-request measurement.

### G2 - Verification

- [x] Focused engine and projection tests green, including the cross-form and
      no-carryover cases.
- [x] `agent/test/guards` green and `fvm dart analyze` clean in `agent/`.

### G3 - Delivery

- [x] `docs/technical/context_compaction.md` and the owning engine contract updated.
- [x] Latest local `main` merged, focused tests rerun, task moved to
      `docs/plans/tasks/done/` and indexed in `docs/llms.txt`.
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_done_gates.rb main` passes.

## Round 2 rework (card 239, review REQUEST-CHANGES)

Coordinator decisions, applied:
1. One key per skill, its folder name: a `skill_load` and a `SKILL.md` read of the same skill compare equal and the first label is shown. Backslash paths are accepted, a call without a tool result is not a load, and no directory-listing check is added.
2. The reminder is stripped only when the LAST line starts with its prefix, never by searching the whole text; a name containing a line break is skipped. No structured second path.
3. The full-pass fit measurement stays on the unstripped prompt: it is under 100 tokens and on the safe side.
4. The names are attached where the selection is consumed (`SkillReminder.attach`); the model copier, the barrel export and the selection getter are gone, and the extractor has one production caller beside the selection it reads. The stored field and the equality lines stay.
5. Engine coverage asserts that the measured context size includes the reminder; tests use real tool result shapes, cover both directions of the cross-form key, and check a legacy summary that mentions the prefix in the middle.

Constraint: `context_compaction_engine.dart` is pinned at its 2026-line size ratchet, so the extractor cannot move into the engine as a private member without a compensating split outside this task's scope. It stays in the selection owner and the engine changes one line in place.

## Round 3 rework (card 239, critic decision)

Supersedes the round-2 design; the coordinator accepted the critic decision.

Scope (card 251, owner decision, replaces the critic's `skill_load`-only
point): every tool call in the compacted range can name a skill, terminal
commands and file reads included; the rest of the critic's design stays.

1. Names come from every tool call in the source range (card 251): a
   `skill_load` call gives its skill name (a failed load is skipped while that
   costs one condition), and one regular expression over the argument text
   gives every path ending exactly in `/SKILL.md`, whole and as written,
   skipping paths with `$` or `*`. Names are deduplicated exactly in first-seen order
   and the retained tail's names are subtracted. No normalization, aliasing,
   file/directory check or per-tool branch; a name too many is acceptable.
2. The reminder is rendered only by the normal model projection and by the
   measurements that price it. The summary pass re-renders the marked
   prior-summary message from the typed previous summary without the reminder,
   and uses that one immutable base for fit, send and repair, so fit and send
   agree and old names never reach the summarizing model. No text is stripped
   from any summary.
3. `CompactionSummaryProjection` keeps a plain render without names and one
   explicit with-names render; the prefix matcher and the stripping helper are
   removed. `appendedProjection` appends only the instruction.
4. `context_compaction_engine.dart` stays at its 2026-line ratchet: the
   summary-pass base is built by a projection owner called in one line.

Tests: a terminal command that reads a `SKILL.md`, a file read, a
`skill_load`, a duplicate and `not-a-skill.md`; the candidate test owns
retained reload and failed loads and compares matched candidates exactly; the
later-compaction test owns prose preservation and the fit/send base;
cross-form, backslash and prefix-strip fixtures are deleted; storage cases
stay.

Result: net production lines against main 104 (112 added, 8 deleted), above
the under-80 target. The floor is the persisted per-boundary list, its one
attachment copy, the summary-pass projection helper and the 2026-line engine
ratchet; no required piece could be removed without dropping a critic
requirement. Verified after merging main: focused engine and projection tests
70 passed (3.75s test, 22s wall, 14.4s queue wait), guards 43 passed (14.2s),
`fvm dart analyze` clean (7s), `context_compaction_engine.dart` at 2026 lines.

## Acceptance Criteria

- [x] A source range containing a successful load of `A` twice, a failed load of
      `B`, a load of `C` without a result, a load of `D` with a null payload and a
      successful load of `E` names exactly `` `A`, `E` `` in that order.
- [x] A skill loaded in the retained tail is not named even when its earlier load
      is inside the removed range.
- [x] The reminder is the last line the model reads, and a summary without names
      has no line.
- [x] A second compaction with no new skill loads names nothing, and the
      previous summary it hands to the summarizing model keeps its prose but
      contains no generated reminder line; fit and send use that same base.
- [x] The persisted boundary keeps the list across a fresh read, and a legacy
      summary row without the field still projects.
- [x] Two matched candidates that differ only in a successful load measure
      exactly the line's cost apart, computed with the production projection.

## Definition of Done

- [x] `fvm dart analyze` clean; focused tests and `agent/test/guards` green with
      durations recorded.
- [x] No secrets, no absolute paths in tracked files, no attribution lines, no
      runtime or supervisor started, nothing pushed to a remote.
- [x] `REPORT.md` records the loaded skills and one example of the exact text the
      model receives.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/subq-savant-1.4-free (terminal) | 72.4 | 22.8 | rework round, unclassified | 3 attempts; route terminal-only; rework round 20.4m; unclassified 2.4m |
| reviewer r1 [review-239-skill-reminder] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.7 | 0.0 | - | route terminal-only |
| reviewer r2 [review-239-skill-reminder] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 1.6 | 11.7 | seat wait, rework round | route terminal-only; seat wait 0.3m; rework round 11.3m |
| reviewer r3 [review-239-skill-reminder] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 4.2 | 37.6 | seat wait, rework round | route terminal-only; seat wait 0.8m; rework round 36.7m |
| reviewer r4 [review-239-skill-reminder] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.3 | 12.8 | seat wait, rework round | route terminal-only; seat wait 12.2m; rework round 0.7m |
| critic | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.0 | 8.9 | seat wait | route terminal-only |

Estimate vs actual: time 60m vs 115.8m wall; lines 45 vs 713; weight 3 vs -; review rounds 4
