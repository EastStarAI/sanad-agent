---
title: "Task 142-T7: Planner role skill"
status: done
current_gate: complete
remaining_estimate: 0%
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
estimate_lines: 160
estimate_time: 90m
---

# Task 142-T7: Planner role skill

## Locked owner decisions (2026-12-20)

- **O1 — Planner badge tag (locked 2026-12-20).** The Planner tag is four uppercase machine characters, a hyphen, and four uppercase role characters (for example `MSTD-PLNR`); the machine part comes from the local tag registry. No built-in machine value and no one-Planner-per-machine policy; coordinator tags stay per D5. The single badge contract (one final line `Role — TAG`, uppercase tag, case-insensitive match, nothing after it) is recorded once and aligned with T4.
- **O2 — Availability (locked 2026-12-20).** `.agents/skills/sanad-planner/` lives with the coordinator skill and is bundled like it: add `sanad-planner` to `agent/bundled_skills.json` (with `LICENSE` in the skill directory), run `agent/tool/generate_bundled_skills.dart`, and run `agent/test/tool/generate_bundled_skills_test.dart` plus bounded `fvm dart analyze` in `agent/`.
- **O3 — Release-card trigger (locked 2026-12-20).** No new trigger. The release card is only a pointer into the existing authorized release path and CI rules; the owner explicitly requests the release, the Planner records the card only if asked, and the coordinator runs the authorized path. No inferred readiness, version-cut, signing, or store trigger. Detail lives in the T8 task.

## Goal

A Planner role skill lets an agent hold the owner conversation, shape a task and its decisions, and
create the card, linked Decision cards, and rank on the tracker using only the tracker-neutral
operation vocabulary mapped by the machine-local onboarding document.

## Locked decisions and scope

- Plan 142: D1 (say "the tracker"; no product, identifier, endpoint, or command in repository text),
  D3 (Planner shapes, Coordinator runs), D4 (Planner sets rank on owner request or its own judgment;
  owner's change wins; Coordinator reads), D6 (badge rule, shared contract), D8 (card content),
  D9 (decision content and blocking rank), D10 (plans, links, waiting-on/blocking), D11 (task number),
  D12 (card vs. task file), D27 (chat decision recorded at once), D28 (bulk import in batches of ten
  after approval), D33 (owner language from machine-local preferences; no fixed language), D34
  (similar-skills search and reuse sign-off).
- Availability (O2 locked): one small bundled repository skill `.agents/skills/sanad-planner/`
  (`SKILL.md` + `LICENSE`), containing compact card/decision templates and bulk-import steps; split
  into references only if scanning suffers. Added to `agent/bundled_skills.json` and treated like
  `sanad-orchestrator`; G3 runs the generator, generator test, and bounded analyzer.
- Shared files: `agent/bundled_skills.json` and `agent/lib/capabilities/skills/generated_bundled_skills.dart`
  are also touched by the sibling task; merge the latest `plan/142-agentic-workflow` branch and
  regenerate before delivery so the generated file matches the combined manifest.
- No universal write approval: rank judgment (D4) and immediate chat-decision recording (D27) need
  no approval; unresolved owner choices are confirmed; each bulk-import batch of ten needs explicit
  approval (D28).
- Tracker operations are intents only (read card, create card, set status, set rank, link, comment,
  attach, query by tag); the machine-local onboarding document (T5) maps each to concrete commands
  and fields.
- Existing local candidate on the parent project (`.agent/skills/sanad-project-manager/SKILL.md`) is
  existing integration / local onboarding only: do not copy it, and do not load it as a competing
  SOP. T5 reconciles the legacy local path.
- The Planner badge uses the one badge contract shared with T4; the Planner applies it to every
  agent tracker comment it writes, never to a sub-agent comment.
- Out of scope: tracker setup (T3), watcher (T4), onboarding document (T5), coordinator skill (T8),
  repository issue triage (`sanad-contribution-triage`), a new connector or question tool,
  decomposition/backlog-sweep features.

## Study evidence (D34)

Accepted from the study in the batch out-dir; no repeated broad search.

| Source | Licence | Use |
|---|---|---|
| Community `triage` skill (github.com/mattpocock/skills, `skills/engineering/triage/SKILL.md`) | MIT (LICENSE verified) | Flow pattern only, rewritten: recommend-then-wait before writing, flag unusual transitions and ask. Its label names, disclaimer placement, and knowledge base are ignored. |
| `doc-coauthoring` skill (`refrence_projects/anthropic-skills/skills/doc-coauthoring/SKILL.md`) | Apache-2.0 | Dialogue pattern only, rewritten: gather context first, refine one section at a time, confirm before writing. Reader-testing stage and paste mechanics ignored. |
| `Product-Manager-Skills` (github.com/deanpeters/Product-Manager-Skills) | CC BY-NC-SA 4.0 | Rejected: non-commercial and share-alike terms are incompatible with this repository's MIT distribution. No text copied or adapted. |
| `.agent/skills/sanad-project-manager/SKILL.md` (parent project) | local existing integration | Existing integration / local onboarding only; not copied and never loaded as a competing SOP. T5 reconciles the legacy path. |

Everything else is Plan-derived and written from scratch in original wording: the card and decision
templates, the status writes, the badge contract, the tracker-neutral operation vocabulary, and the
bulk-import steps. No protectable text is adapted from any source whose file-level licence and NOTICE
were not verified; no CC BY-NC-SA text, unverified source text, whole-skill copy, or external skill
manifest entry is used.

## Gates

### G0 — Study/reuse sign-off (15m)
- [x] Accept the study evidence already gathered in the batch out-dir; no repeated broad search.
- [x] Record in this task file only the sources actually used, their licence, and why the rest is Plan-derived (D34), marking the local candidate above as existing integration only.
- [x] For any source whose protectable text is adapted (not just ideas), verify the exact source file licence and NOTICE first and carry the applicable notice, attribution, and change notice in original wording; otherwise use ideas only. No CC BY-NC-SA text, unverified source text, whole-skill copy, or external skill manifest entry. (The Planner's own repository-owned manifest entry is added under locked O2 in G3.)

### G1 — Role boundary, owner dialogue, immediate-decision case (20m)
- [x] Create `.agents/skills/sanad-planner/SKILL.md`: frontmatter `name: Sanad Planner`, description naming owner dialogue, cards, decisions, rank, and when to load it; state the role boundary (Planner shapes and writes cards/decisions/rank; never executes a task).
- [x] Add the dialogue procedure: gather context → clarify → recommend → confirm unresolved owner choices. Do not re-ask for an already-given decision and do not require approval for D4 rank judgment.
- [x] State the language rule: the owner preference supplies the language for card titles and summaries, decisions, and options; agent-facing detail stays English; no fixed owner-facing language or pretranslated option; the "other answer" option is a meaning rendered in the owner's language, not an English UI literal.
  - Review finding 6 (SHOULD-FIX) reopened this item: the title is owner-facing text (D8) and now takes the owner's language alongside the summary, decisions, and options.
- [x] State the comment rule: apply the single shared badge contract owned in `sanad-orchestrator` §3 (one final line `Role — TAG`, case-insensitive match, nothing after it) to every agent tracker comment the Planner writes, never to a sub-agent comment; keep only the Planner tag source (four uppercase machine chars from the local tag registry + hyphen + four uppercase role chars, e.g. `MSTD-PLNR`).
  - Review finding 4 (SHOULD-FIX) reopened this item: the full badge grammar, matching, and watcher behavior now has one owner (`sanad-orchestrator` §3); the Planner references it and keeps only the tag source.
- [x] Add a short paper case in the task file: a decision given in chat is recorded immediately on its canonical linked Decision card with no extra approval.

#### Paper case — decision given in chat
The owner says in chat that the existing local gateway is used and no new connector is added. The
Planner records the decision at once on its canonical linked Decision card: chosen option marked,
options list kept, rank updated for the workflow waiting on it. No extra approval is asked (D27).
While the Decision card was the blocker, the waiting card carried status `Decision`; once the
decision is recorded the waiting card returns to its prior status. The Planner does not start the
work — the Coordinator picks the card when its start condition holds.

### G2 — Card/decision templates and batch-import cases (25m)
- [x] Compact card template (D8): focused title of five to seven words and one-to-three-line summary in the owner's language, details agents need, impact (design, user experience, performance, security, developer and agent experience), roles involved (extendable), Owner Review flag, links (issue URL, task file, branch, pull request), UI screenshot rule before `Owner Review`.
  - Review finding 6 (SHOULD-FIX) reopened this item: the card template now states the owner's language for the title as well as the summary.
- [x] Compact decision template (D9): title, what it affects and what waits on it, options with the recommended one first, last option "other answer"; decisions ranked by how much of the workflow waits on them.
- [x] Links and numbering: decision is its own card of type Decision linked to its card, never nested; plan = parent card with non-nested subtasks; dependencies use the waiting-on/blocking relation (D10); an issue-backed task number is the issue number, otherwise the tracker's custom task id, with no concrete ids in repository text (D11).
- [x] Content split and reciprocal links (D12): card holds summary, decisions, status; task file holds gates and detail; each links to the other; refer to the existing task-file contract instead of repeating its merge fields.
- [x] Status writes (only what the Planner owns): new cards land in `Backlog`; the Planner schedules by setting `To Do` and rank; a card waiting on an owner decision carries status `Decision` while its linked Decision card is the blocker. Leave execution and closure rules to T8.
  - Owner correction (2026-12-20) reopened this item: Decision cards are not Planner-only; the skill states that the Coordinator may create and link a Decision card for an execution wait using the same template and linkage contract, and sets the waiting card to `Decision` there.
- [x] Bulk-import steps (D28) with two paper cases in the task file: unapproved batch creates or moves nothing; approved batch creates or moves exactly the ten shown as title plus short summary, ranked by priority, with a fresh confirmation before the next batch.

#### Paper case — bulk import
The Planner shows ten candidates as title plus short summary, ranked by priority. The owner has not
approved that batch, so nothing is created or moved. After explicit approval the Planner creates or
moves exactly those ten items as shown; the eleventh candidate waits for a fresh confirmation and
approval of the next batch never carries over to this one.

### G3 — Independent review, bundled regeneration and delivery (30m)
- [x] Independent reviewer checks the skill against D1, D3, D4, D8–D12, D27, D28, D33 and the paper cases.
- [x] Check frontmatter, internal links, and that no changed repository file names a tracker product, identifier, endpoint, or concrete command (D1), including generated content, or fixes an owner-facing language/pretranslated option (D33).
- [x] Create `.agents/skills/sanad-planner/LICENSE` (MIT), matching `.agents/skills/sanad-orchestrator/LICENSE`.
- [x] Add to `agent/bundled_skills.json` the entry `{ "id": "sanad-planner", "source": ".agents/skills/sanad-planner", "upstream": "https://github.com/EastStarAI/sanad-agent", "upstream_revision": "main", "license": "MIT", "license_file": "LICENSE" }`, matching the `sanad-orchestrator` entry shape.
- [x] From `agent/`, run `fvm dart run tool/generate_bundled_skills.dart` and commit `agent/lib/capabilities/skills/generated_bundled_skills.dart` in the same delivered change; run `test/tool/generate_bundled_skills_test.dart` (through the shared runner when available) and bounded `fvm dart analyze`.
- [x] Verify the generated diff matches the skill source, `sanad-planner` is the only new manifest id, and the D1 scan includes generated content.
- [x] Update the bundled-skill inventory expectations in `agent/test/capabilities/skills/bundled_skill_manager_test.dart` and `docs/qa_maintenance/bundled_product_skills_qa.md:19` to include `sanad-planner`; run that test; update `docs/llms.txt`, and update another owning doc only where a statement actually became stale.
- [x] Commit the skill and this task file; move the task file to `docs/plans/tasks/done/142-t7-planner-skill.md`.

## Acceptance Criteria

- [x] Given the skill and the onboarding document, when an agent reads the skill, then it can create a D8 card, a linked D9 Decision card, set rank, and link the task file without further instruction and without tracker-specific commands in repository text.
- [x] Given an owner preference for a language, when the Planner writes a card title, summary, decision, or option, then that text renders in the owner's language and agent-facing detail stays English; no fixed owner-facing language or pretranslated option exists in the skill.
- [x] Given a chat decision, when the owner gives it, then it is recorded immediately on the canonical linked Decision card with no re-approval; given a D4 rank judgment, when the Planner schedules, then it sets rank without approval.
- [x] Given an unapproved import batch, then nothing is created or moved; given an approved batch, then exactly the ten items shown (title, short summary, priority rank) are created or moved and the next batch is confirmed fresh.
- [x] Given a decision wait, when ranked in the decision view, then the decisions blocking the most workflow appear first, and the "other answer" option is last and rendered in the owner's language.
- [x] Given any changed repository file, when scanned for tracker product names, identifiers, endpoints, or commands, then none is found.
- [x] Given the Planner is bundled, when the generator and its test run, then generated data matches the skill source, `sanad-planner` appears once in `agent/bundled_skills.json`, and bounded `fvm dart analyze` passes.

## Definition of Done

- [x] `.agents/skills/sanad-planner/` contains `SKILL.md` (role/dialogue, compact templates, links/numbering, status limits, bulk-import steps) and `LICENSE` (MIT).
- [x] Paper cases (immediate chat decision, approved/unapproved batch) recorded in the task file.
- [x] D1 scan clean (including generated content); D33 check clean; generator test and bounded `fvm dart analyze` pass; generated bundle committed with the skill edit.
- [x] Task file moved to `docs/plans/tasks/done/`; `docs/llms.txt` updated; commits use the repository identity with no attribution lines.

## Verification Evidence

- Decision review against D1 (intents only, no product/identifier/endpoint/command), D3/D4 (Planner shapes and sets rank; no execution/closure writes), D6 (badge contract with `Role — TAG`, uppercase four-plus-four tag, case-insensitive, nothing after), D8–D12 (templates, links, numbering, content split), D27 (immediate chat decision), D28 (batches of ten with fresh approval), D33 (owner language from machine-local preferences, no fixed language): skill body matches each statement.
- D1 scan over `.agents/skills/sanad-planner/`, this task file, and the regenerated `agent/lib/capabilities/skills/generated_bundled_skills.dart`: no tracker product name, identifier, endpoint, or concrete command found.
- `cd agent && fvm dart run tool/generate_bundled_skills.dart` — `Generated lib/capabilities/skills/generated_bundled_skills.dart: 8 skills, 63 files.`
- `cd agent && TMPDIR=/Volumes/Storage/development/.tmp-tests fvm dart test test/tool/generate_bundled_skills_test.dart test/capabilities/skills/bundled_skill_manager_test.dart` — 23 tests passed.
- `cd agent && fvm dart analyze` — no issues found.
- Review r2 fixes: badge reference points to the single contract owner (`sanad-orchestrator` §3) with the Planner tag source kept; Decision cards are not Planner-only (owner correction 2026-12-20); card title and summary both use the owner's language; merged latest `plan/142-agentic-workflow` and regenerated; 23 tests passed, analyzer clean.

Out of scope follow-ups: T5 reconciles the legacy local path; T4 aligns badge filtering; T18 runs the live cycle.
