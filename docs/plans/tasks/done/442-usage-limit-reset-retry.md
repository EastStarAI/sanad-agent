---
title: "Task 442: Usage-limit reset schedules the retry at the reset"
description: "Read the validated usage-window reset from the provider response and schedule the retry, the durable provider hold, and the Client notice at that reset instead of burning 60 s retries inside a closed window."
status: "in_progress"
current_gate: "G8"
priority: "high"
issue: "EastStarAI/sanad-agent#442"
depends_on: "origin/main @ 9cbc351d (worktree base d6ffe1ac)"
file_budget: 10
---

# Task 442: Usage-limit reset schedules the retry at the reset

## Goal

A ChatGPT/Codex usage-limit 429 carries its reset in machine-readable fields
(`error.resets_at`, `error.resets_in_seconds`). The daemon reads a validated
reset, names it in the recovery notice and terminal copy, holds the provider
instance at dispatch until it, and schedules one retry at that reset — instead
of spending its retry budget at a flat 60 s cadence inside a closed window that
can last ~2 hours.

## Locked decisions and scope

- **Owner-locked (only these two).** The retry is scheduled **at the provider
  reset**, not at a short or fixed cadence; the main agent and a sub-agent take
  the same path (`AgentRunner` → `RunnerRecoveryCoordinator`), so no branch is
  tuned per caller.
- **Reset source.** On the evidenced ChatGPT/Codex usage-limit 429, prefer the
  validated usage-window reset in `error` over a shorter or zero generic
  throttle header. If a separately valid later request constraint exists,
  dispatch no earlier than that constraint and show the effective deadline.
  Elsewhere preserve today's header/prose behaviour: do not add undocumented
  root fields and do not infer other providers' body formats.
- **Field contract.** `resets_at` is epoch seconds, `resets_in_seconds` is
  seconds; explicit units only, never a magnitude guess. The valid absolute
  wins; the valid relative value is used when the absolute is absent, rejected,
  or expired.
- **Trust bound.** One named policy bound of **7 days** for this envelope.
  Non-finite, non-positive, unrepresentable and implausibly distant values are
  **rejected, not clamped**. A rejected reset is no reset: nothing is scheduled
  or held on it.
- **Skew.** Normalise to daemon UTC once. When a usable response `Date`
  indicates provider/daemon skew, compare the absolute reset in the provider
  clock domain and translate the remaining interval to daemon UTC; valid
  relative seconds are the fallback. Remaining time is recomputed on restart
  and wake, never replayed from the originally received interval.
- **No trusted reset.** A recognized `usage_limit_reached` envelope without a
  trusted reset is non-retryable (the existing `billing` class) with honest
  "reset unavailable" copy. Generic 429s, ordinary quota-related throttles and
  hard auth/billing failures are unchanged. Zero or short generic headers alone
  never make an exhausted account window temporary.
- **Durable provider hold.** The accepted UTC reset is expiring
  provider-instance state, independent of any session notice: it is restored
  before provider admission, never shortened by another session's shorter
  hint, never cleared by Stop or a route change, and enforced at actual
  dispatch even with local RPM disabled. It does not affect a different
  provider instance. Existing provider persistence and admission owners are
  reused; no pooling.
- **One canonical deadline.** The notice, the dispatch hold, and the persisted
  retry share one UTC due time. The wait is a genuinely cancelable timer with
  deterministic clock/timer injection and no retry jitter on a reset deadline.
  Stop removes the turn's scheduled retry, not the provider hold.
- **Ownership on wake.** A callback or restart checks that the same durable
  work/run still owns the wait and rechecks the deadline before claiming; an
  overdue wait is claimed once, never once per restored callback.
- **Send during a provider-reset wait.** A Send on the same provider queues
  once without waking or replacing the waiting turn. An explicit switch to an
  eligible provider may resume through existing routing, without leaving an old
  timer that can fire. Existing replay-safety and retry-budget rules are
  preserved, and no timer is promised when no safe attempt remains.
- **Client.** For the usage-window path show a localized **absolute reset
  time** (display timezone made clear): `waiting` means "retry scheduled for"
  that time, `blocked` means "limit resets at" with no promise of automatic
  continuation, and a missing or rejected reset has no fabricated deadline. The
  closed-window card has no seconds countdown. The Client must distinguish
  these paths from truthful notice data, not from generic `rate_limit +
  resume_at`, which also occurs for ordinary waits. `en`/`ar` keys only for the
  new copy (buttons are already localized at
  `runtime_notice_card.dart:185-199`).
- **No new production subsystem.** Each change lands on the owner that already
  owns the concern; no new failure enum value, no credential rotation, no
  notification/copy pipeline on the Client.
- **Out of scope (follow-up only).** Usage-card parser unification
  (`agent/lib/core/provider_usage/provider_usage_parsing.dart:32`), provider
  picker treatment of a held instance, credential pooling, quota holds for
  scheduled tasks.

## Coordinator decisions (closed)

- Trusted usage-reset bound: **7 days**, reject rather than clamp.
- The provider-instance hold is **durable**, independent of a session notice
  and enforced at dispatch even with RPM 0.
- The closed-window card shows a **localized absolute reset time**, with no
  seconds countdown.
- There is **no** "owner accepted no ceiling" claim; only retry-at-reset and
  sub-agent parity are owner-locked.
- **G6 narrowed** to statements the change makes stale; no taxonomy/budget-table
  rewrite and no retrospective plan rewrite.
- **No new production subsystem.**

## Gates

### G0 — Discovery (recorded in study)
- [x] Read `agent/AGENTS.md`, `agent/lib/engine/runtime/AGENTS.md`,
      `client/AGENTS.md`, the adapters and admission owners read below.
- [x] Source anchors refreshed at record time: this branch's base is
      `d6ffe1ac`; the critique's anchors are `origin/main @ 9cbc351d`.

### G1 — Task record and draft PR
- [x] Commit this file as `docs/plans/tasks/442-usage-limit-reset-retry.md` on
      `fix/442-usage-limit-reset-retry`.
- [x] Open a **draft** PR that closes #442 so CI runs on every push.

### G2 — Validated reset parser (adapter HTTP exception owner)
- [x] One validated usage-window reset on `LlmHttpException`: read
      `error.resets_at` (epoch seconds) and `error.resets_in_seconds` (seconds)
      from the recognized `usage_limit_reached` envelope, bound 7 days,
      absolute-then-relative, rejected-not-clamped, provider-clock skew handled
      through a usable response `Date`.
- [x] Precedence: the validated usage-window reset beats a shorter or zero
      generic header; if a separately valid later constraint exists, keep the
      later one. Existing header/prose sources and every other body shape stay
      byte-identical.
- [x] Insert after the full header block (`llm_http_exception.dart:141-150`)
      and before prose (`:152`), except the scoped Codex precedence above.
- [x] Red-first tests in `agent/test/engine/adapters/llm_http_exception_test.dart`
      with `now = epoch(1794611691 - 6593)` for the verbatim fixture, separate
      conflicting-value fixtures for source precedence, shorter/zero header plus
      valid Codex reset, invalid/expired absolute with valid relative,
      invalid-only (zero, negative, non-finite, overflow, over bound), untouched
      existing header/prose cases, ordinary 429 vs known usage wall.
- [x] Record which checks fail on the baseline, then rerun green.
      Baseline: `resolveUsageWindowReset` missing and every usage-window
      assertion red (`null`/60 s); after the fix 21/21 green.

### G3 — Classification and honest unavailable copy
- [x] `runtime_failure_reason.dart`: a recognized `usage_limit_reached` wall
      with a trusted reset stays `rateLimit`; without one it is non-retryable
      `billing`. Generic 429s and ordinary quota-related throttles unchanged.
      No new enum value.
- [x] Honest "reset unavailable" copy for that wall; no fabricated deadline.
- [x] Red-first tests in
      `agent/test/core/provider_runtime/runtime_failure_reason_test.dart` and
      the notice copy assertion in
      `agent/test/engine/runtime/runner_recovery_coordinator_test.dart`.
      (59 classifier tests and 10 coordinator tests green.)

### G4 — Durable provider-instance hold enforced at dispatch
- [x] The accepted UTC reset is expiring provider-instance state owned by the
      provider runtime, persisted in the shared agent-state database next to
      the provider tables, restored before admission (no notice needed), never
      shortened by another session's shorter hint, never cleared by Stop or a
      route change.
- [x] Enforced at actual dispatch in `RateLimitedLLMAdapter._acquire` before the
      RPM-0 short-circuit, cancelable, scoped to the instance; a run waiting
      behind the hold surfaces the provider reset, not a fabricated local RPM
      delay.
- [x] Red-first tests: session A learns the reset, session B at RPM 0 cannot
      dispatch before it (including after stopping A and reconstructing the
      runtime), a different instance can, B dispatches at/after expiry, with a
      counting upstream adapter and a fake clock; the V2 review re-check widened
      this to the real turn dispatch path described below.
- [x] Wired-boundary lifecycle evidence in
      `agent/test/engine/runtime/usage_window_lifecycle_test.dart`, driving the
      production `AgentRuntimeService.adapterForTurn` -> `RateLimitedLLMAdapter`
      path over the durable hold repository, recovery service and coordinator.
      The original turn's first attempt fails through that dispatch path and is
      handed to the coordinator; reset-minus-one-tick dispatch from another
      session on the same instance makes zero upstream calls; after the wake at
      reset the test dispatches that same turn's retry once through the same
      production admission path, with one durable wake claim and no second
      claim. Baseline failures recorded at the reviewed head `432e7ea8`: the
      scheduled message still carried relative seconds and the streaming
      terminal notice was `waiting`. (6 wired lifecycle tests green.)

### G5 — One deadline: cancelable retry wait, ownership on wake, Send semantics
- [x] The notice, the dispatch hold, and the persisted retry share one UTC due
      time; the wait is a genuinely cancelable timer with injectable clock/timer
      and no jitter on a reset deadline.
- [x] Callback and restart paths check durable work/run ownership and recheck
      the deadline before claiming; overdue is claimed once.
- [x] A same-provider Send during a provider-reset wait queues once without
      waking the waiting turn; an explicit provider switch resumes through
      existing routing and leaves no timer that can fire. The wired test drives
      real queue insertion and the real route-switch handler plus abort; the
      production runner's resumed-turn loop itself is follow-up (see below).
- [x] Terminal usage-limit notice keeps only a trusted deadline, including when
      replay is unsafe; fallback time is never labelled as a provider reset.
- [x] Wired-boundary tests in
      `agent/test/engine/runtime/usage_window_lifecycle_test.dart` with an
      injected UTC clock, recorded timers and persisted state. These tests
      prove the dispatch/admission, claim and routing bridges; they do not drive
      the production `AgentRunner` resume loop (see follow-up):
      - the turn's first attempt fails through production
        `AgentRuntimeService.adapterForTurn` -> `RateLimitedLLMAdapter`; after
        the coordinator wake returns, the test dispatches that turn's retry once
        through the same production admission path (reset-minus-one-tick
        dispatch stays at zero upstream calls; one eligible call at reset);
      - matching persisted, active and hold due times, including the moment
        another session extends the hold: the live waiting notice's visible and
        persisted `resume_at` move to the extended instant immediately while the
        old timer is still pending, and only matching-provider waits are updated;
      - Stop before the deadline; a daemon restart restored from durable state
        where another run's durable ownership refuses the restored wake, the
        owner claims once through the real repository `claimOwnedAutomaticRetry`
        compare-and-set, the test then dispatches the waiting turn's retry once
        through a restarted runtime, and no stale or second claim occurs;
      - a real `SessionQueueCoordinator.enqueue` of a same-provider automatic
        Send queues exactly one request and schedules no wake, while a real
        `SessionRecoverySendRouter.routeSend` explicit switch rewrites the
        session route, aborts the real wait to wake the turn once, and the
        resumed retry runs on the new provider only (dispatched by the test);
      - a terminal blocked notice after streaming started with no timer.
      (6 wired lifecycle tests green; baseline failures recorded at `432e7ea8`.)
- [x] Unit-boundary coverage that the wired suite complements: restored
      callback binding (a stale callback bound to a replaced run never claims;
      an overdue wait is claimed once by its durable owner), restored hold
      extension publication, and immediate live-wait publication on hold
      extension in
      `agent/test/core/provider_runtime/runtime_recovery_service_test.dart` and
      `agent/test/engine/runtime/runner_recovery_coordinator_test.dart`, the
      Send predicate matrix in
      `agent/test/interfaces/runtime/session_recovery_send_router_test.dart`,
      and parser skew/sub-resolution/overflow/conflicting-header plus
      status-scoped envelope fixtures in
      `agent/test/engine/adapters/llm_http_exception_test.dart`.
      (18 coordinator + 36 recovery-service + 4 recovery-send-router + 24 parser
      tests green. The recovery-Send routing moved out of
      `session_run_orchestrator` into `session_recovery_send_router.dart`,
      which is the Send guard's owner.)

### G6 — Client closed-window card (narrowed docs)
- [x] Truthful notice datum lets the Client distinguish a usage-reset wait
      from an ordinary wait; daemon projection, persistence, and the Client DTO
      agree.
- [x] Localized absolute reset time in the display timezone: "retry scheduled
      for" (`waiting`) and "limit resets at" (`blocked`); no seconds ticker or
      countdown copy for the closed-window card; ordinary short-throttle
      countdowns unchanged; rejected reset renders no deadline.
- [x] New `en`/`ar` keys only; `fvm flutter gen-l10n`; no Arabic literal in
      Dart sources. New widget test, run red first, covering scheduled, blocked,
      missing-reset and ordinary retry rendering. (4 widget tests green,
      `fvm flutter analyze` clean.)

### G7 — Documentation and contracts
- [x] Short runtime/protocol note on trustworthy reset sources, the durable
      provider wait/hold, and `waiting` versus `blocked` in the owning
      contract (`agent/lib/engine/runtime/AGENTS.md` or the nearest owner) and
      `docs/technical/communication_protocols.md`.
- [x] Update `docs/technical/agent_runtime.md` only where a statement directly
      contradicts the shipped behaviour. (No statement contradicts the shipped
      behaviour; left unchanged.)
- [x] Change an `AGENTS.md` only when its invariant changes; `graphify update .`
      after the code settles.

### G8 — Delivery
- [x] Merge the latest `origin/main` (never rebase), resolve conflicts, rerun
      each changed test file one per process, the file-size ratchet guard, and
      `fvm dart analyze` / `fvm flutter analyze` on the touched packages.
- [x] Push and mark the draft PR ready.

## Acceptance Criteria

- [-] Given the verbatim `usage_limit_reached` fixture and
      `now = epoch(1794611691 - 6593)`, when the reset resolves, then it is
      ~6,593 s, a shorter/zero throttle header does not override it, and a
      separately valid later constraint yields the later deadline.
- [-] Given a valid absolute and conflicting relative value, when resolved, the
      absolute wins; given an expired or invalid absolute with a valid
      relative, the relative wins; given only invalid values (zero, negative,
      non-finite, overflow, over the 7-day bound), no reset exists.
- [-] Given the provider clock differs from the daemon clock, when a usable
      response `Date` exists, then the remaining interval is translated into
      daemon UTC instead of comparing clocks raw.
- [-] Given a non-JSON, unrelated, or ordinary-429 body, when resolved, then
      every existing result is unchanged.
- [-] Given a recognized `usage_limit_reached` wall, when it carries a trusted
      reset it classifies `rateLimit`; when it does not, it is non-retryable
      `billing` with "reset unavailable" copy and no fabricated deadline.
- [x] Given session A learned a reset, when session B on the same instance
      dispatches at RPM 0 before it (including after stopping A and rebuilding
      the runtime), then no upstream call is made; a different instance is
      unaffected; at/after expiry B dispatches.
- [x] Given a 6,593 s reset, when the turn runs, then exactly one upstream call
      happens through reset minus one tick and exactly one eligible call at
      reset, with matching persisted and visible deadline.
- [x] Given the deadline passed while the daemon was down, when recovery runs,
      then the overdue wait is claimed once and stays owned by the same run.
- [x] Given a same-provider Send during the wait, then the message queues once
      and the waiting turn is not woken; an explicit switch resumes through
      existing routing with no leftover timer.
- [x] Given a usage-window notice, when the Client card renders, then it shows
      the localized absolute reset time with the waiting/blocked distinction
      and no seconds ticker; a rejected reset renders no deadline.
- [x] `fvm dart analyze`, `fvm flutter analyze`, l10n generation, the file-size
      ratchet guard, and every changed test file pass.

## Definition of Done

- [x] `cd agent && set -o pipefail; fvm dart test test/engine/adapters/llm_http_exception_test.dart 2>&1 | tail -5`
      (24 tests)
- [x] `cd agent && set -o pipefail; fvm dart test test/core/provider_runtime/runtime_failure_reason_test.dart 2>&1 | tail -5`
      (60 tests)
- [x] `cd agent && set -o pipefail; fvm dart test test/core/provider_runtime/provider_rate_limiter_test.dart 2>&1 | tail -5`
      (18 tests, 1 skipped)
- [x] `cd agent && set -o pipefail; fvm dart test test/engine/runtime/runner_recovery_coordinator_test.dart 2>&1 | tail -5`
      (18 tests)
- [x] `cd agent && set -o pipefail; fvm dart test test/core/provider_runtime/runtime_recovery_service_test.dart 2>&1 | tail -5`
      (36 tests)
- [x] `cd agent && set -o pipefail; fvm dart test test/interfaces/runtime/session_recovery_send_router_test.dart 2>&1 | tail -5`
      (4 tests)
- [x] `cd agent && set -o pipefail; fvm dart test test/engine/agent_runner_test.dart 2>&1 | tail -5`
      (81 tests; the retry-resolution seam migrated to
      `LlmHttpException.resolveRetryHint` and the file was rerun green in the
      re-check 1 pass)
- [x] `cd agent && set -o pipefail; fvm dart test test/cli/runtime_retry_state_test.dart 2>&1 | tail -5`
      (2 tests)
- [x] `cd agent && set -o pipefail; fvm dart test test/interfaces/interfaces_test.dart 2>&1 | tail -5`
      (83 tests)
- [x] `cd agent && set -o pipefail; fvm dart test test/engine/adapters/rate_limited_llm_adapter_test.dart 2>&1 | tail -5`
      (2 tests)
- [x] `cd agent && set -o pipefail; fvm dart test test/guards/file_size_ratchet_guard_test.dart 2>&1 | tail -5`
      (4 tests)
- [x] `cd agent && set -o pipefail; fvm dart test test/engine/runtime/usage_window_lifecycle_test.dart 2>&1 | tail -5`
      (6 wired lifecycle tests)
- [x] `cd agent && set -o pipefail; fvm dart test test/core/provider_runtime/provider_hold_admission_test.dart 2>&1 | tail -5`
      (2 tests)
- [x] `cd client && fvm flutter gen-l10n && fvm flutter analyze`
- [x] `cd client && set -o pipefail; fvm flutter test test/features/conversations/presentation/widgets/conversation_input/runtime_notice_card_test.dart 2>&1 | tail -5`
      (5 tests)
- [x] `cd agent && fvm dart analyze`
- [x] No `lib/` file crosses the 1000-line ratchet and no allowlist entry is
      added or raised; no new production subsystem. (The recovery-Send routing
      moved out of the orchestrator into `session_recovery_send_router.dart`,
      which brings the allowlisted orchestrator from 1452 down to 1390; the
      retry-wait/restored-wake ownership moved out of
      `runtime_recovery_service.dart` into `recovery_resume_scheduler.dart`,
      and the default notice copy/action policy into `recovery_notice_copy.dart`,
      keeping the service at 930 lines.)
- [x] Owning documentation updated in the same change; `graphify update .` run.

## Follow-up (not proven by this task)

- The production resume-to-runner wiring is not driven end-to-end here: the
  lifecycle suite dispatches the waiting turn's retry through production
  admission after the coordinator wake, and records restored wakes through a
  handler stub, instead of running the production `AgentRunner` resume handler
  and its own retry loop. Driving that end-to-end remains a follow-up.

> Archived before the closed-gates guard. Items marked `[-]` were not ticked when this file was
> archived; the mark records that, not that they were done.
