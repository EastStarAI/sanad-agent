---
base_branch: main
merge_into: main
size: S
weight: 3
estimate_lines: 70
estimate_time: 45m
estimate_rationale: "S by one extraction helper and two doc lines; weight 3 by the reminder, collision and order tests."
---

# Skill Name Once in the Reminder (card 500)

## Goal

After a compaction, the skills reminder names each removed skill once by its
folder name instead of repeating it as the full `SKILL.md` path, while a folder
name shared by different skills in different roots stays distinguishable.

## Locked decisions and scope

- A successful `skill_load` call contributes its canonical skill name; the
  reminder shows that name, never the full path.
- Every argument path ending exactly in `/SKILL.md`, from any tool, contributes
  the folder directly above it. Paths containing `$` or `*` are skipped. A
  `skill_load` name and a `SKILL.md` read of the same folder collapse into one
  name, in first-seen order.
- When the same folder name appears at more than one `SKILL.md` path (different
  roots), those entries keep their paths so the two stay distinguishable:
  `skill_load` resolves a bare name through root precedence and would reload
  only the first root's skill.
- A skill the retained tail still carries is not named; the retained tail
  matches by exact path or by name.
- Only `_labels` and its small helpers in `compaction_tail_selector.dart` change;
  `context_compaction_engine.dart` is untouched.

## Gates

### G0 - Discovery

- [x] Owning code read: `compaction_tail_selector.dart`, `SkillRegistry` name
      resolution and root precedence, the existing reminder tests and docs.

### G1 - Implementation

- [x] Skills are extracted as canonical name plus optional `SKILL.md` path;
      labels are the folder name, with paths kept for a folder name that maps
      to more than one path.

### G2 - Verification

- [x] Focused reminder and candidate tests green with durations recorded.
- [x] `fvm dart analyze` clean in `agent/`; `agent/test/guards` green.

### G3 - Delivery

- [x] `docs/technical/context_compaction.md` and `agent/lib/engine/AGENTS.md`
      updated for the folder-name behaviour.
- [x] Task moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] `LC_ALL=en_US.UTF-8 ruby scripts/ci/check_plan_numbers.rb` and
      `ruby scripts/ci/check_done_gates.rb main` pass.

## Acceptance Criteria

- [x] `skill_load("graphify")` together with a read of a `graphify/SKILL.md`
      path names `graphify` once, in either order.
- [x] Two different skills with the same folder name in different roots stay
      distinguishable by their paths.
- [x] First-seen order is kept and the retained tail still subtracts by path or
      name.

## Definition of Done

- [x] `fvm dart analyze` clean; focused tests and `agent/test/guards` green with
      durations recorded.
- [x] No secrets, no absolute paths in tracked files, no attribution lines, no
      runtime or Test Home started, nothing pushed to a remote.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 12.0 | 0.0 | - | route terminal-only |
| reviewer r1 [review-816-skill-name-once] | 6982859f-48cb-4025-9821-1326b7d332bf/deepseek-v4.1-flash (terminal) | 7.3 | 0.0 | - | route terminal-only |

Estimate vs actual: time 45m vs 19.9m wall; lines 70 vs 375; weight 3 vs -; review rounds 1
