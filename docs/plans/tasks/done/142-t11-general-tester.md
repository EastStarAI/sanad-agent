---
title: "142 T11 — General tester skill (sanad-tester)"
description: "Rename the Client tester skill in place to sanad-tester with a short surface router for Client UI, Agent and CLI, and Mobile."
status: done
current_gate: complete
remaining_estimate: 0%
base_branch: plan/142-agentic-workflow
merge_into: plan/142-agentic-workflow
estimate_lines: 180
estimate_time: 90m
---

# T11 — General tester skill (`sanad-tester`)

## Goal

Rename the current Client tester in place to `sanad-tester`. A short router selects Client UI, Agent and CLI, or Mobile (including simulators/emulators). Load only the applicable procedure.

## Locked decisions and scope

- D24: one general tester skill with a short router and one reference per surface: Client UI, Agent and CLI, Mobile (simulators/emulators).
- D34: the study (`STUDY.md`) searched the local reference clones, skill registries, and the repository's own skills. G0 closes the discovery evidence before any skill rewrite.
- D20: adopted-whole external skills are installed from a manifest, never copied. No candidate is adopted whole here, so no manifest entry is added. The separate pinned least-effort role skill required by the plan uses the existing installation when available; do not copy it or build or install a new manifest mechanism in T11.
- Owner decisions locked (2026-12-20):
  - `sanad-tester` is not added to `agent/bundled_skills.json`; QA guidance is not shipped with every installed Agent.
  - The mobile surface keeps today's phone/simulator content unchanged apart from necessary rename and link repairs; no new emulator tooling and no separate reporting policy.
  - The companion-repository symlink rename waits for T15 (follow-up only).
- Scope: in-place rename, router amendment, thin Agent and CLI route, internal path and eval updates, consumer path and name updates, bundled orchestrator regeneration.
- Out of scope: a Desktop OS surface, a server surface, new emulator or device tooling, new CLI commands or duplicated CLI rules, external skill install or manifest work, companion-repository symlinks (T15), Client analysis for untouched Client code, and a registry test merely because an unbundled directory was renamed.

### Ownership boundaries

- `SKILL.md` owns invariants, live evidence reporting, the canonical fast path, the decision-layer routing rule, and the surface router.
- `references/` stays flat; each leaf reference owns its procedure. `references/agent-cli.md` is only a thin route to the sibling `../../sanad-agentic-developer/references/daemon-cli-live-acceptance.md`.

## Gates

### G0 — Discovery closure (~15 min)

- [x] Record the local owner of each route: Client UI (the existing seven flat references), Agent and CLI (`references/agent-cli.md` routing to the sibling daemon SOP), Mobile (`references/phone-simulator-testing.md`), and the preserved canonical fast-path and direct-routing owners.
- [x] Record each candidate source, licence file or header, revision where available, and one adapt-or-ignore verdict with reason; justify any fresh text.

Exit: evidence and destinations are reviewable before any skill rewrite.

#### Discovery record (D34)

| Candidate | Upstream path and revision | Licence evidence | Verdict and reason |
| --- | --- | --- | --- |
| Anthropic `webapp-testing` | `refrence_projects/anthropic-skills/skills/webapp-testing` (`github.com/anthropics/skills`, `f17010c9bb483898c1d9c9f42dde2b3a98889434`) | `skills/webapp-testing/LICENSE.txt` (Apache-2.0 header) | Adapt the surface-first routing pattern only. No commands, helper, or universal `--help` rule: that rule would contradict the existing canonical conversation fast path. |
| OpenCode `unit-tests`, `tui-tests`, `app-e2e-tests`, `component-tests` | `refrence_projects/opencode/.opencode/skills/*` (`e441dafb09857d797416c9e4573a2217b63e8797`) | `LICENSE` (MIT) | Corroboration only. The existing event-wait and wait-on-signal rules already own this ground; no wording retained. |
| OpenClaw `auto-qa`, `openclaw-qa-testing`, `control-ui-e2e`, `openclaw-parallels-smoke`, `openclaw-test-performance` | `refrence_projects/openclaw/.agents/skills/*` (`868f0aa0959a15d4d2ab37931daff20dee6db181`) | `LICENSE` (MIT) | Corroboration only. The existing live evidence reporting owns this ground; no wording retained. |
| Community `sim-use`, `android-emu-agent`, `agent-desktop`, `Interceptor macOS`, `qa-testing`, `Validation`, `daymade/claude-code-skills` | Web search and registries | Licence not shown | Ignore. Vendor-tool wrappers, stack-specific checklists, or duplicative inspect-first and OS-permission rules the local skill already owns. |
| Existing repository material | `sanad-client-tester` references and `SKILL.md`; `sanad-agentic-developer/references/daemon-cli-live-acceptance.md` | Repository-owned | Reuse. Keep the eight references flat and reuse the existing working sibling daemon link; no copy. |

Fresh text rationale: the surface labels, trigger description, and `references/agent-cli.md` route are Sanad-specific destinations and local conditions (which local reference owns each surface and the single relative link to the daemon SOP) that upstream material cannot supply. No verbatim upstream prose or code is retained, so no new notice is required and no external skill is adopted whole.

### G1 — Coherent rename and routing (~30 min)

- [x] `git mv .agents/skills/sanad-client-tester .agents/skills/sanad-tester`; keep the eight leaf references flat under `references/`.
- [x] Amend `SKILL.md` in place: frontmatter `name: Sanad Tester`, description covers Client UI, Agent and CLI, and Mobile (simulators/emulators) while keeping the existing trigger phrases, and heading `# Sanad Tester`.
- [x] Preserve `Non-negotiable invariants` and the existing `Live evidence reporting` safeguards whole: live UI permission gate, screenshot limits, known limits and no-workaround rules, and never pressing "Reset limits".
- [x] Amend the `Routing table` to surface-first rows with the surface in the first column: Client UI keeps the current per-scenario subroutes one per reference; Agent and CLI routes once to `references/agent-cli.md` (remove the second direct link to the daemon SOP); Mobile routes to `references/phone-simulator-testing.md`. Keep the cross-surface note and the manual UI/phone and canonical fast-path exceptions.
- [x] Add `references/agent-cli.md` as a thin route to `../../sanad-agentic-developer/references/daemon-cli-live-acceptance.md`; no duplicated CLI rules or commands. Review finding 3 reopened this item: the leaf is now a pure handoff with no extra commands or repeated runtime rule.
- [x] Amend `Boundary selection` in place for the three surfaces and conditional live escalation; apply existing rules only where relevant.
- [x] Update internal paths and evals: skill name and `expected_first_command` in `evals/evals.json`, add the Agent and CLI eval case, stale path literals in `references/jev-conversation-automation.md`, `references/decision-layer-routing.md`, `scripts/decision_layer/{cli,__main__,smoke}.py`, and `tests/test_skill_contract.py`. Change only stale literals; no script behavior changes. Review finding 3 reopened this item: eval 9 now expects only the handoff.
- [x] Extend the existing contract and eval cases in `tests/test_skill_contract.py` (no new suite) to verify local relative link targets resolve, including the daemon handoff; surface dispatch for Client UI, Agent and CLI, and Mobile; and the preserved canonical fast path and direct-decision routing rule. Review finding 2 reopened this item: the dispatch test now asserts exact surface-to-reference pairs, including every Client UI subroute.
- [x] Keep the router at or below 100 lines.

Exit: the tester contract passes for the ≤100-line router, all three routes, relative target resolution, and the preserved fast-path and direct-decision rules.

### G2 — Consumers and bundle (~25 min)

- [x] Update the Jev skill's Client Tester handoff text, its `tests/test_skill_contract.py` literal, and its `evals/evals.json` mention to the new skill name.
- [x] Update `sanad-subagent-developer/SKILL.md` to `.agents/skills/sanad-tester/SKILL.md`.
- [x] Update the orchestrator role name in `.agents/skills/sanad-orchestrator/SKILL.md` to `sanad-tester`. In `agent/`, immediately run `fvm dart run tool/generate_bundled_skills.dart` after the edit and keep the generated output with the source change; run the relevant Agent analysis before the focused bundle test `fvm dart test test/tool/generate_bundled_skills_test.dart`.
- [x] Patch only stale references in the existing QA pages: `docs/qa_maintenance/jev_sanad_ui_automation.md`, `docs/qa_maintenance/mobile_session_resume_recovery_qa.md`, and `docs/qa_maintenance/windows_first_performance_qa.md`.

Exit: the Jev contract and bundle test pass; the diff adds no bundle entry; no Client analysis or new registry test is added.

### G3 — Offline regression and delivery (~20 min)

- [x] Run the renamed Python skill suites (`python3 -m unittest discover -s .agents/skills/sanad-tester/tests`) and the Jev contract suite with bounded output and preserved exit status; use the shared runner for test invocations where available in the task base (D18) without implementing it here.
- [x] Run `git diff --check`.
- [x] Move the task file once with `git mv docs/plans/tasks/142-t11-general-tester.md docs/plans/tasks/done/142-t11-general-tester.md` and update `docs/llms.txt`.
- [x] Scan tracked content plus new and renamed files for both old identifiers case-insensitively, including inside the renamed skill and generated output. Only archived `docs/plans/tasks/done/` records (including migration wording in this task record) may match; old operational paths must be gone. Review finding 1 reopened this item: operational and archived literals outside `docs/plans/tasks/done/` were updated or rephrased, then the scan was rerun and the claim corrected.
- [x] Check the diff for secret-free evidence, tracker neutrality, and locale neutrality: no tracker vendor named; no fixed owner-facing locale or new language-selection policy; existing English agent-facing prose is fine.
- [x] Run `graphify update .` only if code actually changes, under the existing repository rule.

Exit: all focused suites and the bundle test pass; the identifier scan is clean outside allowed history; the moved task file and updated index are in the final commit.

## Acceptance Criteria

- [x] Given a case-insensitive scan of tracked content plus new and renamed files for `sanad-client-tester` and `Sanad Client Tester`, when it runs, then only archived `docs/plans/tasks/done/` records (including migration wording in this task record) match. Review finding 1 reopened this criterion: the wider exception was removed after fixing or rephrasing the remaining hits outside `docs/plans/tasks/done/`.
- [x] Given the tester skill router, when it is read, then it is at most 100 lines, names Client UI, Agent and CLI, and Mobile, keeps the eight leaf references flat, and links exactly one reference set per surface.
- [x] Given an Agent daemon or CLI task, when the tester routes it, then it loads `references/agent-cli.md` and follows the sibling `daemon-cli-live-acceptance.md` link without duplicated content.
- [x] Given a phone simulator or emulator task, when the tester routes it, then it loads `references/phone-simulator-testing.md` with its content unchanged apart from rename and link repairs, still pinning `--platform` and the device selector.
- [x] Given the bundled orchestrator edit, when the writer finishes, then `agent/tool/generate_bundled_skills.dart` regenerated output and the bundled-skills test pass, and `agent/bundled_skills.json` has no new entry.
- [x] Given the existing skill contract and eval cases, when they run, then the router bound, surface dispatch, relative link resolution (including the daemon handoff), and the preserved fast-path and direct-routing rules pass.
- [x] The discovery record states which candidate material was adapted or ignored and why nothing was adopted whole.

## Definition of Done

- [x] Focused Python tester suites, the Jev contract suite, Agent analysis, the bundled-skills test, and `git diff --check` pass.
- [x] Documentation updated: moved reference paths, affected QA pages, `docs/llms.txt`, and the moved task file under `docs/plans/tasks/done/`.
- [x] No secret or entered value, no tracker vendor named, and no fixed owner-facing locale or new language-selection policy in the diff.
- [x] Follow-up recorded for T15: retarget the companion-repository symlink to `.agents/skills/sanad-tester/`.
