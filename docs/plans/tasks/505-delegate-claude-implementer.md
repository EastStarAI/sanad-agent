# Task 505 — Claude Code as a Supervised Implementer

Status: implemented; live Claude acceptance blocked by expired local Claude Code credentials (401), see G3. Summary-only scope: supervisor skill; Agent, Client, and daemon untouched.

## Goal

Make `claude` a first-class supervised implementer in `delegate-task-supervisor`, so a coordinator can
dispatch, observe, and resume a Claude Code CLI task through the same run, timeline, and identity
surface that already serves `opencode`, `agy`, and `sanad` — without copying any part of the Claude
delegate contract into the supervisor.

## Locked decisions and scope

1. The implementer contract for Claude stays owned by the upstream `claude-delegate` skill
   (`amElnagdy/delegate-skills`). The supervisor adds wiring, never a second brief/relay contract.
2. `claude` joins `SUPPORTED_IMPLEMENTERS`; its relay arguments are validated only at the isolation
   boundary the supervisor already models for Sanad: `--brief` (existing absolute file), `--cd`
   (absolute, canonical equal to the task workspace), and `--out-dir` (absolute, the observed
   artifact root). Every other relay flag stays opaque and is forwarded unchanged.
3. Claude is **not** a Sanad task: no `home`, no `sourceRoot`, no session pin, and no daemon-turn
   follow. Those mechanisms stay guarded by `implementer === 'sanad'`.
4. The workspace registry records the Claude `sessionId` the relay reports, next to the existing
   `opencode` and `sanad` entries, so a later continuation can name the exact session.
5. `claude-delegate` is an **optional** implementer skill: `bootstrap check` reports its presence per
   implementer (the way it already reports `sanad-delegate`) and plans its installation only when the
   `claude` CLI exists. It must not become a blocking prerequisite for coordinators that never use it.
6. The coordinator rules and local checklist under `~/.sanad-delegate/` are out of scope and must not
   be modified by this task.

## Gates

### G0 — Discovery
- [x] Read the supervisor contracts (`SKILL.md`, `supervisor-spec.mjs`, `supervisor-registry.mjs`, `bootstrap.mjs`, suites).
- [x] Read the upstream `claude-delegate` relay contract (`--brief`, `--cd`, `--out-dir`, `result.json`, `events.jsonl`, `sessionId`).
- [x] Confirm the only real barrier is the implementer allowlist plus the missing identity/bootstrap branches.

### G1 — Supervisor wiring
- [x] `supervisor-spec.mjs`: accept `claude`, validate its isolation boundary, derive artifact paths from `--out-dir`.
- [x] `supervisor-registry.mjs`: record and default a `claude` identity entry.
- [x] `bootstrap.mjs`: discover the CLI, probe authentication, report implementer skill state, plan the skill install.

### G2 — Documentation and coverage
- [x] `SKILL.md`: supported implementers, the Claude specification example, and the boundary that stays Sanad-only.
- [x] `evals/evals.json`: one evaluation prompt that exercises Claude dispatch.
- [x] Suites: validation cases for the Claude boundary and a bootstrap case for its reported state.

### G3 — Live acceptance (owner-requested)
- [x] Install `claude-delegate` at user level and confirm `bootstrap check` reports it.
- [ ] Dispatch one real Claude task through the supervisor and confirm terminal `completed`, a
      `result.json` artifact, an observed timeline, and a recorded `claude` workspace identity.
      Dispatched 2026-12-04: the run, artifact capture, and session identity were proven, but the
      Claude call itself failed with `authentication_error` (`OAuth access token is invalid`).
      `claude auth status` still reports `loggedIn: true` from a credentials file dated 2026-06-14,
      and a direct `claude -p` fails identically, so the local CLI is authenticated only on paper.
- [ ] Report the live result to the owner before declaring the task done.

## Acceptance Criteria

- [x] A spec whose `implementer` is `claude` is accepted with `--brief`, `--cd` equal to its
      workspace, and `--out-dir`; `resultPath`/`timelinePath` default to that directory.
- [x] The same spec is rejected when `--brief` is missing or not an existing absolute file, when
      `--cd` is absent, relative, or points outside the declared workspace, and when `--out-dir` is absent or relative.
- [x] `identity` shows a `claude` entry after a completed Claude task, and an empty `null` entry before.
- [x] `bootstrap check` reports `claude` installed/version/auth and its implementer skill state, and
      never lists the Claude skill as a required prerequisite.
- [x] `node --test test/*_test.mjs` passes in the skill directory (141 tests).
- [ ] A real Claude delegation reaches `completed` with a result artifact under the supervised run.
      Blocked on Claude Code credentials, not on the supervisor: the dispatch, artifact capture, and
      session identity were observed on the failed run.

## Definition of Done

- [x] Focused suites and the whole supervisor Node suite pass.
- [x] `graphify update .` runs after the code change.
- [x] The plan's gates, acceptance boxes, and status reflect the evidence actually observed.
- [ ] One focused public pull request; no merge without owner authorization.
- [ ] Live Claude acceptance after the owner restores local Claude Code authentication.
