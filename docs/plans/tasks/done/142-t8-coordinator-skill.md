---
title: "Task 142-T8: Coordinator skill update"
status: done
current_gate: complete
remaining_estimate: 0%
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
estimate_lines: 120
estimate_time: 90m
---

# Task 142-T8: Coordinator skill update

## Locked owner decisions (2026-12-20)

- **O1 — Planner badge tag (locked 2026-12-20).** The Planner tag is four uppercase machine characters, a hyphen, and four uppercase role characters (for example `MSTD-PLNR`); the machine part comes from the local tag registry. No built-in machine value and no one-Planner-per-machine policy; coordinator tags stay per D5. The single badge contract (one final line `Role — TAG`, uppercase tag, case-insensitive match, nothing after it) is recorded once and aligned with T4.
- **O2 — Planner availability (locked 2026-12-20).** The Planner is bundled alongside the coordinator skill; T7 adds its manifest entry and runs regeneration. This task only references the Planner skill by name and does not edit `agent/bundled_skills.json`.
- **O3 — Release-card trigger (locked 2026-12-20).** No new trigger. The release card is only a pointer into the existing authorized release path and CI rules; the owner explicitly requests the release, the Planner records the card only if asked, and the coordinator runs the authorized path. No inferred readiness, version-cut, signing, or store trigger. Detail lives in the T8 task.

## Goal

The bundled coordinator skill `.agents/skills/sanad-orchestrator/SKILL.md` carries the tracker work
cycle, coordinator boundaries, and delegation rules, with every competing or contradictory sentence
replaced and the generated bundled skill data regenerated, with no duplicated rules across skills.

## Locked decisions and scope

- Plan 142: D1 (tracker neutral), D2 (eight statuses; bug is a type or tag), D3 (two roles; bug card
  start eligibility), D4 (pull order; rank read-only), D5 (coordinator tag, two uppercase
  four-character parts, machine then coordinator, case-insensitive watcher; registry readable by the
  Planner), D6 (comment badge; watcher skips badged and wakes on the owner's), D7 (push watcher, no
  polling, one catch-up read on start), D9/D10 (linked decisions, waiting-on/blocking), D13–D15
  (merge targets, light CI, CI following), D17 (release notes), D26 (machine-local coordinator
  files), D29 (coordinator boundary), D30 (hosting safety), D31 (delegation names), D32
  (attachments), D34 (similar-skills reuse sign-off).
- File: `.agents/skills/sanad-orchestrator/SKILL.md` (bundled; `agent/bundled_skills.json`). Its edit
  requires `fvm dart run tool/generate_bundled_skills.dart` and
  `test/tool/generate_bundled_skills_test.dart`; generated `agent/lib/capabilities/skills/generated_bundled_skills.dart`
  is regenerated, never hand-edited. This task changes no manifest id; T7 adds sanad-planner.
- Shared files: `agent/bundled_skills.json` and `agent/lib/capabilities/skills/generated_bundled_skills.dart`
  are also touched by the sibling task; merge the latest `plan/142-agentic-workflow` branch and
  regenerate before delivery so the generated file matches the combined manifest.
- No separate D33 policy is added here; no new release trigger, tag, or hierarchy; no live tracker
  board; paper cases only (T18 owns the live cycle).
- The coordinator's current private checklist workflow stays valid until T14: the §5 replacement is a
  pointer that keeps the existing private checklist and its template reachable while naming the
  machine-local Markdown coordinator files T14 introduces.
- Tracker I/O detail lives in the machine-local onboarding document (T5); wait mechanics in
  `delegate-task-supervisor`/`sanad-delegate`; CI following, landing, and the release path in
  `sanad-pull-request-lifecycle`. This skill points, never duplicates.
- The local Project Manager skill on the parent project
  (`.agent/skills/sanad-project-manager/SKILL.md`) is existing integration / local onboarding only:
  do not copy it or load it as a competing SOP; T5 reconciles the legacy local path.
- Out of scope: Planner skill (T7), machine-local files (T14), watcher implementation (T4),
  onboarding document (T5), CI implementation/watch (T1/T2).

## Study evidence (D34)

Accepted from the study in the batch out-dir; no repeated broad search. The base is the repository's
own `.agents/skills/sanad-orchestrator/SKILL.md` (MIT, repository-owned); no external skill is
adopted or copied, and every borrowed flow is rewritten in original wording.

| Source | Licence | Use |
|---|---|---|
| `.agents/skills/sanad-orchestrator/SKILL.md` (in-repo) | MIT | Base to edit in place: keep the §1–§4 and §6 shape, replace the contradicting sentences and §5. |
| `.agents/skills/delegate-task-supervisor/SKILL.md`, `sanad-delegate/SKILL.md`, `sanad-pull-request-lifecycle/SKILL.md`, `sanad-agentic-developer/SKILL.md` §2 (in-repo) | MIT | Reference only: wait mechanics, route/context mechanics, CI following and landing, task-plan contract. This skill points, never duplicates. |
| `.agent/skills/sanad-project-manager/SKILL.md` (parent project) | local existing integration | Existing integration / local onboarding only; not copied and never loaded as a competing SOP. T5 reconciles the legacy path. |

Everything else is Plan-derived and written from scratch in original wording: the tracker work cycle,
the badge contract, tag-scoped ownership, the release-card pointer, the hotfix path, the hosting
envelope, delegation names, and attachment retention.

## Contradiction edit map (G0)

| Current skill | Contradicting text | Edit |
|---|---|---|
| Frontmatter, intro | No tracker work cycle; duplicates delegate skills | Name the tracker work cycle and the badge contract; keep pointers to supervisor/delegate/lifecycle. |
| §1 situation check | Cleanup rule not tag-scoped; no tracker wake entry | Scope inventory/use/cleanup to resources carrying this coordinator's own tag; add the single tracker push watcher and one catch-up read on start. |
| §2 communication | No tracker comment rule | Add the shared badge contract and the comment-authorship rule here. |
| §3 delegation | Alternate tracking, scheduling, and hands-on routes; route by blast radius can read as permission to do the work; GitHub Issues as tracking source | Replace with tracker eligibility (`To Do` by priority then read-only rank, or a `bug` card) and delegated execution for every task including tracker setup; size and risk add study, critic, or tester roles without bypassing the `Agentic Review` gate on tracker cards; Issues stay linked intake, not a second board. |
| §4 acceptance and merge | Small-edit exception and coordinator-owned conflict repair; cleanup not tag-scoped | Put review, verification, owner closure, and authorized landing here; keep the 2026-12-19 coordinator allowances (small, simple edit; clean merge of a delivered task branch into the coordinator's plan branch); narrow cleanup to tagged resources. |
| §5 checklist template | Full local checklist template (to move in T14) | Replace with a T14 pointer that keeps the current private checklist workflow and its template pointer reachable before T14 lands. |
| §1/§3/§6 references | Stale skill/section names | Update cross-references after the edits. |

## Gates

### G0 — Evidence and contradiction edit map (15m)
- [x] Accept the study evidence already gathered; record in this task file only the sources actually used, their licence, and why the rest is Plan-derived (D34), with the local candidate above marked existing integration only.
- [x] Record an edit map for every contradicting sentence in the current skill: §1 scope inventory/use/cleanup to owned tags and add the single tracker push/catch-up entry; §2 put the tracker comment rule here; §3 replace alternate tracking, scheduling, and hands-on routes with tracker eligibility/rank and delegated execution (including setup; size/risk selects additional roles, not whether to delegate, and never bypasses the `Agentic Review` gate on tracker cards); §4 place review, verification, owner closure, and authorized landing, narrowing cleanup to tagged resources and retaining the 2026-12-19 coordinator allowances (small, simple edit; clean merge of a delivered task branch into the coordinator's plan branch); keep Issues as linked intake, not a second board; replace the §5 template with a T14 pointer that keeps the current private checklist workflow and its template pointer reachable before T14; update frontmatter, intro, and §1/§3/§6 references.
  - Review finding 1 (BLOCKER) reopened this item: the 2026-12-19 small-edit allowance was wrongly removed; corrected the edit map and the skill text.
  - Review finding 3 (SHOULD-FIX) reopened this item: the size/risk role rules now say they never bypass the `Agentic Review` independent-review gate on tracker cards.
  - Review finding 5 (SHOULD-FIX) reopened this item: task-worktree cleanup now uses the inventory's safe cleanup path and requires both the coordinator's own tag and confirmed landing (merged, not merely pushed) in §1 and §5.
- [x] State the single badge contract shared with T4: one final line `Role — TAG` with role name and uppercase tag (four machine chars + hyphen + four role chars, e.g. `MSTD-CRD1` for Coordinator and `MSTD-PLNR` for Planner), case-insensitive match, nothing after it; roles apply it to every agent tracker comment they write, never to a sub-agent comment.
  - Review finding 4 (SHOULD-FIX) reopened this item: `sanad-orchestrator` §3 is the single owner of the full badge contract; `sanad-planner` references it and keeps only its tag source. The coordinator now references the Planner's Decision-card linkage/numbering and §2 state/closure rule instead of restating them.

### G1 — State/decision/review paper cases (25m)
- [x] Rewrite the tracker work cycle: pick own-tag cards whose start condition holds: `To Do` by priority then read-only column rank, or a `bug` card (D3/D4); first execution write is `In Progress`; enter `Agentic Review` before independent review, then coordinator verification; only then route to `Owner Review` if flagged (UI screenshot first) or `Closed` if not flagged; linked `Decision` card for owner waits and `Blocked` with reason for other waits, when encountered.
  - Review finding 2 (BLOCKER) and the owner correction (2026-12-20) reopened this item: the coordinator sets the waiting card to `Decision`, creates and links the canonical Decision card with the Planner-owned template/linkage contract, announces it with its badge, and alone restores the prior status when the wait resolves; Decision cards are not Planner-only.
- [x] Preserve the owner-only closure rule: `Owner Review` closes only by the owner, with the owner's permission, or under a prior delegation; keep one coordinator per machine.
- [x] State watcher behaviour: a push watcher (tracker webhook → raw inbox → local filter) wakes the coordinator; no polling loop; one catch-up read on start (D7).
- [x] Add four paper cases in this task file: ordinary ranked pull; a bug card outside `To Do`; both wait types (`Decision` and `Blocked`); review/closure order including the flagged screenshot path.

#### Paper case — ordinary ranked pull
Three cards carrying this coordinator's tag sit in `To Do`: priority 2 rank 1, priority 1 rank 3, priority 1 rank 1.
The skill takes the priority 1 rank 1 card first, then the priority 1 rank 3 card, then the priority 2 card. The rank is read only: the coordinator never changes it, and the owner's change wins. Setting `In Progress` is the first write before any sub-agent is dispatched.

#### Paper case — bug card outside `To Do`
A `bug` card carrying this coordinator's tag sits in `Backlog`. Its start condition holds because it is a bug card, so the skill picks it, sets `In Progress` first, and runs the work; the bug is a card type or tag and never a status.

#### Paper case — both wait types
Mid-execution a card needs an owner choice: the Coordinator sets the waiting card to `Decision`, creates and links the canonical Decision card as the blocker using the Decision-card template and linkage contract owned in `sanad-planner` (its own card, never nested, recommended option first, last option "other answer"), and announces it with its badged comment. Another card waits on an external account: it gets `Blocked` with the reason recorded. When a wait resolves, the Coordinator alone restores the card's prior status and resumes the work.

#### Paper case — review and closure order
Execution finishes, so the card enters `Agentic Review`: an independent reviewer checks the change, then the coordinator verifies it. A UI-affecting card flagged for Owner Review attaches a screenshot first and routes to `Owner Review`, where only the owner, the owner's permission, or a prior delegation closes it. A card without the flag routes to `Closed` after verification. The watcher skips the coordinator's badged comment and wakes on the owner's unbadged comment.

### G2 — Release/hotfix, tag isolation, naming, retention, cross-references (25m)
- [x] Release card: only a pointer into the existing authorized release path and CI rules (D14/D17, `sanad-pull-request-lifecycle`); no new trigger, tag, or hierarchy.
- [x] Hotfix path: uses D3 bug eligibility and existing risk-based delegation/landing; a main-owned fix uses `base_branch: main`, `merge_into: main`, and `sync_to` only when a plan needs the landed fix (D13/T9).
- [x] Coordinator boundary (D29): the coordinator delegates task work; every task, including tracker setup, goes to a sub-agent, subject to the two §5 allowances (a small, simple edit, and the clean merge of a delivered task branch into the coordinator's own plan branch); with several coordinators each names, uses, and cleans only resources carrying its own tag.
  - Review finding 1 (BLOCKER) reopened this item: restored the 2026-12-19 allowances in the skill's §5 item 3 and pointed the §4 delegation rule at them.
- [x] Delegation names (D31): `<role>-<short branch slug>`, with `-r2`, `-r3` on repeats — named once here, mechanics referenced in the supervisor skill.
- [x] Hosting safety (D30): no wasted runs or API calls locally or in the cloud; public-repo envelope (light PR checks of about ten minutes, about 25 runs on a busy day, at most 4 concurrent jobs and 2 macOS jobs, macOS minutes for release work); no polling loops against any hosting or tracker API; backups never refetch everything. Link to T1/T2's CI implementation/watch, adding no new command and not rewriting CI.
- [x] Attachments (D32): when tracker storage runs short, old attachments on closed cards are removed first; no other retention policy.
- [x] Point to the tracker onboarding document for tracker I/O and to supervisor/delegate/lifecycle for their own mechanics; remove duplicated commands.

### G3 — Regeneration, focused verification, handoff (25m)
- [x] From `agent/`, run `fvm dart run tool/generate_bundled_skills.dart` and commit the regenerated `agent/lib/capabilities/skills/generated_bundled_skills.dart` in the same delivered change as the skill edit.
- [x] Run `test/tool/generate_bundled_skills_test.dart` through the shared test runner when available, and bounded `fvm dart analyze` in `agent/`.
- [x] Verify the generated diff matches the skill source and that this task changes no manifest id in agent/bundled_skills.json (the only new id is T7's sanad-planner).
- [x] In-skill D1 review of changed files including generated content: no tracker product name, identifier, endpoint, or concrete command, while distinguishing the existing source host and issue URLs from the external tracker.
- [x] Update `docs/llms.txt` and any owning doc only where a statement actually became stale; move this task file to `docs/plans/tasks/done/142-t8-coordinator-skill.md` in the last commit.

## Acceptance Criteria

- [x] Given an ordinary card in `To Do` carrying the coordinator tag, when the coordinator wakes, then the skill picks it by priority then rank, sets `In Progress` first, and handles its waits; given a `bug` card outside `To Do`, then the bug eligibility path applies.
- [x] Given a card finishing execution, then the skill enters `Agentic Review` before independent review, verifies after review, and only then routes to `Owner Review` (screenshot first for UI) or `Closed`; `Owner Review` closes only by the owner or authorized delegation.
  - Review finding 3 (SHOULD-FIX) reopened this item: size/risk role rules are qualified so they never skip the `Agentic Review` independent review on tracker cards.
- [x] Given a badged agent comment or an owner's unbadged comment, then the single shared badge contract lets the watcher skip the first and wake on the second; the skill states no polling loop and one catch-up read on start.
- [x] Given a release request or a hotfix, then the skill points to the existing authorized release/CI path or uses existing bug eligibility and merge targets, with no new trigger, tag, review sequence, or CI command.
- [x] Given the skill edit, when the generator and its test run, then generated data matches the source, the test passes, and manifest ids are unchanged by this task (T7's sanad-planner is the only addition).
- [x] Given any changed repository file including generated content, when reviewed for D1, then no external tracker product name, identifier, endpoint, or command appears.

## Definition of Done

- [x] `.agents/skills/sanad-orchestrator/SKILL.md` updated with the edit map fully replaced; bundled skills regenerated; generator test and bounded `fvm dart analyze` pass.
- [x] Paper cases and contradiction edit map recorded in this task file; D1 review clean; `docs/llms.txt` and stale owning docs updated.
- [x] Task file moved to `docs/plans/tasks/done/`; source and generated data in the same delivered change; commits use the repository identity with no attribution lines.

## Verification Evidence

- Contradiction edit map applied: §1 tag-scoped cleanup plus tracker push/catch-up entry; §2 tracker work cycle; §3 badge contract; §4 delegation boundary with Issues as linked intake; §5 owner closure and tag-scoped cleanup, retaining the 2026-12-19 allowances (small, simple coordinator edits and the clean merge of a delivered task branch into the coordinator's plan branch); §6 release-card pointer, hotfix path, hosting envelope, attachment retention; §7 checklist pointer that keeps the current private checklist workflow reachable before T14; §8 cross-references including `sanad-planner`.
- D1 scan over `.agents/skills/sanad-orchestrator/`, this task file, and the regenerated `agent/lib/capabilities/skills/generated_bundled_skills.dart`: no external tracker product name, identifier, endpoint, or concrete command found; `GitHub Issues` remains the repository's linked intake.
- `cd agent && fvm dart run tool/generate_bundled_skills.dart` — `Generated lib/capabilities/skills/generated_bundled_skills.dart: 8 skills, 63 files.`; the regenerated diff is the coordinator `SKILL.md` content only (3 insertions, 3 deletions) and `agent/bundled_skills.json` is unchanged by this task.
- `cd agent && TMPDIR=/Volumes/Storage/development/.tmp-tests fvm dart test test/tool/generate_bundled_skills_test.dart test/capabilities/skills/bundled_skill_manager_test.dart` — 23 tests passed.
- `cd agent && fvm dart analyze` — no issues found.
- Review r2 fixes: small-edit/plan-merge allowances restored (§5 item 3, §4 pointer); coordinator waits set `Decision`, create/link the Decision card with the Planner template and badge, and restore status alone (owner correction 2026-12-20); tracker cards keep `Agentic Review` regardless of size; one owner for badge (§3) and linkage/numbering (`sanad-planner`); tag-plus-confirmed-landing cleanup; merged latest `plan/142-agentic-workflow` (T11) and regenerated: `Generated ...: 8 skills, 63 files.`, 23 tests passed, analyzer clean.

Out of scope follow-ups: T4 aligns badge filtering; T5 reconciles onboarding and legacy path; T14 moves machine-local heading content; T18 runs the live cycle.
