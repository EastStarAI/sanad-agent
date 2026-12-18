---
title: Carry session routes and a compact situation summary in supervisor watch events
issue: 659
status: in_progress
---

# Task 659 — Watch route and compact summary

## Goal

Give the coordinator everything it needs from one `supervisor.mjs watch` stream: each event line names the session's current route, a route-revision increase is a separate `route_changed` event, and one short built-in summary line reports seats, test environments, worktrees/orphans, source staleness, disk free, and configured file caps without a local wrapper script or per-event session commands.

## Locked decisions and scope

- Route data comes from the `sanad session show --json` projection the follower already reads; the follower stores it on the task and `watch` reads the manifest. No extra CLI call per event.
- Route fields are `provider_instance_id`, `model`, `thinking_mode`, and `route_revision`. A rising revision journals one `route_changed` event carrying the old and new route.
- `watch` prints one compact event line plus one short `summary` line per event in text mode; JSON entries carry the same summary string in `summary` and the route in `route`/`fromRoute`/`toRoute`.
- The summary uses cheap local reads only: run manifests (seats/queued), optional configured read-only command output condensed (test environments, worktrees removable/keep/dirty, orphans), git comparisons with `origin/main` for the delegation CLI, the running daemon's source checkout, and the supervisor code, one `statfsSync` call for disk free, and configured file-size caps. No running-test-process count, no network, no per-session CLI calls, no extra process for disk.
- Options: `--summary-command <command>` (run once per event batch, output condensed) and repeatable `--size-cap <path>:<bytes>`.
- `sanad --version` prints the commit the binary was built from (`SANAD_AGENT_COMMIT` compile define, falling back to the source checkout HEAD); release and `sanad-dev` cached builds pass the define.
- `sanad-dev inventory` accepts `--no-size` (skip the per-worktree disk scan) and `--no-remote` (skip remote lookups) so the documented repository summary command is cheap.
- Skills: `delegate-task-supervisor` documents the new output and options; `sanad-orchestrator` §1 names `./scripts/sanad-dev inventory` for the situation check; `sanad-delegate` says the route arrives in watcher events and `session show` is only for a route decision. Edits are on top of the merged `docs/655-coordinator-skills` branch.
- Out of scope: private paths, wrapper scripts, running-test-process counting, network lookups.

## Gates

### G0 — Task file
- [x] Task file written in the `sanad-agentic-developer` §2 format as the first commit
- [x] `docs/655-coordinator-skills` merged into this branch before editing the reshaped skills

### G1 — Route projection and `route_changed`
- [x] `interpretSessionSnapshot` exposes the route (`provider_instance_id`, `model`, `thinking_mode`, `route_revision`)
- [x] The follower stores the latest route on the task without an extra command and journals `route_changed` with old/new route when the revision rises
- [x] `watch` event lines carry the route compactly and `route_changed` is actionable and printed with old -> new route
- [x] Named incident-regression test: a followed session whose route revision rises emits `route_changed` with old/new route

### G2 — Compact per-event summary
- [x] New summary module computes seats active/max + queued, disk free via one `statfsSync`, configured file caps, and git `origin/main` behind counts for CLI, daemon source checkout, and supervisor code
- [x] Optional `--summary-command` output is condensed; optional repeatable `--size-cap <path>:<bytes>` reports size vs cap
- [x] `watch` prints one short summary line per event (text) and attaches it to JSON entries; no summary line when no event prints

### G3 — `sanad --version` commit and inventory flags
- [x] `SANAD_AGENT_COMMIT` compile define, source fallback, and `Commit:` line in `sanad --version`
- [x] Release workflow and `sanad-dev` compiled CLI cache pass the commit define
- [x] `sanad-dev inventory` supports `--no-size` and `--no-remote`

### G4 — Skills
- [x] `delegate-task-supervisor` documents the new watch output/options and retires the wrapper need
- [x] `sanad-orchestrator` §1 names `./scripts/sanad-dev inventory` for the situation check
- [x] `sanad-delegate` says the route arrives in watcher events and `session show` is only for a route decision

### G5 — Verification and delivery
- [ ] Focused analyzer and tests pass with bounded output, touched test files one per process
- [ ] Relevant docs/contracts updated
- [ ] Task file moved to `docs/plans/tasks/done/`

## Acceptance Criteria

- [ ] A followed session whose route revision rises emits one `route_changed` event naming the old and new route; the regression test is named after the incident.
- [ ] Every `watch` event line includes the session route when known; no extra command is run per event for route or disk.
- [ ] One short summary line follows each text event (and is present in JSON), reflecting seats, configured inventory summary, known commit staleness, disk free, and configured caps.
- [ ] `sanad --version` reports the build commit.
- [ ] Skills are updated with generic text and no private paths or ids.

## Definition of Done

- [ ] Focused analyzer and touched test files pass with bounded output.
- [ ] Documentation in `docs/` reflects changed behavior.
- [ ] Task file moved to `docs/plans/tasks/done/`.
