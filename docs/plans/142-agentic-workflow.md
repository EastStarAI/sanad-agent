---
title: "Plan 142 — Agentic Workflow"
description: "One role-based workflow driven by an external task tracker: a planner shapes work with the owner, a coordinator picks ready cards and runs study, build, review and verification, CI stays light except for releases and platform changes, tests share one runner, and every agent applies a least-effort rule."
status: active
current_gate: G0
remaining_estimate: 100%
supersedes: "Task 142 (Round C skills consolidation draft) and the Round C portable-coordination draft"
---

# Plan 142 — Agentic Workflow

## Goal

Any coordinator on any of the owner's machines can take work from one shared tracker, run it
through study, build, review and verification with sub-agents, and land it without wasting
machine or hosted-CI resources. The repository holds the generic rules and tools; the tracker
holds cards, decisions and status; each machine holds only its own disposable state.

## Locked decisions

### Tracker and roles
- **D1 — Tracker.** Work is tracked on an external task tracker. The repository never names the
  tracker product, its identifiers or its endpoints; skills say "the tracker" and point to a
  machine-local onboarding document that the tracker itself hosts. Replacing the tracker later
  must not require rewriting skills.
- **D2 — Board statuses.** Eight statuses: `Backlog` (every new card lands here; tags tell the
  rest, for example `deferred` for studied-and-postponed, `needs-study`, `bug`), `To Do`,
  `In Progress`, `Decision` (Decision cards only, D58), `Blocked` (waits on the owner, with a
  reference to its Decision card, or anything else; reason recorded), `Agentic Review`
  (independent reviewer agent, then coordinator verification),
  `Owner Review` (closed only by the owner, with the owner's permission, or under a prior
  delegation), `Closed`. A bug is a card type or tag, never a status.
- **D3 — Two coordination roles.** The **Planner** talks with the owner, shapes the change, and
  creates the card and its decisions. The **Coordinator** picks cards carrying its own tag whose
  start conditions hold (`To Do`, or a `bug` card), and runs the work. Several coordinators may
  exist on several machines; for now one coordinator runs per machine.
- **D4 — Pull order.** The coordinator takes its cards from `To Do` by priority first, then by a
  rank inside the column. The Planner sets the rank when it schedules the card (on the owner's
  request or its own judgement); the owner may change it at any time and the owner's change wins;
  the coordinator only reads it. Changing the card's status to `In Progress` is the first
  execution step.
- **D5 — Coordinator tag.** Two four-character parts, machine then coordinator, uppercase
  (for example `MSTD-CRD1`). The owner assigns it at start; the tag registry is readable by the
  Planner. Watchers compare tags case-insensitively.
- **D6 — Comment authorship.** Only the Planner and the Coordinator write tracker comments, and
  they end every comment with a last-line badge carrying their role and tag. The watcher wakes on
  comments without a badge (the owner's) and skips badged ones.
- **D7 — Watching.** A push watcher (tracker webhook → raw inbox → local filter) wakes the
  coordinator. Nothing polls the tracker in a loop; on start the coordinator reads current state
  once to catch up.

### Cards and decisions
- **D8 — Card content.** A focused title of five to seven words and a one-to-three-line summary
  for fast human reading in the owner's language; then the details agents need; the impact
  (design, user experience, performance, security, developer and agent experience); the roles
  involved (extendable during the work); an `Owner Review` flag; links to the issue (as a URL),
  task file, branch and pull request. Changes that affect the UI attach a screenshot before
  `Owner Review`. The language choice is an owner preference, never a repository rule.
- **D9 — Decision content.** A decision is its own card of type Decision, linked to the card it
  belongs to. It holds a title, a short line on what it affects and what waits on it, the options
  with the recommended one first, and a last option "other answer" for a new option or a
  question that reframes the decision. Decisions are ranked by how much of the workflow waits on
  them; the owner's decision view shows the most blocking first. The Planner creates decision
  cards while shaping work; the Coordinator creates them too when execution meets a choice that
  needs the owner, and moves the waiting card to `Blocked` (D58).
- **D9 Coordinator scope replaced (owner, 2026-12-29):** a Coordinator Decision card is only for the product or its
  user experience, production, the owner's devices and accounts, money, or deletion; every other
  decision the Coordinator takes alone and records as a comment on the card (`sanad-orchestrator` §2).
- **D10 — Plans on the tracker.** A plan is a parent card and its tasks are subtasks; subtasks
  never nest. Decisions link by relationship, not nesting. Dependencies use the tracker's
  waiting-on / blocking relation.
- **D11 — Numbering.** An issue number is the task number where an issue exists; otherwise the
  tracker's custom task id. Issues stay in use; a task may start from an issue.
- **D12 — Card versus task file.** The card holds the summary, decisions and status; the task file
  holds gates and detail. No content is duplicated; each links to the other.

### Branches, verification and CI
- **D13 — Task-file merge target.** Task-file frontmatter states `base_branch`, `merge_into`
  (usually `main`, a plan branch for plan tasks) and optional `sync_to` (a plan branch that pulls
  the change after it lands on `main`, for a task found inside a plan but owned by `main`).
- **D14 — Hosted CI.** Pull requests run a light check (analyzer plus tests of the affected
  packages, Linux only, short timeouts, path filters, cancel-in-progress). The full build and test
  matrix runs for platform-path changes detected automatically (native platform folders,
  dependency manifests and lockfiles, build and signing configuration, workflows, install
  and upgrade scripts), and when a card flags "needs testing on <OS>". Release tags run the
  separate release workflow. At most one scheduled full run per day. No schedule faster
  than hourly.
- **D15 — CI following.** Only the agent landing the change follows CI, with one bounded watch
  command at an interval of at least 30 seconds. No shell loops around hosting-CLI calls; writers
  and reviewers never poll CI.
- **D16 — Backup remote.** Every merge on any branch is also pushed to the backup remote.
- **D17 — Release notes** keep coming from merged pull requests, not from the tracker.

### Tests and resources
- **D18 — Shared test runner.** Agents run every test through one runner command. With its queue
  switched off it runs the test at once; with the queue on it serializes runs to the machine's
  limit. The switch is machine-local. The trial runs with the queue on and judges it by use
  (owner, 2026-12-20); admission by the resources currently free replaces the fixed limit (T22).
- **D19 — One supervisor per machine.** The supervisor refuses to start a second instance. A
  machine-wide seat ceiling through one shared supervisor is deferred.

### Least effort and references
- **D20 — Least effort.** Every role (study, critic, writer, reviewer, tester) loads an external
  least-effort skill pinned to a version and installed from a manifest, never copied into the
  repository. Order of choice: is it needed at all → existing code → standard library → an
  installed dependency → the minimum new code. Validation, security, data safety and
  accessibility are never cut.
- **D21 — Existing path first.** Before building any path (asking the user, notifications,
  storage, and similar), search for one that already serves the purpose and extend it. A new
  competing path needs a written reason in the task file; the critic and reviewer check it.
- **D22 — Size estimate.** A task file records an estimate of lines and time as a signal, never a
  cap. The writer continues past it and reports a large deviation; the reviewer looks for
  over-building.
- **D23 — Reference projects.** A short owner-curated tracked list of three to five reference
  projects is the first source. A reference clone is refreshed when older than a week, without
  branches; evidence may cite the commit, but work is never pinned to it. Cloning a project
  outside the list needs the coordinator's approval.

### Skills and local state
- **D24 — Tester skill.** The client tester skill becomes one general tester skill with a short
  router and references per surface: Client UI, Agent and CLI, mobile, simulators.
- **D25 — Companion repository.** The role-isolated companion repository links every public
  skill by symlink and holds no competing copy.
- **D26 — Machine-local coordinator files** are human-readable Markdown with fixed headings and
  tables (machine, owner preferences, decision log); tool-written caches stay JSON. They live
  outside every repository and hold no secret values.

### Coordination rules that land in skills
- **D27 — Chat decisions.** A decision the owner gives outside the tracker is recorded on its
  card by the Planner at once; the card is canonical. (T7)
- **D28 — Bulk import.** Moving existing work into the tracker (old issues, local work items) is
  shown to the owner as title plus short summary, ranked by priority, in batches of ten, and
  moved only after approval. (T7)
- **D29 — Coordinator boundary.** The coordinator never does task work itself; every task,
  including tracker setup, goes to a sub-agent. With several coordinators, each names, uses and
  cleans only resources carrying its own tag. (T8)
- **D30 — Hosting safety.** Accounts on hosting services are protected: no wasted runs or API
  calls, locally or in the cloud. Safe envelope for a public repository: light PR checks of about
  ten minutes, about 25 runs on a busy day, at most 4 concurrent jobs and 2 macOS jobs, macOS
  minutes kept to release work. No polling loops against any hosting or tracker API; trackers
  are read through their push watcher, and backups never refetch everything. (T1, T8)
- **D31 — Delegation names.** Delegation run folders are named `<role>-<short branch slug>`,
  with `-r2`, `-r3` on repeats. (T8)
- **D32 — Attachments.** When tracker storage runs short, old attachments on closed cards are
  removed first. (T8)
- **D33 — Owner language.** Card summaries, decisions and options use the owner's language as
  recorded in the owner's machine-local preferences; agent-facing detail stays in English.
  Skills never hard-code a language. (T7)

- **D34 — Similar skills first.** Before writing or rewriting a skill, the task's first gate
  searches for similar published skills (skill registries, popular skill repositories, the local
  reference clones) and the existing skills of this repository, then adopts or adapts the best
  material; anything written from scratch states why in the task file. External skills that are
  adopted whole are installed from the manifest (D20), never copied. (T7, T8, T10, T11)

- **D35 — Every skill names its roles.** Every skill in the repository, existing or new, records
  which roles load it (study, critic, writer, reviewer, tester, planner, coordinator, and so on),
  agreed with the owner. A skill that no role loads is removed, never kept unused. The roles table
  lists every skill of each role and matches that record; the briefs take their list from the
  table (D59). (T10, T20)

### Tracker access and events (owner, 2026-12-20)
- **D36 — Tracker CLI.** Agents reach the tracker through a command-line tool generated from the
  tracker's API with the CLI-Anything skill, not through hand-written API calls; the tracker's own
  agent protocol stays a fallback. The tool and its task file are machine-local. (T25)
- **D37 — Owner notifications.** The owner's phone notifications come from an installable web app
  that reads the same event inbox as the watchers; it is machine-local and improved later. One
  public inbox endpoint only; changing it must keep that app receiving events. (T4)
- **D38 — Event source and event content.** The tracker watcher is a standalone tool the Planner
  can run alone. The supervisor holds no tracker code: its watch command gains one generic option
  that reads one-line events from a configured external command or path and shows them in the same
  stream as sub-agent events, and keeps working when that source fails. Every event carries what
  happened, so the reader rarely needs a fetch:
  - new card: number, title, type, status, tag, roles, size, rank, parent and the description,
    cut at a fixed length with a visible cut mark;
  - owner comment: number, title and the comment text;
  - status or field change: number, title, old value → new value;
  - description edit: only the changed lines; attachment: file name and size.
  All changes to one card inside the tracker's aggregation window form one line; badged comments
  and cards without the reader's tag are dropped; a catch-up after waking is one summary line per
  changed card. (T4, T23)
- **D39 — Work-state mode is optional.** The coordinator's single machine-local checklist starts
  with a mode line: `local` or `tracker`. In `local` mode the checklist keeps active tasks, queue,
  owner waits and work decisions, and the local work-items folder holds task detail, exactly as
  today. In `tracker` mode those sections and that folder are not kept: the card is canonical
  (D27), and the checklist holds only this machine's runtime facts, the owner's standing
  permissions and the configuration tables. No skill forces a tracker. The owner's two commands
  stay the same in both modes: update the checklist before compaction; read the coordinator skill
  and the checklist after it. (T14, T26)
- **D40 — One-command checklist in tracker mode.** In `tracker` mode one command returns the
  checklist with the live work state already filled in, so recovery after compaction is one call.
  It makes one filtered tracker request with a short timeout (about five seconds); on any failure
  (offline, service down, refused key) it still returns the checklist with a wrapped error block
  and the last good snapshot marked stale with its age, and no new dispatch happens until a
  refresh succeeds or the owner approves continuing: the coordinator asks the owner whether to
  continue on its current list and running tasks or to wait for the tracker, and the owner
  decides. Work state is grouped by status, one short line per card, at most 15 cards per status
  (configurable in the mode line), and an overflow line gives the count plus the exact filter
  command; Backlog, Closed and deferred cards are counts only; the whole checklist stays within
  its size cap. It returns the inbox cursor so the watcher continues without duplicates. The code
  lives in the tracker CLI, not in a skill. (T26)
- **D41 — Real checklist template.** The coordinator skill ships an on-demand reference file with
  the real checklist this project uses (mode line, roles, agents, providers, environments, owner
  preferences, machine facts, both mode variants of the work sections), with symbolic paths and
  identifiers (`~`, `<repo>`, `<delegate-root>`, `<provider-id>`) and no user name, email, host,
  address or device identifier. Each table is marked as the Sanad example to adapt with the user
  (for example the number of environments by the machine's cores and memory, the providers the
  user has). The governance check rejects a real path, identifier or email in it. (T27)
- **D42 — Both roles follow the mode.** The Planner and the Coordinator read the same mode line.
  Every tracker intent has a local-mode equivalent in both skills: create card → a file in the
  local work-items folder; Decision card → an entry under the owner's waits; rank → queue order;
  status → a field on the task line; badges and tags are not needed locally. Local mode serves one
  machine only. Switching local → tracker uses the bulk-import method (D28); tracker → local uses
  the tracker backup. In local mode nothing watches a tracker: the coordinator wakes on the owner's
  messages and supervisor events, and the external event source (D38) stays off. (T28)

### Estimation and timing (owner, 2026-12-21)
- **D43 — Per-role timing (owner update 2026-12-22: at the end of the card's description, never a
  comment).** When a task lands, the coordinator records a timing table in its task file (and, in
  tracker mode, the same Markdown table at the end of the card's description, with headings in the
  owner's language and the rest of the description unchanged): for each role (study, critic, writer, each review
  round, test queue) the model, active minutes, waiting minutes and the wait reason from a fixed
  list (provider limit or slowness, seat wait, test-queue wait, owner decision, resources or
  environment, rework round) with an optional short note; then estimate versus actual for time,
  lines and weight, and the number of review rounds. The values come from the supervisor's run
  records and the test queue's job records, never typed by the executors. The purpose is
  estimation: after enough tasks, size, weight and duration are predicted from the task
  description alone. (T29)
- **D44 — Weight and estimate.** Every task carries a size class (`S`, `M`, `L`) and a numeric
  weight on the scale 1, 2, 3, 5, 8, 13 (relative effort, complexity, uncertainty and risk; risk
  areas such as concurrency, security, install and data loss weigh more). Before work starts the
  Planner sets size, weight and expected time with a short rationale: why this size, by which
  criteria (areas and files touched, unknowns, risk areas, roles needed, tests). The first
  estimate is frozen; a later re-estimate is a separate field with its reason. Three or four
  finished anchor tasks (for example weight 1, 3 and 8), each with its rationale, are the fixed
  comparison for every new estimate. A weight of 8 or more splits the task or makes it a plan.
  Weight is not priority or rank. A periodic calibration report gives, per weight, the median
  actual time per role and its spread, and the areas that are repeatedly under- or
  over-estimated. Tracker fields: `Size` (list) and `Points` (number). (T29)

### Final cross-role audit (owner, 2026-12-21)
- **D45 — Cross-role skills audit after the skill changes.** When every skill-changing task of this
  plan has landed, a read-only study reviews the skills of every role together (Planner,
  Coordinator, Study, Critic, Writer, Reviewer, Tester, Ops and the delegation skills) against
  this plan and finds: gaps and missing information (as found in the Planner during D42);
  contradictions between roles, above all between the Planner and the Coordinator; responsibility
  losses (a step no role owns, a handoff with no receiver, or two roles owning the same step);
  stale, duplicated or competing rules; and mode differences (local versus tracker) one role
  covers and another misses. Findings are split into coordinator-closable and owner-only; the
  fixes go to a writer and an independent reviewer. It runs before the end-to-end trial. The study
  also covers (owner, 2026-12-21): a paper walk-through of one card through every role, with each
  handoff's input, output, location and reader named; failure paths (provider limit, agent crash,
  repeated review rejection, red test queue, tracker outage, compaction mid-task), each with an
  owner and a recovery step; stop and escalation rules (when an agent stops and asks, who answers,
  what happens without an answer); permissions in the skills matching the roles table, with no
  role able to do a forbidden action; one source per fact and one vocabulary for statuses, roles
  and tags; the reading load per role at start and after compaction; every owner touchpoint
  visible in one place; several machines and coordinators (tag ownership, shared worktrees, test
  queue and environments); portability to another project from the skills and the template alone;
  and measurability (each role produces what D43 needs and has a clear done definition). (T30)
- **D46 — Coordinator status form.** Between phases and on every event the coordinator reports
  in one fixed form: sections Running, Done since the last report, Next, Changed from what was
  agreed (only when something changed), and Decisions needed; each item is one line with a short
  title of four to five words in the owner's language plus the task code, with no detail unless
  the owner asks or something changed; when nothing is needed from the owner the report says so
  in one fixed last line (in the owner's language, for example "Nothing needed from you now"), used
  only when no decision is needed, so that its absence tells the owner to read the report
  carefully. The form, including that closing line, is generic in the coordinator skill; only the
  owner's language and wording preferences stay in the machine-local checklist. (T31)

### Labels and fields across the issue host and the tracker (owner, 2026-12-21)
- **D47 — Shared concepts, separate vocabularies.** Issue labels stay the public, governance-checked
  contributor vocabulary; tracker tags and fields stay the private agent workflow. Where a concept
  exists on both sides it uses the same values so an issue becomes a card (and a card becomes a
  public issue) without loss; agent-internal tags never appear on the issue host, and community or
  review labels never enter the board. The tracker gains two list fields with exactly the issue
  label values: `Component` (single) and `Platform` (multi). Mapping, used by the bulk import
  (D28), the migration (T16 triage, T17 upload) and the issue writer:

  | Issue label | Tracker |
  |---|---|
  | `type/bug` | card type `Bug` |
  | `type/feature`, `type/docs`, `type/refactor`, `type/test`, `type/maintenance` | card type `Task` |
  | `type/security`, `type/performance` | card type `Task` + `Impact` security / performance |
  | `comp/agent`, `comp/client`, `comp/protocol`, `comp/providers`, `comp/tools`, `comp/install-update`, `comp/ci-release`, `comp/docs` | `Component` field, same value |
  | `platform/windows`, `platform/macos`, `platform/linux`, `platform/android`, `platform/ios`, `platform/web` | `Platform` field, same values |
  | `P0-critical`, `P1-high`, `P2-medium`, `P3-low` | priority Immediate, High, Normal, Low |
  | `size/small`, `size/medium`, `size/large` | `Size` S, M, L |
  | `needs-decision` | status `Blocked` with a linked Decision card (D58) |
  | `blocked` | status `Blocked` with the reason |
  | `needs-triage`, `needs-repro` | status `Backlog` + tag `needs-study` |
  | `good-first-issue`, `help-wanted`, `ready-for-contributor`, `maintainer-reviewed`, `security-reviewed`, `release-reviewed` | issue host only |
  | `duplicate`, `invalid`, `wontfix`, `not-planned` | issue host only; not imported (closed issues are dropped by T16) |
  | — | tracker only: coordinator and Planner tags, `deferred`, `needs-study`, `Rank`, `Points`, `Roles`, `Impact`, `Owner Review` |

  A change to either vocabulary updates this table in the same change. (T32)

### Tracker requirements (owner, 2026-12-21)
- **D48 — Tracker capability reference.** The coordinator skill ships an on-demand reference file
  that lists what a tracker must or should offer for this workflow, without naming a product
  (D1). Each capability names the decision it serves and the fallback when it is missing, and the
  file ends with a short yes/no checklist the coordinator walks through with the user when a
  tracker is chosen. Required: an API with per-user keys of limited scope (the CLI is built on it,
  D36); signed outgoing webhooks for card created or updated, comment and attachment (D7, D38);
  custom statuses with free transitions (D2); a Decision card type (D9); custom fields of type
  number, single list, multi list and boolean (D4, D8, D44, D47); tags compared case-insensitively
  (D5); subtasks and a blocking relation (D10); comments carrying their author (D6); attachments
  (D8, D32); saved filtered queries (D9, D40); import, export and backup (D28, T6). Preferred: a
  readable and writable manual order (fallback: the `Rank` field, D4); a board view; phone
  notifications (D37); right-to-left display in the owner's language; custom task numbers (D11);
  event aggregation in a time window (D38); self-hosting or data ownership. Missing webhooks fall
  back to local mode or a single catch-up read on wake (D7, D42). The mapping of each capability
  to the tracker actually used stays in the machine-local onboarding document (T5). (T33)

### Event priority (owner, 2026-12-21)
- **D49 — Local work first, with exceptions that touch running work.** When the supervisor merges
  local agent events with tracker events (T23), it orders them in three levels. Level 1, at once:
  local agent events that need action (completed, failed, stopped with a question) and tracker
  events that touch running work (the owner's answer to a Decision a task waits on, the owner's
  comment on an `In Progress` card, the owner moving an active card to `Blocked` or stopping it).
  Level 2: the other local agent events (progress, notes). Level 3, batched: new tracker work (new
  cards, rank changes), handled when a seat is free or local events are quiet, and never held
  longer than 10 minutes. The watcher only reports the event kind and card number (T4); matching
  a card against running work is the coordinator's, and the ordering is implemented in the
  supervisor (deterministic code), not in the watcher. (T23)

### Workflow gaps found in operation (owner, 2026-12-21)
- **D50 — A gap found in practice is fixed in the workflow, not only remembered.** When the
  coordinator learns a lesson or receives a correction that reveals a workflow gap, the fix goes
  into the owning skill (or a plan task), never only into the coordinator's memory or checklist.
  Gaps found on 12-21 (T34): (a) a session blocked by a provider usage limit resumes in the same
  session with the role's fallback route passed explicitly and a one-word continue brief; the
  supervisor's route-changing retry must not cancel the daemon's recovery (today it fails the
  turn); (b) every brief's first line is `TASK <id> — <role> — <short name>` so session titles
  differ; (c) status reports name deterministic tools by what they are and keep "agent" for AI
  sessions; (d) a task spec derived from another task's spec resets every task-specific path
  (workspace, execution root, out-dir), and the supervisor rejects a spec whose paths point at
  another task's folder; (e) reuse of derived data (a code graph, a cache, a copy) only from the
  exact current source, otherwise rebuild — never a nearest or approximate fallback (developer
  skill); (f) when the owner's language is written right to left, every line of a report begins
  with a word in that language so the line keeps its direction (status form). T30 also compares the coordinator's memory notes with the skills and
  moves any workflow rule found only in memory into its owning skill. (T34, T30)

### Audit decisions (owner, 2026-12-22)
- **D51 — Review independence comes from sessions, not models.** Any role may run on the same
  model as another; a different reviewer model is only a preference. Independence comes from a
  separate session with fresh context, following the new-session versus same-session rules. A role
  skill never names which model another role uses. (T30 fixes)
- **D52 — The coordinator tag names the coordinator.** It identifies the coordinator first and the
  machine second; every coordinator always applies its own tag, on a local or a remote machine and
  in both modes. (T30 fixes)
- **D53 — Study write scope lives in the roles table.** The Study role writes no tracked file,
  commit or pull request, and may write the ignored evidence store and the tools root; the roles
  table records this. (T30 fixes)
- Agreed with the audit's proposals: owner touchpoints queue (Decision cards in tracker mode, the
  checklist's waiting section in local mode, the status form mirrors them); role list (Ops is the
  existing Ops row; browser and issue writer stay roles; "user-facing" is not a role); timing rows
  for every role that takes a seat, others stated out of scope.
- **D54 — The user's local decisions come first.** Rules in the coordinator skill that can
  legitimately differ between users (for example the plan merge method) are written as defaults or
  proposals; the machine-local checklist's decisions and user section override them, and the skill
  says so once. Safety and data-protection rules are never overridden. The standard resume command
  already reads the checklist in full, so it needs no change. (T30 fixes)
- **D55 — Skills are short and role-focused.** A skill tells its role what it needs and how to use
  its tools; it never explains how a tool works inside. Details move to reference files inside the
  skill or to project documents it points to, read only when needed. First targets:
  `delegate-task-supervisor` (48 KB) and `sanad-delegate` (27 KB), each to about 10–15 KB in its
  main file. (T35)
- **D56 — Reviewer repair by weight.** The owner decision of 2026-12-24 supersedes the original
  optional repair rule; see [Task 780 (card 446)](tasks/done/780-review-weight.md) for the decision
  and the owning `sanad-pull-request-review` skill for the procedure.
- **D57 — Split tasks that share a contract test it jointly.** When one piece of work is split
  into tasks that share an interface (a wire protocol, a file format, an API), the task files name
  one contract owner, and a joint contract test runs one side against the real other side before
  either task is accepted. Found at go-live of T4 (watcher versus inbox, 2026-12-22). Lands with the
  T30 fixes, or with T35 if T30 has already merged. (T30 fixes / T35)
- **T4d verification (owner, 2026-12-22):** the owner's phone app check before and after each live
  change is done by creating one test card and asking the owner whether its notification arrived.
- **D58 — The decision column holds decisions only.** A task that waits on the owner goes to `Blocked`, not
  `Decision`, so the owner sees one card per open question (owner, 2026-12-22: two cards for one decision were
  confusing). The Decision card's title is the question; its first line is a clickable reference to the task card and
  the tracker relation is set, so the owner reaches the task from the decision and back.
- **D59 — The roles table carries the skills.** Skills are the main part of a role, so the
  coordinator's roles table lists every skill each role loads. It replaces the earlier rule that
  forbade a skill list in the table and the briefs. The manifests stay the matching record, and a
  difference is fixed before dispatch. The coordinator proposes the tables (roles, skills, agents,
  providers, environments) from the Sanad reference in the template and agrees them with the user at
  first setup, in both modes. (owner, 2026-12-22)

## Tasks

Every task is done by sub-agents; the coordinator only dispatches, verifies and lands. Roles
are chosen per task, not by default: a small task is one agent that also runs its own
verification; study, critic and independent review are added only where the risk asks for them.
Each repository task has its own task file (gates of 15–30 minutes); a single-agent task writes
its short task file as its first step. Machine-local tasks change no repository file.

| # | Task | Where | Roles | Depends on |
|---|---|---|---|---|
| T1 | Lighten hosted CI: drop the half-hourly schedule, light PR check, full matrix for platform-path pushes and one daily run; tag releases run their own macOS suite | repository (`main`) | writer → reviewer | — |
| T2 | CI-following rule and tool: align the PR-checks watcher with D15 (interval, bounds) and point the skills to it | repository (`main`) | one agent | — |
| T3 | Board setup: statuses, card types, tags, decision view, fields; verify reading and setting the order | machine-local | one agent | — |
| T4 | Watcher: local Git repository, case-insensitive tags, badge skipping, inbox health check and catch-up, per-user read keys, event lines per D38, one inbox endpoint kept (D37) | machine-local | writer → reviewer (security) | T3 |
| T5 | Tracker mode only: onboarding document on the tracker with the zipped watcher (non-secret keys only) | machine-local | one agent | T4 |
| T6 | Tracker mode only: tracker backup built from the inbox event log plus a one-time export, local only, no repeated full fetches | machine-local | one agent | T4 |
| T7 | Planner role skill: dialogue, card and decision templates, creation on the tracker | repository (plan branch) | study of similar skills → writer → reviewer | T3 |
| T8 | Coordinator skill update: pull order, status cycle, badge, linked decisions, Owner Review, release card, hotfix path | repository (plan branch) | study of similar skills → writer → reviewer | T3 |
| T9 | Task-file template: merge-target keys, size estimate, OS-testing flag, UI screenshot | repository (plan branch) | one agent | — |
| T10 | Least effort: external-skill manifest entry, existing-path-first rule, reference-project list, drop commit pinning | repository (plan branch) | study of similar skills → writer | — |
| T11 | General tester skill | repository (plan branch) | study of similar skills → writer → reviewer | — |
| T12 | Shared test runner: one command, queue switch, then a one-day trial and report | repository (`main`) | study → writer → reviewer, then a one-day trial | — |
| T13 | Supervisor single-instance guard | repository (`main`) | one agent | — |
| T14 | Coordinator checklist per D39: one file with the mode line, fixed headings and tables (D26), condensed under its size cap; no split into several files | machine-local | one agent | T8 |
| T15 | Companion-repository skills study, symlink every public skill, remove competing copies | companion repository | study → writer | T7–T11 |
| T16 | Gather and triage earlier work (owner 12-21): the earlier repository issues were deleted, so recover them from the issue reports stored in the Sanad databases (this machine and the hosted server); add every deferred, parked or open item from the coordinator's checklist and its items folder, and every task worktree holding unfinished work; also review the coordinator's own records since the hosting suspension (logs, archives, the owner's messages) for agreed tasks and decisions that were never carried out or recorded. Drop every item confirmed implemented and merged (with its evidence). Write the remaining list to one review file in the owner's format — per item a short title in the owner's language followed by its number, with the focused description on the line below — so the owner reviews it all at once and then orders the upload (T17). Works in either mode | machine-local | study → one agent per source | — |
| T17 | Upload the items the owner approved in the T16 review file as tracker cards, on the owner's order, with label-to-field mapping through D47 and links back to their source | machine-local | one agent per batch | T16, T3, T25, T32 |
| T18 | End-to-end trial: one real card from `Backlog` to `Closed` through every role in tracker mode, plus a short local-mode run, with a report | all | coordinator + tester | T1–T15, T30 |
| T19 | Graphify refresh: update the code-graph tool and skill to the current release, install the skill from the manifest (D20), and fix the repository guidance so agents use the graph before they start, including from linked worktrees | repository (plan branch) | study → writer → reviewer | T10 |
| T20 | Skill roles audit: list every repository skill with its proposed roles, agree them with the owner, record them (D35), remove skills no role loads | repository (plan branch) | study → writer | T10 |
| T21 | Skill content review: check every kept development skill against this plan's workflow and current facts, search for better similar skills (D34), and re-evaluate merging the pull-request and repository skills into fewer skills | repository (plan branch) | study → writer → reviewer | T20 |
| T22 | Smart test runner: admit runs by the resources currently free (load, free memory, other runs) instead of a fixed limit; compare with the fixed-limit baseline day | repository | study → writer → reviewer | T12 |
| T23 | Supervisor external event source (D38): one generic watch option, no tracker code, survives a failing source; event priority levels per D49 | repository | writer → reviewer | T4 |
| T24 | Keep the main branch's code graph current: the test queue rebuilds it (code only) after each green landing; no routine document indexing | repository | one agent | T19 |
| T25 | Tracker CLI (D36): generated with the CLI-Anything skill, gates from a machine-local task file | machine-local | one agent | — |
| T27 | Real checklist template (D41) as a reference file of the coordinator skill, plus the governance scan | repository (plan branch) | writer → reviewer | T14 |
| T28 | Local-mode equivalents of every tracker intent (D42) in the Planner and Coordinator skills | repository (plan branch) | writer → reviewer | T7, T8 |
| T29 | Estimation and timing (D43, D44): a command that reads the supervisor run and test-queue job records of a task and prints the timing table; task-file template fields (size class, weight, expected time, rationale, re-estimate, timing table); the Planner's estimation step with the anchor tasks; the calibration report | repository (plan branch) | writer → reviewer | T9, T28 |
| T30 | Cross-role skills audit (D45; memory-vs-skills check per D50): read-only study of all role skills for gaps, contradictions (Planner versus Coordinator first), responsibility losses and stale or duplicated rules; then writer → reviewer for the fixes | repository (plan branch) | study → writer → reviewer | every skill-changing task of this plan |
| T31 | Coordinator status form (D46) in the coordinator skill, generic and language-neutral | repository (plan branch) | one agent → reviewer | T28 |
| T32 | Labels mapping (D47): add the `Component` and `Platform` list fields to the tracker, CLI flags for them, and point the bulk import and the issue writer to the D47 table | machine-local + repository (plan branch) | one agent (browser) + writer → reviewer | T3, T25 |
| T33 | Tracker capability reference (D48) as an on-demand file of the coordinator skill, with the yes/no checklist; the onboarding document maps it to the tracker in use | repository (plan branch) | writer → reviewer | T27, T28 |
| T34 | Workflow gaps from operation (D50 a–f): fix them in `sanad-delegate`, `delegate-task-supervisor` (retry keeps recovery; spec path guard), the developer skill (exact-or-rebuild) and the coordinator skill's brief and status rules (tool vs agent wording, right-to-left line start) | repository (plan branch) | writer → reviewer | T29, T31 |
| T35 | Trim `delegate-task-supervisor` and `sanad-delegate` per D55: keep the role's rules and tool usage in the main file, move internals and detailed command reference into skill references or project docs; no rule lost | repository (plan branch) | writer → reviewer | T30 fixes |
| T26 | One-command checklist for tracker mode (D40) in the tracker CLI, with caps, timeout, wrapped errors and stale snapshot | machine-local | one agent | T3, T14, T25 |

Deferred to tracker cards: a machine-wide seat ceiling through one shared supervisor; a
portability report for other projects.

## Acceptance Criteria

- [ ] Given a fresh machine with tracker and repository access, when an agent reads the
  onboarding document, then it can start coordinating without asking for more than its secrets.
- [ ] Given a card in `To Do` with a coordinator's tag, when the watcher wakes, then the
  coordinator moves it to `In Progress` as its first step and runs it to `Agentic Review`.
- [ ] Given a badged comment, when the watcher sees it, then it does not wake; an owner comment
  wakes it.
- [ ] Given an ordinary pull request, when CI runs, then only the light check runs; a platform-path
  push to `main` runs the full matrix. A release tag starts the release workflow and its macOS
  suite, not Public CI.
- [ ] Given parallel agents with the queue switched on, when they run tests, then runs never exceed
  the machine limit.
- [ ] Given a tracker change, when the coordinator wakes through the supervisor, then the event line
  holds what changed (D38) and no fetch is needed for an owner comment or a status change.
- [ ] Given any repository file, when scanned, then it names no tracker product, identifier,
  endpoint or secret.

## Definition of Done

- [ ] T1–T35 closed with their own evidence; deferred items exist as tracker cards.
- [ ] Skills updated in the same change as each rule; no rule duplicated across skills.
- [ ] Focused tests and analyzers pass for repository tasks; hosted CI usage follows D14–D15.
- [ ] This plan moved to `docs/plans/done/` and `docs/llms.txt` updated.
