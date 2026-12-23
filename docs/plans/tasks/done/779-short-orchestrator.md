---
base_branch: main
merge_into: main
size: M
weight: 3
estimate_lines: 450
estimate_time: 40m
estimate_rationale: "Docs refactor across one bundled skill, four new reference files, six pointer updates, one bounded guard test, and bundled-skill regeneration."
---

# Task 779 — Short Coordinator Skill with On-Demand References (card 445)

## Goal

Shrink `.agents/skills/sanad-orchestrator/SKILL.md` from 33,441 characters to at most 9,000 characters so the coordinator can coordinate directly from it after compaction without re-reading reference material, while moving every remaining rule (without dropping or duplicating any rule) into four on-demand files under `.agents/skills/sanad-orchestrator/references/`, adjusting all `sanad-orchestrator §N` pointers, guarding the size and reference links with one bounded test, and regenerating bundled skills.

## Locked Decisions and Scope

- No separate summary file: `SKILL.md` itself becomes the short file (avoids drift between two copies).
- Target layout under `.agents/skills/sanad-orchestrator/`:
  - `SKILL.md` (<= 9,000 characters): intro, `§1 First action`, `§2 Card cycle`, `§3 Communication`, `§4 Rules that must never be broken`, `§5 When you need X, read Y`.
  - `references/delegation-and-briefs.md` (new): plan before building, delegated roles and roles table, study/critic, task-file execution, brief boilerplate, delegation names, queue order, same-session hygiene, route flags, recovery, reference first, UI/design suggestions, browser agents, role outputs and done definitions.
  - `references/review-acceptance-merge.md` (new): review thresholds/sorting/D56/design critic, acceptance and timing (D43), coordinator allowances, protected review labels, flaky tests and CI plans, task vs plan and merge ownership table, worktrees, environment lifecycle.
  - `references/release-hotfix-hosting.md` (new): release card, hotfix path, hosting safety (D30), attachments (D32).
  - `references/setup-modes-machines.md` (new): private checklist contract, work-state modes, several machines, tracker unreachable (D40), first setup with the user.
  - `references/checklist-template.md` (existing, pointers updated).
  - `references/onboarding-template.md` (existing, pointers updated).
  - `references/tracker-capabilities.md` (existing, unchanged).
- Out of scope: `.agents/skills/delegate-task-supervisor/` (owned by task 778), runtime launches, pushes, PRs, attribution lines.
- Tracked text stays generic: no tracker product name, identifier, endpoint, command, machine path, or private fact.
- One rule lives in one place only: core invariants stay in `SKILL.md`; extended procedures live in the owning `references/*.md` file and link back instead of copying.

## Rule Mapping Table (old `SKILL.md` -> new place)

| Old location | Rule / item | New location | Note |
|---|---|---|---|
| Frontmatter | `name`, `description` | `SKILL.md` frontmatter | Shortened; meaning preserved |
| Intro ¶1 | Role purpose (coordinate planning, delegation, acceptance, merges; standing rules, cycle, checklist pointer) | `SKILL.md` intro | Shortened |
| Intro ¶1 | Command detail belongs to `delegate-task-supervisor` and `sanad-delegate` | `SKILL.md` §5 table | Merged with old §8 delegation-mechanics row (single pointer list) |
| Intro ¶1 | Tracker operations are intents only; onboarding doc maps them; never write tracker product/id/endpoint/command | `SKILL.md` intro | Shortened |
| Intro ¶1 | Read `references/tracker-capabilities.md` when choosing/onboarding a tracker | `SKILL.md` §5 table | Merged with existing reference links |
| Intro ¶1 | Mode line (`local`/`tracker`); `local` mapping in `sanad-planner` ("Work-state mode") | `SKILL.md` intro (read-first trigger + pointer); `references/setup-modes-machines.md` ("Work-state modes") | Trigger (read before acting, never force a tracker) in intro; checklist contents and mode-switch contract in reference |
| Intro ¶2 | Skill names portability (equivalent project skills) | `SKILL.md` intro | Shortened |
| Intro ¶3 | Planner vs Coordinator separation (`To Do` is shaped and ready) | `SKILL.md` intro | Shortened |
| §1 ¶1 | Situation check timing (start, after compaction, before shared resource dispatch, after merge/cleanup, before status report) | `SKILL.md` §1 | Shortened |
| §1 ¶1 | Confirm role-table skills installed before dispatch | `SKILL.md` §1 | Preserved |
| §1 ¶1 | Minimum re-read set after compaction (brief, SKILL.md, checklist, task file; reload others on demand) | `SKILL.md` §1 | Preserved (no longer says `§1–§7`) |
| §1 bullet 1 | Read-only inventory (`./scripts/sanad-dev inventory`, lists worktrees/runtimes/clients/slots/orphans + cleanup; project equivalent) | `SKILL.md` §1 | Shortened |
| §1 bullet 2 | Own-tag-only resources & cleanup; inventory cleanup only after confirmed merge (backup push != landed); report orphans/stale refs for approval | `SKILL.md` §1 | Single owner; `SKILL.md` §4 item 6 and `references/review-acceptance-merge.md` ("Worktrees") point to §1 |
| §1 bullet 3 | Push watcher wake entry (webhook -> raw inbox -> local filter, no polling, checklist read ensures watcher runs, no login autostart, catch-up read, `local` source in `sanad-planner`) | `SKILL.md` §1 | `tracker` mode only (`local` external events off per `sanad-planner`); merged with old §8 guard rule; `SKILL.md` §4 item 7 points to §1 |
| §2 ¶1 | Eight statuses (`Backlog`, `To Do`, `In Progress`, `Decision`, `Blocked`, `Agentic Review`, `Owner Review`, `Closed`); bug is type/tag; both modes (`local` via `sanad-planner`) | `SKILL.md` §2 | Shortened |
| §2 ¶2 | Coordinator-created cards follow Planner Estimation (Size, Points, Component, Platform; Decision cards exempt) | `SKILL.md` §2 | Preserved |
| §2 Pick | Own tag for both pickup paths (`To Do` priority then read-only rank, or `bug` anywhere) + start condition; Owner Review flag on pickup when owner created or visible/tryable | `SKILL.md` §2 | Shortened; own-tag check explicitly covers both `To Do` and `bug` |
| §2 Start | Named card + configured hook moves to `In Progress` on attempt start; else manual before work begins | `SKILL.md` §2 | Preserves both prerequisites and attempt-start timing |
| §2 Run | Dispatch to sub-agent; card links task file, branch, PR | `SKILL.md` §2 | Shortened |
| §2 Review, verify | Reviewer attempt start (named card + configured hook) moves to `Agentic Review`; without either, manual on execution finish; finishing never moves/closes; independent reviewer then coordinator verification; flagged -> `Owner Review` (UI: attach screenshot first + closing line), unflagged -> `Closed` | `SKILL.md` §2 | Preserves both prerequisites, attempt-start timing, and flagged vs unflagged routing |
| §2 Owner Review | Flagged cards never close before owner sees them; `Owner Review` closes only by owner, permission, or prior delegation; send-back returns to `In Progress` on rework start; one coordinator per machine | `SKILL.md` §2 | Preserved; closing effect tied explicitly to flagged cards |
| §2 Waits | Owner decision / owner-only step -> Decision card blocker (`sanad-planner` template/linkage) + `Blocked` ref; `Decision` holds Decision cards only (D58); then ask the same question in chat (choices + card number); stated-assumption work keeps status; other waits `Blocked` + reason; timed/measurement waits get reminder, fire -> act or reschedule with written reason; execution wait resolves -> restore prior status and resume work (Planner restores shaping waits) | `SKILL.md` §2 | Single owner; `SKILL.md` §3 "Decision card first" points here |
| §3.1 | Comments & badge: only Planner/Coordinator comment; final line `Role — TAG` (uppercase 4 chars, hyphen, 4 uppercase role chars, case-insensitive, nothing after); 11 role codes (O-6: Ops existing, `browser`/`issue writer` roles, `user-facing` audience); tag from registry (coordinator first, machine second, D52); unregistered -> propose in that format and ask owner to approve or give another value, never self-adopt; never sub-agent comments; watcher skips badged; `local` mode no comment/badge | `SKILL.md` §3 | Preserves full-tag uppercase and approval/replacement rules |
| §3.2 | Status form (`Running`, `Done since the last report`, `Next`, `Changed from what was agreed` when changed, `Decisions needed`); each item is 1 line (4–5 words owner's language + code); title first then number; tool vs agent wording; RTL starts every line with a word in owner's language; `Done` separates implemented/reviewed/verified/merged; deferred list; partially answered decisions -> rest as assumptions; fixed closing line or decision question; `Decisions needed` is owner's one queue with mode-to-source mapping (Decision cards `tracker`, `Waiting on the owner` `local`, `Owner Review` cards), no copy | `SKILL.md` §3 | Preserves per-item line, RTL language, and explicit mode-to-source queue mapping |
| §3.3 | Never invent owner decisions; follow loaded skill gates literally | `SKILL.md` §3 | Preserved; "Decision card first" points to §2 (Waits) |
| §3.4 | Challenge agent conclusions contradicting daily practice; screen claims unverified until re-read and quoted | `SKILL.md` §3 | Preserved |
| §3.5 | No private information in public repo, skills, or Issues | `SKILL.md` §3 | Preserved |
| §4 Plan | Plan before building (study first, roadmap under `docs/plans/`, 15–30 min tasks, `docs/plans/tasks/<id>-<name>.md`, Issues linked intake, numbering in `sanad-planner`) | `references/delegation-and-briefs.md` ("Plan before building") | Moved |
| §4 Delegate | Coordinator delegates task work including tracker setup, subject to the two allowances; size/risk picks extra roles; load developer & lifecycle skills; don't become bottleneck | Core rule: `SKILL.md` §4; role sizing & skill pointers: `references/delegation-and-briefs.md` ("Delegated roles") | Split invariant vs procedure (no duplication) |
| §4 Delegated roles | Separate configured identities; independent reviewer in fresh session (D51), fail closed; Draft PR after 1st accepted gate; ready/merge auth boundaries; reviewer maintainability proposals threshold | Core invariant: `SKILL.md` §4; rest: `references/delegation-and-briefs.md` ("Delegated roles") | Split invariant vs procedure |
| §4 Roles table | Roles come only from user's roles table in checklist; change only on direct order; table lists every skill each role loads | `references/delegation-and-briefs.md` ("Roles table") | Moved |
| §4 Study | Study only when it pays (simple -> writer + short task file; M/L/decisions -> study with coordinator-closable vs owner-only split, root cause file:line, minimal fix, tests, `<out-dir>/<id>-task.draft.md`; critic reviews draft + competing-path reason; writer 1st gate commits; log coordinator-closed; parked Issue split) | `references/delegation-and-briefs.md` ("Study and critic") | Moved |
| §4 Task file | Task file drives execution (goal, locked decisions, ordered gates, acceptance criteria; brief points to it; decisions/critic changes written to file before dispatch; follow ticked gates) | `references/delegation-and-briefs.md` ("Task file drives execution") | Moved |
| §4 Brief boilerplate | First line `TASK <id> — <role> — <short name>`; worktree off base/plan; no primary edit; bounded tests; free plan number; exact scope + follow-ups; no attribution; no runtime/process mutations; out-dir reports + `$TMPDIR` scratch; load-first block + manifest parity (`agent/skill_roles.json`, `agent/external_skills.json`); external D35 readiness (`full`, ignore slash commands, below repo rules, never cut validation/security/data safety/a11y); wrapper + upstream guide + readiness; scope-discipline paragraph | `references/delegation-and-briefs.md` ("Brief boilerplate") | Moved |
| §4 Delegation names | `<role>-<short branch slug>`, `-r2`, `-r3` on repeats | `references/delegation-and-briefs.md` ("Delegation names") | Moved |
| §4 Keep every seat busy | Priority order is queue order; enqueue all unblocked tasks (studies first, non-overlapping writers); empty seat only when all remaining blocked, say why | Core rule: `SKILL.md` §4 ("Never idle while startable work exists"); queue note: `references/delegation-and-briefs.md` ("Queue order") | Core rule promoted to §4 |
| §4 Same-session hygiene | Context share check before new task; compact at >=75%; re-read skills on role change & after compaction | `references/delegation-and-briefs.md` ("Same-session continuation") | Moved |
| §4 Route flags | `session show` first; never resend `--provider`/`--model`/`--thinking-mode` on same session unless intended; fallback switch is intended | `references/delegation-and-briefs.md` ("Route flags") | Moved |
| §4 Recovery policy | Daemon owns recovery; coordinator decides next move; `sanad-delegate` §7.4; clarify only from existing owner decisions | `references/delegation-and-briefs.md` ("Recovery policy") | Moved |
| §4 Reference first | `docs/operations/reference_projects.md`, refresh >7d without checkout, cite commit, approval outside list, adopt file:line, critic judges against it, search existing path first, competing path needs written reason, beyond-reference needs reason else follow-up, stop iterating custom code after failed review or first real run | `references/delegation-and-briefs.md` ("Reference first") | Moved |
| §4 UI/design follow-ups | Agent-suggested UI/design changes are never follow-ups (at most open question "owner decision") | `references/delegation-and-briefs.md` ("UI and design suggestions") | Moved |
| §4 Browser agents | Own browser, check existing signed-in session, owner signs in, stop before Send/Submit, never type passwords | `references/delegation-and-briefs.md` ("Browser agents") | Moved |
| §4 Reviews | Both finding classes & routing (`"Blocks the merge"` -> writer; `"After the merge"` -> own card, never holds merge); max 2 review rounds over whole card/tasks/live repairs (round 2 checks only round 1's fixes in reviewer's same session; role change starts a new session); 2nd rejection stops card and asks owner through Decision card (§2; opening alone is not the handoff); non-card threshold (~300 lines or risk areas), D56 repair weight, critic option on 2nd rejection, finished/live-tested merge-delta review, design critic | Core rules, finding classes/routing, session/role-change rule, and 2nd-rejection handoff: `SKILL.md` §4 (item 3); threshold/D56/critic/merge-delta/design critic: `references/review-acceptance-merge.md` ("Reviews") | Split invariant vs detail; reference points back to `SKILL.md` §2/§4 without repeating; `SKILL.md` §5 directs opening the review reference before verification or landing |
| §4 Safety | No `env`/`printenv`, never print secrets, never sign in/enter credentials, kill only inspected PID/recorded group, stop on OS credential/permission dialog | `SKILL.md` §4 | Preserved |
| §5.1 | Completed is not accepted (stage order, card closure pointer, Timing table D43 via `timing-report.mjs` with estimate vs actual & tracker description append never comment, post-live-test `Obstacles`) | `references/review-acceptance-merge.md` ("Acceptance and timing") | Moved |
| §5.2 | Merging without asking only under decision in force & its written conditions | `SKILL.md` §4 (paired with never merge without reviewer approval) | Promoted to §4 |
| §5.3 | Coordinator does not do task work; two allowances (small simple edit, clean task->plan merge) | Core rule: `SKILL.md` §4; allowance detail: `references/review-acceptance-merge.md` ("Coordinator allowances") | Split invariant vs detail |
| §5.4 | Protected review labels (decision in force, coordinator diff review, evidence comment, re-verification dispatch) | `references/review-acceptance-merge.md` ("Protected review labels") | Moved |
| §5.5 | Flaky test fixed at cause; CI/release-speed work only after all decisions agreed as one bundled plan | `references/review-acceptance-merge.md` ("Flaky tests and CI plans") | Moved |
| §5.6 | Task versus plan + Merge ownership table (D54 checklist override, one worktree/branch/PR, main->plan merge never rebase, no per-task PR / `plan/**` ruleset / separate CI trigger, push one task at a time) | `references/review-acceptance-merge.md` ("Task versus plan") | Moved; both cleanup instructions cross-reference "Worktrees" below |
| §5.7 | Worktrees (one task/worktree/writer, overlap never delays start, remove only after confirmed merge & green push, save uncommitted content, primary checkout clean on every event; inventory cleanup/own-tag/confirmed-landing rules in `SKILL.md` §1) | `references/review-acceptance-merge.md` ("Worktrees") | Moved; points to `SKILL.md` §1 for cleanup/own-tag/confirmed-landing rules |
| §5.8 | Environment lifecycle (coordinator starts/keeps/stops, check every event & completion, no new env without approval, clean up merge/cancel, own tag only) | `references/review-acceptance-merge.md` ("Environment lifecycle") | Moved |
| §6 Release card | Pointer only into authorized release path & CI rules (D14/D17, `sanad-pull-request-lifecycle`) | `references/release-hotfix-hosting.md` ("Release card") | Moved |
| §6 Hotfix path | Bug card start condition + risk-based delegation/landing; `base_branch: main`, `merge_into: main`, `sync_to` only when plan needs fix | `references/release-hotfix-hosting.md` ("Hotfix path") | Moved |
| §6 Hosting safety (D30) | Envelope (~10 min PR checks, ~25 runs/day, <=8 concurrent jobs, <=2 macOS jobs, macOS kept for release); no polling loops; backups never refetch everything; no new CI command/rewrite | `references/release-hotfix-hosting.md` ("Hosting safety (D30)") | Moved |
| §6 Attachments (D32) | Storage short -> old attachments on closed cards removed first; no other retention policy | `references/release-hotfix-hosting.md` ("Attachments (D32)") | Moved |
| §7 ¶1 | Private checklist contract (outside repo, generic rules here via PR, checklist repeats/states no rule, D54, owner prefs in user section) | `references/setup-modes-machines.md` ("Private checklist") | Moved |
| §7 ¶2 | Mode line (`local`/`tracker`, never force, what each mode keeps/drops, two owner commands around compaction) | Trigger: `SKILL.md` intro; contents & compaction commands: `references/setup-modes-machines.md` ("Work-state modes") | Trigger in `SKILL.md` intro; full checklist-contents contract in reference |
| §7 ¶3 | `local` substitution of §2 mapped in `sanad-planner` ("Work-state mode") | Merged with Intro pointer / `references/setup-modes-machines.md` ("Work-state modes") | Single mapping pointer |
| §7 Several machines | Work state follows mode; shared vs per machine vs per clone; own tag both modes & local/remote (D52); Remote Agent is execution location | `references/setup-modes-machines.md` ("Several machines") | Moved |
| §7 Tracker unreachable | D40 stale snapshot, report and ask owner to continue or wait | `references/setup-modes-machines.md` ("Tracker unreachable (D40)") | Moved |
| §7 First setup | Agree config tables before first delegation, read template, propose fitting set, verify skills installed, write only after acceptance/correction | `references/setup-modes-machines.md` ("First setup with the user") | Moved |
| §7 Template pointers | `checklist-template.md`, `onboarding-template.md` | `SKILL.md` §5 table | Merged with existing reference links |
| §8 On-demand skills | Owning skills for tracker roles, delegation mechanics, runtime control, review evidence, testing | `SKILL.md` §5 table | Merged into "When you need X, read Y" table |
| §8 Watch guard rule | Keep a watcher supervised by starting the guard beside it and starting both again after either ends (`tracker` mode) | `SKILL.md` §1 (`SKILL.md` §4 item 7 points to §1) | Single owner in §1 so watch + guard stays visible after compaction without repetition |
| §9 Role outputs table | 11-row Role / Output / Done when table | `references/delegation-and-briefs.md` ("Role outputs and done definitions") | Moved |

## Gates

### G0 — Task file and mapping table
- [x] Confirm task number `779` is free on `main` and write `docs/plans/tasks/779-short-orchestrator.md` with target layout and rule-by-rule mapping table.

### G1 — Red size and reference guard test
- [x] Add one bounded test in `agent/test/tool/generate_bundled_skills_test.dart` failing when `sanad-orchestrator/SKILL.md` exceeds 9,000 characters or any `references/*.md` file it names is missing.
- [x] Run the test and confirm it fails (red) on the current 33,441-character `SKILL.md`.

### G2 — Split `sanad-orchestrator` and update pointers
- [x] Write shortened `.agents/skills/sanad-orchestrator/SKILL.md` (<= 9,000 chars).
- [x] Move remaining rules into the four new `references/*.md` files with no rule dropped and no rule duplicated.
- [x] Update every `sanad-orchestrator §N` pointer in `.agents/skills/sanad-agentic-developer/SKILL.md`, `.agents/skills/sanad-pull-request-review/SKILL.md`, `.agents/skills/sanad-orchestrator/references/checklist-template.md`, and `.agents/skills/sanad-orchestrator/references/onboarding-template.md` (and verify `.agents/skills/sanad-planner/SKILL.md` §2/§3 pointers remain accurate).
- [x] Verify the new test passes (green).

### G3 — Bundle regeneration, verification, and archive
- [x] Run `fvm dart run tool/generate_bundled_skills.dart` and `--check` from `agent/`.
- [x] Run landing checks: `agent/test/guards`, `agent/test/tool/generate_bundled_skills_test.dart`, `agent/test/capabilities/skills/bundled_skill_manager_test.dart`, and from root with `LC_ALL=en_US.UTF-8`: `ruby scripts/community/validate_governance.rb`, `ruby scripts/ci/check_plan_numbers.rb`, `ruby scripts/ci/check_done_gates.rb main`.
- [x] Move this task file to `docs/plans/tasks/done/779-short-orchestrator.md` and update `docs/llms.txt`.
- [x] Commit locally with no attribution lines, no push, no PR.

## Acceptance Criteria
- [x] `.agents/skills/sanad-orchestrator/SKILL.md` is at most 9,000 characters (`wc -c` / Dart `length`).
- [x] Every rule in the old `SKILL.md` maps to a single authoritative place in the table above.
- [x] Bounded test in `agent/test/tool/generate_bundled_skills_test.dart` fails when `SKILL.md` > 9,000 chars or a named `references/*.md` file is missing, and passes on the finished files.
- [x] Every `sanad-orchestrator §N` pointer in skills and templates resolves to the right file and section.
- [x] `fvm dart run tool/generate_bundled_skills.dart --check` passes.
- [x] No tracker product name, machine path, or private fact appears in the edited tracked files.
- [x] Governance, plan-number, done-gate, and agent guard/skill tests pass.

## Definition of Done
- [x] All gates checked with recorded command evidence.
- [x] Bundled skills regenerated and `--check` clean.
- [x] Task file moved to `docs/plans/tasks/done/779-short-orchestrator.md` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| writer | gemini-helium-high (terminal) | 3.7 | 0.0 | - | route terminal-only |
| reviewer r1 [review-779-short-orchestrator] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 1.9 | 0.0 | - | route terminal-only |
| writer | gemini-helium-high (terminal) | 3.4 | 0.0 | - | route terminal-only |
| reviewer r1 [review-779-short-orchestrator-r2] | 72a58d55-61e8-427d-b780-bb1a6d9fbf11/gpt-6.2-sol (terminal) | 1.7 | 0.0 | - | route terminal-only |

Estimate vs actual: time 40m vs 11.9m wall; lines 450 vs 735; weight 3 vs -; review rounds 2
