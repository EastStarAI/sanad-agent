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
- A `SKILL.md` read with the file reading tool counts too, with its path.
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

## Acceptance Criteria

- [x] A source range containing a successful load of `A` twice, a failed load of
      `B`, and a successful read of `skills/C/SKILL.md` names exactly
      `` `A`, `skills/C/SKILL.md` `` in that order.
- [x] A skill loaded in the retained tail is not named even when its earlier load
      is inside the removed range.
- [x] The reminder is the last line the model reads, and a summary without names
      has no line.
- [x] A second compaction with no new skill loads names nothing, and the
      previous summary it hands to the summarizing model contains no reminder
      line.
- [x] The persisted boundary keeps the list across a fresh read, and a legacy
      summary row without the field still projects.
- [x] The request measurement of the projected summary is larger with the line
      than without it.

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

Estimate vs actual: time -; lines -; weight -; review rounds -
