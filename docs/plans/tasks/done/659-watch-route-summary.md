---
title: Carry session routes and a compact situation summary in supervisor watch events
issue: 659
status: done
---

# Task 659 — Watch route and compact summary

## Goal

Give the coordinator everything it needs from one `supervisor.mjs watch` stream: each event line names the session's current route, a route-revision increase is a separate `route_changed` event, and one short built-in summary line reports seats, test environments, worktrees/orphans, source staleness, disk free, and configured file caps without a local wrapper script or per-event session commands.

## Locked decisions and scope

- Route data comes from the `sanad session show --json` projection the follower already reads; the follower stores it on the task and `watch` reads the manifest. No extra CLI call per event.
- Route fields are `provider_instance_id`, `model`, `thinking_mode`, `route_revision`, and the owning `sessionId`. The route and revision baseline are bound to the session id: a session replacement (`continue --new-session`, or a continuation with no pinned session) clears the old route and `watch` suppresses a route whose session id does not match the task's session id. A rising revision within the same session journals one `route_changed` event carrying the old and new route; a fresh session starts a new baseline with no false failover.
- `watch` prints one compact event line plus one short `summary` line per event in text mode; JSON entries carry the same summary string in `summary` and the route in `route`/`fromRoute`/`toRoute`.
- The summary uses cheap local reads only: run manifests (seats/queued), optional configured read-only command output condensed (test environments, worktrees removable/keep/dirty, orphans), git comparisons with `origin/main` for the delegation CLI, the running daemon resolved from the event task's Home and gateway endpoint (live lease only; `?` when no matching runtime can be identified), and the supervisor code, one `statfsSync` call for disk free, and configured file-size caps. No running-test-process count, no network, no per-session CLI calls, no extra process for disk.
- A failed git comparison stays unknown (`?`), never `0`. The watcher caches the CLI build SHA (not its behind count) and recomputes the count against the local `origin/main` on every refresh; another checkout can supply the commit when the first lacks it. Daemon staleness is resolved per event runtime and reused per runtime within one batch.
- `sanad --version`'s source-run Git probe is bounded by a short deadline that kills a stalled child and reports `unknown` on failure. The compiled CLI cache resolves the full source SHA once, derives the cache key from it, passes that same optional value to the build's `SANAD_AGENT_COMMIT` define, and builds without the define when Git is unavailable.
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
- [x] Focused analyzer and tests pass with bounded output, touched test files one per process
- [x] Relevant docs/contracts updated
- [x] Task file moved to `docs/plans/tasks/done/`

### G6 — Independent review fixes (REQUEST-CHANGES)
- [x] Bind route + revision baseline to the session id; clear/suppress on session replacement; add continuation regression (`2026-12-19/continue-new-session-resets-route-baseline`)
- [x] Keep failed git comparisons unknown (`?`); cache the CLI build SHA (not the count), search all candidate checkout roots, and recompute against the local `origin/main` each refresh
- [x] Resolve daemon staleness per event Home/endpoint from live leases, reuse per runtime within the batch, and report `?` when the runtime cannot be identified (no checkout-HEAD fallback)
- [x] Bound the source-run Git probe with a deadline that kills the child and returns `unknown` on failure
- [x] Resolve the full source SHA once in the compiled CLI cache, derive the key and pass the same optional value to the build define, and build without the define when Git fails
- [x] Add the exact `./scripts/sanad-dev inventory --no-size --no-pr --no-remote` watcher example to the supervisor skill
- [x] Rerun touched tests one per process and commit with backup to `gitlab`

## Acceptance Criteria

- [x] A followed session whose route revision rises emits one `route_changed` event naming the old and new route; the regression test is named after the incident.
- [x] Every `watch` event line includes the session route when known; no extra command is run per event for route or disk.
- [x] One short summary line follows each text event (and is present in JSON), reflecting seats, configured inventory summary, known commit staleness, disk free, and configured caps.
- [x] `sanad --version` reports the build commit.
- [x] Skills are updated with generic text and no private paths or ids.

## Definition of Done

- [x] Focused analyzer and touched test files pass with bounded output.
- [x] Documentation in `docs/` reflects changed behavior.
- [x] Task file moved to `docs/plans/tasks/done/`.
