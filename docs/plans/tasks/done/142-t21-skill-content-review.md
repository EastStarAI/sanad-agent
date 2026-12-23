---
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
estimate_lines: 120
estimate_time: 1h45m
---

## Goal

Review the seven kept development skills (`sanad-agentic-developer`, `sanad-pull-request-lifecycle`,
`sanad-pull-request-review`, `sanad-repository-maintainer`, `sanad-contribution-triage`,
`sanad-reference-grounding`, `jev-dual-brain-automation`) against the Plan 142 workflow (D3, D8,
D10–D16, D20–D23, D29, D30, D34, D35) and current repository facts: review seven; change only
evidenced stale content; Jev reviewed, unchanged.

## Locked decisions and scope

- Use the T20-approved roles record (`agent/skill_roles.json`) read-only; do not edit role records,
  briefs, skill names, or deletions.
- Baseline: T10 already merged at `94f4e071`; preserve its least-effort and inspected-revision changes
  (`docs/plans/tasks/done/142-t10-least-effort.md:367–370`).
- Explicit exclusions: T19 Graphify upgrade, skill/manifest, and guidance; T20 role/retirement work
  (including `sanad-subagent-developer`); later `install-sanad` → `sanad-setup` rewrite; bundled
  artifacts. Plan ownership: `docs/plans/142-agentic-workflow.md:185`.
- **Merge decision (owner, 2026-12-20):** KEEP the four GitHub skills separate
  (`sanad-pull-request-lifecycle`, `sanad-pull-request-review`, `sanad-repository-maintainer`,
  `sanad-contribution-triage`) — supersedes the Round C merge direction.
  `sanad-pull-request-lifecycle` is the single owner of the landing sequence and the D16 backup
  push; the others point to it.
  - Narrower alternative assessed: folding lifecycle into maintainer removes the writer's delivery
    entry point and mixes delivery with admin/public-maintenance permissions; keeping four stubs
    would preserve names but still require the boundary text in the stubs and adds indirection.
    Review is independent and triage is issue-facing, so neither should be loaded for ordinary
    landing. Removing any entry point fails `scripts/community/validate_governance.rb:103–121`
    (paths, frontmatter, explicit-authorization and maintainer boundary literals), invoked at
    `.github/workflows/ci.yml:1121`. A real merge also needs updates to
    `docs/operations/community_governance.md:71–73`,
    `docs/qa_maintenance/community_governance_qa.md:17,47`, the lifecycle pointer in
    `.agents/skills/sanad-orchestrator/SKILL.md`, and coordination with owners of role records and
    companion links. No validator, loader, or link migration in the T21 diff.
- **Owner decision (2026-12-20):** current Draft PR timing (Draft PR after the first accepted gate)
  and public triage stay as they are.
- **Owner decision (2026-12-20):** `install-sanad` is already gone (T20) and Graphify is T19 — no
  overlap; role records (`agent/skill_roles.json`) are read-only for this task.
- **Owner decision (2026-12-20):** `sanad-reference-grounding` stops implicit cloning in
  `scripts/resolve_packet.sh` exactly as recorded in G3.
- Stale role vocabulary is replaced with Plan 142 roles: no `Plan97`, `three-role`, or `97x` wording
  in kept skills; a delegated landing agent and coordinator verification (D3, D29), not a "merge
  agent".
- Delivery rules reference the owners instead of duplicating: lifecycle owns the landing sequence
  and D16 backup push; maintainer points to it while retaining maintainer authorization,
  protected-check/release boundaries, and its validator literals; developer §5 keeps the completion
  move/`docs/llms.txt` and the CLI-grammar/fixture Client-lane requirement and points to lifecycle
  for delivery.
- Contribution triage stays GitHub-facing for public community requests (D8, D10–D12): a plan is a
  parent tracker card with subtasks and linked task files, the Issue stays a linked URL; accepted
  team work hands off to the Planner, not a card created by the issue writer.
- Reference grounding follows T10: curated list first, evidence cites the inspected commit and work
  is never pinned, the one-week refresh is branchless, and sources outside the curated list need
  coordinator approval. T21 removes implicit cloning, the `Gate R0` vocabulary, and the "exhaust
  discovery" language; it does not build an approval service, automated refresher, or list curation.
- `jev-dual-brain-automation` content is unchanged (reviewed); its scripts are imported by
  `sanad-tester` paths and must not move.
- No bundled skill is in scope; no bundled-skill regeneration. `agent/bundled_skills.json` and
  `agent/lib/capabilities/skills/generated_bundled_skills.dart` must remain unchanged in the T21
  diff.
- Do not edit `scripts/community/validate_governance.rb`; keep its literals satisfied.

## Gates

### G0 — Preflight and D34 search (20 min)
- [x] D34 search: inspect the candidate ledger below at the pinned commits, verify licence status at
  the inspected revision, record search terms and Sanad paths compared.
- [x] Confirm the task number is free on the base branch, branches, and tracked task files
  (orchestrator §4; historical — now `SKILL.md` §4 and `references/delegation-and-briefs.md`).
- [x] Confirm T10 baseline `94f4e071` is in the branch and its least-effort and inspected-revision
  changes are preserved (`docs/plans/tasks/done/142-t10-least-effort.md`).
- [x] Confirm `agent/skill_roles.json` (T20) is present and untouched by this task.
- [x] Record the merge decision and the narrower-alternative assessment above in this task file.

#### D34 candidate ledger (inspected 2026-12-20)

Search terms and sources: local reference clones under `refrence_projects/` (`hermes-evidence-77i5`,
`openclaw`, `anthropic-skills`) and web search `agent skill SKILL.md pull request review github issue
triage skill repository`. Sanad paths compared: `.agents/skills/sanad-pull-request-lifecycle/SKILL.md`,
`.agents/skills/sanad-pull-request-review/SKILL.md`,
`.agents/skills/sanad-repository-maintainer/SKILL.md`,
`.agents/skills/sanad-contribution-triage/SKILL.md`,
`.agents/skills/sanad-reference-grounding/SKILL.md`, and the existing bundled skills.

| Repository | Exact skill path | Inspected commit | Licence status | Fit / rejection |
|---|---|---|---|---|
| `NousResearch/hermes-agent` | `skills/software-development/requesting-code-review/SKILL.md` | `757705867a1b7cedd83275bdb55afc3323863ef2` | MIT verified in local clone at that commit | Not adopted whole: pre-commit static grep scans, an auto-fix loop, and self-verification; Sanad review owns evidence/tests/authorization, repository scanning owns secrets, and Sanad reserves bounded, explicitly authorized repair. |
| `NousResearch/hermes-agent` | `optional-skills/software-development/pr-lens/SKILL.md` | `757705867a1b7cedd83275bdb55afc3323863ef2` | MIT verified | Reject: Node/`npx` diagram renderer with an optional third-party canvas service; comprehension, not review (`STUDY.md:28,31`; review skill:40,52), and a new dependency (D20). |
| `NousResearch/hermes-agent` | `optional-skills/software-development/subagent-driven-development/SKILL.md` | `757705867a1b7cedd83275bdb55afc3323863ef2` | MIT verified | Reject: Plan 142 roles plus T7/T8/T11 skills already own study/critic/reviewer and the tracker cycle. |
| `NousResearch/hermes-agent` | `optional-skills/software-development/grill-me/SKILL.md` | `757705867a1b7cedd83275bdb55afc3323863ef2` | MIT verified | Reject: adversarial plan interview duplicates Planner decision cards and the study split (D9). |
| `openclaw/openclaw` | `skills/github/SKILL.md` | `868f0aa0959a15d4d2ab37931daff20dee6db181` | MIT verified in local clone at that commit | Reject: generic `gh` CLI cheatsheet without Sanad's bounded landing, label gate, protected checks, or explicit authorization (`STUDY.md:32`; lifecycle:8,68–76). |
| `openclaw/openclaw` | `skills/gh-issues/SKILL.md` | `868f0aa0959a15d4d2ab37931daff20dee6db181` | MIT verified | Reject: autonomous issue selection/spawn/open-PR loop conflicts with D15/D30 and triage's no-mutation boundary (triage:8,42). |
| `anthropics/skills` | registry (local clone `f17010c9bb483898c1d9c9f42dde2b3a98889434`; no candidate inspected) | — | Apache-2.0 per `agent/bundled_skills.json`; no delivery, triage, or grounding skill found | No material for repository delivery, triage, or reference grounding; `skill-creator` already bundled and out of scope. |
| Web leads (`addyosmani/agent-skills` code-review-and-quality, `xpepper/pr-review-agent-skill`, `warpdotdev-demos` issue-triage-loop, Sage `pull-request-description`, generic GitHub triage skill) | not fetched | — | Unverified | Leads only, not evidence: generic review/triage scaffolding lacks the repository label manifest, governance validation, protected labels, and test-value rules. |

Pins identify what was inspected; they do not pin reference work (D23/D34,
`docs/plans/142-agentic-workflow.md:108–111,144–148`).

Conclusion: none better among the candidates inspected for grounding, review, delivery, or triage;
edit existing Sanad content in place for its repository-specific rules; no import or manifest entry.
Limits: no credible external grounding candidate beyond the inspected ledger entries was inspected,
and no credible external substitute for Jev's dual-brain automation was inspected; neither limit
implies coverage beyond the ledger, and `jev-dual-brain-automation` stays as is.

### G1 — Developer and PR lifecycle (25 min)
- [x] `sanad-agentic-developer`: §5 becomes a short pointer to `sanad-pull-request-lifecycle` as
  the single delivery owner; keep the completion move (`docs/plans/tasks/done/` + `docs/llms.txt`)
  and the CLI-grammar/fixture Client-lane requirement; keep §1–§4, §4.1, §4.2, and the
  least-effort/inspected-revision baseline unchanged.
- [x] `sanad-pull-request-lifecycle`: make it the single owner of the landing sequence and D16
  backup push — after each successful merge, push the merged target branch to the configured backup
  remote before cleanup; surface a backup failure as incomplete delivery; retain the PR
  size-deviation reporting requirement in the PR body checklist or handoff.
- [x] `sanad-pull-request-lifecycle`: at line 8 say a card/brief *can convey explicit human
  authorization for named actions*, not that having a card grants it; preserve Ready/merge/
  protected-label boundaries and the validator literal `explicit authorization`.
- [x] `sanad-pull-request-lifecycle`: replace "delegated three-role workflow" with Plan 142 role
  names; keep the first-accepted-gate Draft PR timing (owner decision), D15 CI-following text, and
  the `.github` label flow.
- [x] `sanad-pull-request-lifecycle`: own the writer's commit and push once — commit inside the
  owning checkout or worktree with a descriptive, plan-referenced message, then push the review
  head to the authorized remote once before opening or updating the pull request, preserving
  brief-specific local-mode push restrictions (backup remote only).
- [x] `sanad-pull-request-lifecycle`: routing links from `sanad-pull-request-review` and
  `sanad-contribution-triage` point to it as the delivery/landing owner without loading either
  skill for landing or changing public intake.

### G2 — Review and repository maintainer (25 min)
- [x] `sanad-pull-request-review`: remove Plan97/three-role/97x vocabulary (lines 8, 41, 45); align
  reviewer identity and fail-closed/gap reporting with `sanad-orchestrator` §4 "Delegated roles" (historical; now `SKILL.md` §4 and `references/delegation-and-briefs.md` "Delegated roles");
  name the reviewer and critic roles (D35); reserve bounded, explicitly authorized small repair for
  the reviewer, report larger findings to the writer/coordinator, and make the critic read-only;
  route measurable maintainability findings to the coordinator (no 97x backlog); keep the validator
  literal, changed-tests axis, and findings format.
- [x] `sanad-repository-maintainer`: replace the duplicated landing sequence with a pointer to
  `sanad-pull-request-lifecycle` as the single landing owner, retaining maintainer authorization,
  protected-check/release boundaries, and all validator literals (`EastStarAI/sanad-agent`,
  `explicit authorization`, `All required checks pass`, `release`, `publication`, `production`,
  `deployment`); reword "merge agent"/"coordinator only reviews and dispatches" to delegated landing
  agent plus coordinator verification; keep forbidden private details absent.

### G3 — Contribution triage and reference grounding (25 min)
- [x] `sanad-contribution-triage`: replace "Epic Issue plus one `docs/plans/tasks/` plan" wording
  with "For accepted team work, hand off to the Planner for a tracker card linked to the Issue;
  when the existing plan threshold is met, use a parent card, subtasks and linked task files." Keep
  thresholds, public routing, mutation and label rules; do not authorize the issue writer to create
  cards or require public tracker links.
- [x] `docs/operations/community_governance.md` / `docs/qa_maintenance/community_governance_qa.md`:
  the duplicated landing sequence and old role wording in `community_governance.md` became stale
  against the lifecycle pointer, so that paragraph now points to `sanad-pull-request-lifecycle`
  (delegated landing agent runs it, coordinator verifies); `community_governance_qa.md` needed no
  change.
- [x] `sanad-reference-grounding`: replace `Gate R0` and "exhaust" language with the task's named
  gate and a bounded search only for a concrete evidence question; add the D20 "skip when no
  reference question exists" line; reconcile `references/evidence-packet-authoring.md`.
- [x] `sanad-reference-grounding/scripts/resolve_packet.sh`: remove implicit cloning — if the local
  checkout is absent, return an actionable status without network or filesystem creation; the study
  agent checks the tracked list first and acquires an outside source only with coordinator approval.
  Keep the resolver reporting the inspected HEAD (not a required SHA) for existing sources.
- [x] Keep the one-week refresh in the SOP: refresh branchlessly, do not overwrite dirty checkouts,
  and report inspected HEAD. Do not build an approval service, automated refresher, or curate the
  list in T21.
- [x] Grounding fixtures (local temp root outside the repository, deleted after the run): missing
  source returned exit 12, `status=source_unavailable`, `reason=source_checkout_missing`, an
  actionable `action=` line, with the whole fixture tree unchanged in content and metadata and git
  clean (no clone, no source directory, no evidence-store file or directory created, no network);
  the authoring path still initializes the evidence store on `authoring_required`; an existing
  source returned `status=ready` with `inspected_revision=<actual HEAD>` and
  `warning=source_revision_differs` for a stale cited revision; a clean stale clone refreshed per
  the documented branchless procedure (`fetch origin`, `checkout --detach origin/HEAD`) ended
  detached at the new HEAD with no local branch added, and the resolver reported the new inspected
  HEAD.
- [x] `jev-dual-brain-automation` reviewed and intentionally unchanged: its ownership, phase,
  circuit-breaker, browser-adapter, and Sanad-integration rules align with Plan 142; it carries no
  Plan 97 or three-role vocabulary; content and scripts (imported by `sanad-tester`) are untouched.

### G4 — Verification and delivery (20 min)
- [x] Run `LANG=en_US.UTF-8 ruby scripts/community/validate_governance.rb` and
  `LANG=en_US.UTF-8 ruby scripts/community/simulate_workflows.rb` once on the final diff: both pass
  (`43 labels, 27 YAML files, 3 contribution skills, 1 repository maintainer skill, 17 skill role
  records`; `5 routes, 4 review paths, 8 lifecycle stages`).
- [x] Grounding fixtures from G3 pass and `git diff --check` is clean.
- [x] Search the edited skill content for active obsolete vocabulary (`Plan ?97`, `three-role`,
  `97x`, `Gate R0`): none remains; skill names, role records, and scope are unchanged.
- [x] Confirm `agent/bundled_skills.json` and `agent/lib/capabilities/skills/generated_bundled_skills.dart`
  are unchanged and no out-of-scope skill or role record was edited.
- [x] Review the complete diff; `resolve_packet.sh` changed, but this tree carries no graphify rule
  and no tracked graph, so no Graphify deliverable was produced.
- [x] Move this task file to `docs/plans/tasks/done/` and update `docs/llms.txt` in the final commit.

## Acceptance Criteria

- [x] Given the edited skill content, when searched, then no active `Plan97`, `three-role`, `97x`,
  or `Gate R0` vocabulary remains, while skill names, role records, and scope are unchanged.
- [x] Given the four GitHub-related skills, when read, then `sanad-pull-request-lifecycle` is the
  single owner of the landing sequence and the D16 backup push (failure surfaced as incomplete
  delivery) and the others point to it; `ruby scripts/community/validate_governance.rb` passes
  unchanged; a card/brief can convey explicit human authorization for named actions without
  granting it.
- [x] Given `sanad-pull-request-review`, when read, then reviewer identity and fail-closed/gap
  reporting align with the orchestrator, bounded explicitly authorized small repair is reserved to
  the reviewer, and the critic is read-only.
- [x] Given `sanad-contribution-triage`, when accepted team work is routed, then it hands off to
  the Planner for a tracker card linked to the Issue, with a parent card, subtasks, and linked task
  files when the plan threshold is met; public routing and the no-mutation boundary are preserved.
- [x] Given reference grounding, when `resolve_packet.sh` runs without a local checkout, then it
  returns an actionable status with no clone and no filesystem creation; an existing source still
  reports the inspected HEAD; a clean stale fixture refreshed by the SOP ends detached with no new
  local branch.
- [x] Given the D34 ledger, when read, then candidates, exact paths, inspected commits, verified
  licence status, search terms, and the no-adoption conclusion are recorded (no credible Jev
  substitute inspected).
- [x] Given the final diff, when checked, then no bundled artifact, role record, validator, brief,
  or out-of-scope skill changed, and `git diff --check` is clean.

## Definition of Done

- [x] Verification: governance validator and workflow simulation pass on the final diff; grounding
  fixtures pass; `git diff --check` clean; no bundled regeneration.
- [x] Documentation: edited skill files and the stale landing paragraph in
  `docs/operations/community_governance.md` updated in the same change;
  `docs/qa_maintenance/community_governance_qa.md` needed no change.
- [x] Graph: no tracked graph in this tree and no Graphify deliverable.
- [x] Task file moved from `docs/plans/tasks/142-t21-skill-content-review.md` to
  `docs/plans/tasks/done/142-t21-skill-content-review.md` and `docs/llms.txt` updated in the final
  commit.
