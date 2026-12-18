---
title: "Issue #656 — supervisor continue keeps the session route"
status: in-progress
current_gate: G3
remaining: "G3 skill text, G4 verification and delivery"
---

# Issue #656 — supervisor continue keeps the session route

## Goal

`supervisor.mjs continue` on an existing (pinned) Sanad session re-dispatches the task without resending `--provider`, `--model`, or `--thinking-mode`, so the daemon keeps the route it currently holds instead of silently switching back to the original provider. An explicit route on `continue` still switches that attempt, and `--new-session` keeps the spec route.

## Locked decisions and scope

- On a pinned session without `--new-session`, `continue` strips `--provider`, `--model`, and `--thinking-mode` (space and `=` forms) from the re-dispatched arguments before launch.
- Explicit `--provider <id>`, `--model <id>`, and `--thinking-mode <m>` given to `continue` are applied for that attempt and passed through for it.
- `--new-session` keeps today's behavior: the task's original spec route stays and is not stripped.
- The journal (`continue_requested`) records which route flags were sent, or that none were sent because the session route was kept.
- No daemon, client, or provider-routing change; no new provider failover logic.
- Out of scope: changing `sanad run` or daemon route resolution, rewriting an already running attempt, and any live daemon verification beyond the supervisor fixture suite.

## Gates

### G1 — Red-first incident regression test
- [x] Add a named incident-regression scenario in `.agents/skills/delegate-task-supervisor/test/incident_regression_test.mjs`: a pinned task continued without route options launches `sanad run` with no `--provider/--model/--thinking-mode`; explicit route options on `continue` are passed through; `--new-session` keeps the spec route.
- [x] Confirm the new scenario fails against the unfixed scripts and record the failing evidence. (red: `routeKept` undefined on the plain continue acknowledgement)
- [x] Commit the task plan and the red test, push, and open a draft PR (`Closes #656`). (PR #658)

### G2 — Implementation
- [x] `scripts/supervisor-control.mjs`: accept `--provider`, `--model`, and `--thinking-mode` on `continue`, validate non-empty values, send them in the control request, and report the route outcome in text/JSON output.
- [x] `scripts/supervisor-worker/requests.mjs` (`continueTask`): strip route flags on a pinned session unless `--new-session`; apply explicit route options given to `continue` for that attempt; journal which route flags were sent (or that the session route was kept).
- [x] `scripts/supervisor.mjs`: update `HELP` usage and explanatory text for `continue`.
- [x] Shared route-argument owner in `scripts/supervisor-core.mjs`, task state/journal fields, and the `status` route line in `scripts/supervisor-views.mjs`.

### G3 — Skill and design documentation
- [ ] `.agents/skills/delegate-task-supervisor/SKILL.md`: one short generic paragraph documenting the continue route rule (no private paths or ids); keep it small so the parallel Issue #655 edit merges trivially.
- [ ] Update `docs/agent_engine/sanad_delegate_relay.md` §5.7 with the route-keeping rule and `continue` flags.

### G4 — Verification and delivery
- [ ] Run each supervisor test file in its own process with `node --test <file>` and record the results.
- [ ] Move the task file to `docs/plans/tasks/done/656-continue-route-flags.md`, add it to `docs/llms.txt`, merge latest `origin/main`, push, mark the PR ready, and report.

## Acceptance Criteria
- [ ] Given a pinned Sanad task continued without route options, when the worker launches the next attempt, then its arguments contain no `--provider`, `--model`, or `--thinking-mode`.
- [ ] Given `continue --provider <id> --model <id> --thinking-mode <m>`, when the next attempt launches, then those flags are passed through for that attempt.
- [ ] Given `continue --new-session`, when the next attempt launches, then the task's spec route flags remain unchanged.
- [ ] Given any accepted `continue`, the `continue_requested` journal record identifies which route flags were sent or that the session route was kept.
- [ ] Existing supervisor test files stay green when run one per process.

## Definition of Done
- [ ] Regression test fails first and passes after the implementation.
- [ ] All supervisor test files pass with `node --test <file>` one per process.
- [ ] Skill, design doc, task record, and `docs/llms.txt` updated in the same PR.
- [ ] Task file moved to `docs/plans/tasks/done/`, `origin/main` merged, branch pushed, PR ready and labeled.
