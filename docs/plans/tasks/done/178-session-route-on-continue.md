---
title: "Keep a pinned session's route on same-session turns"
description: "Stop `sanad run --session` from resolving the Home default route and overwriting the session's stored provider/model, fail clearly when the stored route cannot be honored, report the dispatched provider instance in result.json, and report any attempt-to-attempt route change in the supervisor."
status: done
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 220
estimate_time: "4h"
estimate_rationale: "M: one resolver method plus a small oneshot call-site change, one additive artifact field, one supervisor settle guard shared by the two settle paths, focused tests in both packages and two documentation pages. Weight 5 because two packages change and route selection silently drifts a live session, but there is no concurrency, security or destructive-data surface; one writer and one independent reviewer."
---

# 178 — Keep a pinned session's route on same-session turns

## Goal

A `sanad run --session <id>` turn that carries no explicit `--provider`, `--model`, or
`--thinking-mode` must run on the session's stored route. It must not rewrite the session
route or its thinking mode. When the stored route cannot be honored, the turn fails with a
clear message instead of silently falling back to the Home default. The supervisor keeps
sending no route flags for a pinned continue, and reports any attempt-to-attempt route drift.

## Current-State Triage

- `agent/lib/cli/oneshot/oneshot_runner.dart:1218-1227` resolves the route from CLI flags only;
  the resolver's session-aware parameters (`agent/lib/cli/models/model_provider_resolver.dart:63-68`)
  are unused.
- With no flags the resolver returns the Home default instance and its default model; on the
  reported machine Go2 `411a17e1-...` / `deepseek-v4.1-flash`.
- The turn request always carries that model and provider (`oneshot_runner.dart:1336-1349`), so the
  daemon records a user route switch (`session_run_orchestrator.dart:925-940`) and revalidates
  thinking (`:945-960`).
- `medium` clamps to `low` for DeepSeek V4.1 Flash (`off/low/high/max`); `max` survives. Five live
  sessions reached `route_revision 2` this way with `source=user`, `reason=turn_route`.
- No guard reports a route change between attempts; `result.json` reports only the adapter label.

## Locked Decisions and Scope

Owner decisions (2026-12-21), not reopened:

1. **Fix in the agent CLI, not the supervisor.** When `--session` is pinned and no explicit route
   flag is given, seed the resolver with the stored session route
   (`activeSessionProviderId` / `activeSessionModel`). Explicit flags still win. Keep
   `thinkingMode: null` so the daemon keeps the session's mode.
2. **No silent fallback.** If the stored route cannot be honored the turn FAILS with a clear
   message. The only automatic switch remains the existing runtime failover (another provider
   with the SAME model on a usage limit); when none is found it fails with the existing clear
   usage-limit message, whose behaviour is verified unchanged.
3. **`result.json` carries `provider_instance_id`** beside the adapter label (`provider`) as an
   additive field; its schema and docs are updated.
4. **Do not repair** the five already-drifted sessions' history.
5. **Supervisor guard (coordinator-closed from the study).** On settle, compare the new attempt's
   route (model + provider instance) with the archived previous attempt and journal
   `route_changed {taskId, attempt, from, to, routeKept}`; surface it in `status`. The route
   ends are journaled as `fromRoute`/`toRoute` (the same field names as the existing failover
   event, so one watcher rendering serves both).

Scope boundaries:

- Supervisor pinned-continue behaviour stays: no route flags are resent for an existing session.
- Runtime failover, thinking-mode selection and the five drifted sessions are out of scope.
- `--new-session` keeps the task's stored route; it is not a pinned continuation.

## Gates

### G0 — Task file and scope lock
- [x] Write this task file from the study draft with the owner decisions, the D44 size, weight,
      expected time and rationale; commit it and back the branch up to the `gitlab` remote.

### G1 — Agent CLI keeps the pinned session route
- [x] Add one resolver owner method that reads the stored session route through
      `AgentStateDatabase` + `SessionRepository.getSessionRecord` only when `--session` is pinned,
      seeds `activeSessionProviderId`/`activeSessionModel` for the dimensions the caller did not
      pass explicitly, and returns a clear failure when the stored provider or model cannot be
      honored; no implicit switch to the Home default.
- [x] Use it from the oneshot runner without growing the ratcheted
      `oneshot_runner.dart` past its allowlist entry, and keep `thinkingMode` unchanged (null
      when no flag was given).
- [x] Cover it in `agent/test/cli/model_provider_resolver_test.dart`: stored session route as
      default, explicit flag wins, stored route unavailable fails clearly.
- [x] Cover it in `agent/test/cli/run_command_test.dart`: a pinned session without flags
      dispatches a turn request carrying the session route; `--model` dispatches the override.

### G2 — `provider_instance_id` in the run result
- [x] Add the additive `provider_instance_id` field to the `result.json` artifact (and the
      `--json` stdout envelope) from the dispatched provider instance id, beside the adapter
      label, with schema/docs updated.
- [x] Extend `agent/test/cli/run_artifacts_test.dart` (or the owning artifact test) to prove the
      field is written when known and omitted when not.

### G3 — Supervisor reports an attempt-to-attempt route change
- [x] Read the attempt route (`model`, adapter `provider`, `provider_instance_id`) from
      `result.json` into the supervisor's result digest and add one shared settle owner that
      archives the attempt and journals `route_changed` with both route ends, the attempt number
      and `routeKept` when the route differs from the archived previous attempt.
- [x] Surface the last route change in `status` beside the existing route-kept verdict, for
      attached and daemon-session-followed tasks.
- [x] Add one named incident scenario to `delegate-task-supervisor/test/incident_regression_test.mjs`:
      a pinned continue strips the route flags, and a differing result route raises
      `route_changed`; the followed projection event carries `attempt`/`routeKept` and reaches
      `status`.

### G4 — Documentation
- [x] Update the owning CLI run/session route page
      (`docs/technical/sanad_cli_architecture.md` §13 plus the result envelope) with the pinned
      route rule, the failure rule, and `provider_instance_id`.
- [x] Update the supervisor route-kept note and the settle route-change guard in
      `docs/agent_engine/sanad_delegate_relay.md`.
- [x] Update `docs/llms.txt` for the task record when it moves to `done/`.

### G5 — Delivery
- [x] Analyze changed Dart files, run the three focused test files through `sanad-dev test`, run
      the supervisor suite with `node --test test/*_test.mjs` (its documented command;
      `sanad-dev test` serves Dart package roots only), and run `git diff --check`.
- [x] Merge the latest local `main`, rerun the focused tests on the committed tree, move this task
      file to `docs/plans/tasks/done/`, and back the branch up to `gitlab`.
- [x] Do not enqueue the test queue: the coordinator does.

## Acceptance Criteria

- [x] Given a pinned session whose stored route is provider P and model M, when `sanad run --session <id> "<prompt>"` runs without route flags, then the dispatched turn request carries P and M, `thinking_mode` is absent, and the session route revision does not change.
- [x] Given a pinned session and an explicit `--model` (or `--provider`), then the explicit value wins for that dimension and the other dimension still comes from the session.
- [x] Given a pinned session whose stored provider or model is unavailable, then the turn exits non-zero with a message naming the stored route and how to override it, and no turn is dispatched.
- [x] Given a turn that dispatched on provider instance P, then `result.json` carries `provider_instance_id: P` beside the adapter `provider` label.
- [x] Given a pinned continue whose result route differs from the archived previous attempt, then the journal has one `route_changed` event with both routes, the attempt number and `routeKept`, and `status` shows it.
- [x] Automated coverage proves each bullet above; `fvm dart analyze` on `agent/` and the supervisor node suite are clean.

## Definition of Done

- [x] Focused agent tests through `sanad-dev test` and the supervisor incident suite through
      `node --test` pass.
- [x] Analyzer clean on changed Dart files; `git diff --check` clean.
- [x] Owning documentation updated in the same session.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.
- [x] Branch backed up to `gitlab`; no `gh`, no push to `origin`, no test-queue enqueue.

## Review Round 2 (2026-12-21)

The first delivery left the shared settle-owner refactor uncommitted, so the branch did not contain
the G3 guard it claimed. Round 2 committed it (`52850a56`) after three corrections: `routeEnd`
omits unknown dimensions so merging a followed projection cannot erase a known adapter label; the
projection `route_changed` event carries `attempt`/`routeKept` and records the change on the task;
and the watcher incident test asserts the event shape plus the `status` line. The `result.json`
schema examples now show `provider_instance_id` (omitted when unknown), and `run_command_test.dart`
proves the `--out-dir` artifact field and the no-dispatch failure for an unavailable stored route.
