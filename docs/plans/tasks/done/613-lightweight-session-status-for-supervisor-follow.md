---
title: "Lightweight session status for supervisor follow"
status: complete
current_gate: closed
remaining: "none"
---

# 613 — Lightweight session status for supervisor follow

## Goal

Replace the supervisor follow loop's full-history `session show` probe with a bounded, whole-session `get_session_status` query, exponential follow backoff (30s → 60s → 120s capped, reset on activity/transition/retry, base cadence while unreadable), and quiet FINE logging for anonymous read-only probes, while keeping completion/pending-question/blocked detection prompt and preserving the existing CLI/supervisor observation contracts.

## Baseline at `main` `1129e22a`

- `DEFAULT_FOLLOW_POLL_MS = 30_000` and `followPolicy`/handshake expose only `pollMs`, `deadlineMs`, `lostAfterPolls`, `unreadableGraceMs`, `probeTimeoutMs` (`.agents/skills/delegate-task-supervisor/scripts/supervisor-follow.mjs`).
- `beginFollow` probes once immediately and `startFollowTimer` uses a repeating `setInterval` at a fixed interval (`.agents/skills/delegate-task-supervisor/scripts/supervisor-worker/follower.mjs`).
- Every poll spawns `sanad session show <id> --json`; `SessionShowCommand` always calls `getSessionHistory` even in default `--json` bounded mode (`agent/lib/cli/runner/commands/session/show_command.dart`), and `session retry`'s pre-check also calls `getSessionHistory` (`retry_command.dart`).
- Daemon `get_session_history` reads a durable page through `SessionMessageRepository.getPersistedMessagePage`, projects it through `SessionHistoryProjector`, and serializes the full `messages` array (`SessionQueryHandler._buildHistoryEnvelope`).
- `LocalGatewayCliClient` (1247 lines, allowlisted at 1247) owns the session query methods; the file-size ratchet forbids growth.
- Each anonymous local probe socket/command/response currently emits five INFO lines (`LocalDaemonServerPlatform._acceptClient` connected/register_success, `SanadGatewayBehavior.handleIncomingCommand` Received execute_command, `_sendAgentEventToSocket` Sending device_event, disconnect). `tool_permission_response` has an INFO logging expectation (`authenticated_command_origin_test.dart`).
- A prior read-only study exists outside the repository; this plan keeps only source-neutral design decisions and creates no shared `.sanad-evidence` row.

## Locked decisions and scope

1. **Lightweight command/event:** canonical command `get_session_status` and response event `session_status`; session-scoped in `CanonicalCommandTranslator`; dispatch in `SanadProtocolBridge` to a new cohesive handler owner under `handlers/session_status/`. No messages array, no `getPersistedMessagePage`, no `SessionHistoryProjector` call.
2. **Bounded status payload:** when known, the session's identity/route/timestamps via the existing session payload builder, plus `execution_snapshot`, `in_flight`, `runtime_notice` (when present), `pending_permission_request`, whole-session `summary`/`message_count`, and latest `compaction` (`compaction_id`, `status`, `trigger`) when present. Unknown sessions omit identity (`title`/`created_at`) so the CLI keeps returning `session_not_found`.
3. **Whole-session summary owner:** `SessionMessageRepository`/`SessionManager` expose a whole-session projected-count owner mirroring `SessionShowCommand._summarizeMessages` rules, including embedded steered `user_message` rows, reasoning/thought, tool_use/tool_result, and final_answer, plus the projected terminal assistant classification. Latest compaction selection matches `_latestCompaction` semantics over visible lifecycle rows.
4. **CLI session-query extraction:** the session query family (`getSessions`, `getSessionHistory`, new `getSessionStatus`) moves into a cohesive mixin/owner; `local_gateway_cli_client.dart` stays at or below its 1247-line allowlist and the allowlist entry is lowered to the new count (never raised).
5. **Fallback once per process:** a status query that answers with an unknown/unsupported error code, or times out without a response on an otherwise live connection (old daemon), falls back to `getSessionHistory` and remembers the unsupported state for the rest of the process. Real transport failures are not masked.
6. **CLI consumers:** `session show` default uses `getSessionStatus` with zero `getSessionHistory` calls; `--include-messages` remains the explicit history path; `session retry`'s pre-check uses status/fallback so healthy/default probes make zero history calls.
7. **Follow backoff:** base `pollMs` remains 30s; handshake/policy adds `maxPollMs` default 120s (`--follow-poll-max-ms`); pure `nextFollowPollMs` grows 30→60→120s capped, resets on activity/transition/retry, and returns base cadence while unreadable. The follower uses a one-shot `setTimeout` chain and persists `idlePolls`, `nextPollAt`, `nextPollMs`, and `maxPollMs`; views expose the next-poll/backoff state. Idle poll count per hour drops from ~120 to ~32 (including the immediate probe, 121→32 on a fixed 3600s window).
8. **Quiet probes:** anonymous ephemeral local socket connect/register/disconnect logs at FINE; hello-identified client lifecycle keeps one concise INFO connect and one disconnect line; read-only probe commands (`get_session_status`, `get_session_history`, `session.stream_state`, `get_sessions`) log at FINE while mutating commands stay INFO (preserving the `tool_permission_response` INFO expectation); status/history responses log at FINE. Persisted/runtime semantics are unchanged.
9. **Tracked plan:** this file is the single source of truth; implementation follows ordered gates G1–G6, each closed by focused red-before/green-after evidence, plan checkbox updates, commit, and push.
10. **Follow-ups only (out of scope):** a supervisor retry re-attach transport (`sanad run --attach` / streaming re-attach) and switching `session stop`/`session steer`/oneshot pre-checks to status remain listed follow-ups, not implemented in #613.

Out of scope:

- No new streaming subscription protocol or push transport for follow.
- No change to `get_session_history` full-history contract and no change to stop/steer/oneshot pre-check commands.
- No new capability flag or schema migration; protocol addition is additive and forward-compatible.
- No client/UI localization or Flutter changes.

## Execution gates

### G0 — Plan intake

- [x] Create this tracked plan with goal, baseline, locked decisions, ordered gates, acceptance criteria, DoD, and explicit follow-ups; plan number 613 is free on `main` and open PRs.
- [x] Confirm the worktree branch and baseline; record any drift.

### G1 — Protocol, daemon status owner, whole-session counts/compaction

- [x] Add `CanonicalEventTypes.getSessionStatus` / `sessionStatus`, session-scoped translator entry, and bridge dispatch to the new status handler.
- [x] Add cohesive `handlers/session_status/` owner (plus shared runtime-projection helper used by history and status so pending request/notice/snapshot/session payload lookups are not duplicated); never call `getPersistedMessagePage` or `SessionHistoryProjector`; keep `session_query_handler.dart` within the 1000-line limit.
- [x] Add `SessionMessageRepository`/`SessionManager` whole-session summary owner mirroring `_summarizeMessages` projected counts (including embedded steered rows, reasoning/thought, tool use/result, terminal final answer) and latest-compaction selection matching `_latestCompaction`; unknown session omits identity.
- [x] Add failing-first daemon tests for bounded status payload/no messages/no page/projector, whole-session counts incl. steer/thought/reasoning/tool/final, compaction parity (including multiple/placement/unknown), pending question/blocked/retrying/durable notice preservation, and bridge routing; capture red-before lines.
- [x] Update owning gateway contract/doc sections for the new command/event and handler ownership; run bounded analyzer and focused tests.

### G2 — CLI session-query extraction, ratchet, fallback, show/retry

- [x] Extract session query methods into a cohesive mixin/owner and add `getSessionStatus` with once-per-process fallback to `getSessionHistory` on unknown/unsupported response or no-response timeout; lower the `local_gateway_cli_client.dart` allowlist entry to the actual line count (never raise) and keep `file_size_ratchet_guard_test.dart` green.
- [x] Switch `session show` default to `getSessionStatus` (zero history calls), keep `--include-messages` on history, read status `summary`/`message_count`/`compaction` (one rendering path for both shapes), and switch `session retry` pre-check to status while preserving typed failure codes/exit codes.
- [x] Update CLI fakes and fake gateway/AOT smoke fixtures for status; add failing-first CLI/client tests proving default show zero history, include-messages history, retry pre-check zero history, typed timeout/unsupported fallback once per process, and existing show/retry behavior parity; capture red-before lines.
- [x] Update CLI architecture and protocol docs for status default/fallback/retry path; run bounded analyzer and focused suites.

### G3 — Supervisor follow backoff and policy handshake

- [x] Add `DEFAULT_FOLLOW_MAX_POLL_MS`, `maxPollMs` in `followPolicy`/handshake, `--follow-poll-max-ms` wiring (start and worker context/Windows args), pure `nextFollowPollMs` (30→60→120s cap, reset, base cadence while unreadable), and help/usage text.
- [x] Replace follower `setInterval` with a one-shot timer chain, persist `idlePolls`/`nextPollAt`/`nextPollMs`/`maxPollMs`, compute snapshot activity fingerprint to reset on change/transition/retry, keep base cadence while unreadable, and expose persisted state in views.
- [x] Add failing-first pure backoff/policy tests and compressed follow-boundary tests proving growing idle gaps/fewer polls per window, persisted next-poll state, and prompt pending-question/blocked/completion detection; capture red-before lines; update handshake assertions and compressed test args.
- [x] Update delegate relay and supervisor skill docs; run node tests and bounded verification.

### G4 — Quiet FINE logging for anonymous probe lifecycle and read-only commands

- [x] Move anonymous local socket connect/register/disconnect to FINE; emit one concise INFO connect and one disconnect only for `client.hello`-identified sockets; move read-only probe commands (`get_session_status`, `get_session_history`, `session.stream_state`, `get_sessions`) to FINE while mutating commands remain INFO (`tool_permission_response` expectation preserved); move `session_status`/`session_history` response logs to FINE in both send paths.
- [x] Add failing-first log-capture tests proving an anonymous status probe emits zero INFO connect/register/command/response/disconnect records, hello-identified client lifecycle keeps one concise connect/disconnect, and mutating command remains INFO; capture red-before lines.
- [x] Update owning gateway logging contract and protocol docs; run focused tests.

### G5 — Documentation, verification, plan closure, draft PR body

- [x] Update `docs/technical/communication_protocols.md`, `docs/technical/sanad_cli_architecture.md`, `docs/technical/agent_runtime.md`, `docs/agent_engine/sanad_delegate_relay.md`, `.agents/skills/delegate-task-supervisor/SKILL.md`, `docs/qa_maintenance/cli_session_observability_intervention_qa.md`, `docs/llms.txt` (if a new guide/entry is needed), and owning `AGENTS.md` contracts where laws changed.
- [x] Run bounded `fvm dart analyze` in `agent/`, focused/full required Agent suites, ratchet guard, supervisor node tests, and required gateway/CLI tests; keep bounded output preserving exit status.
- [x] Tick every gate checkbox, update Current status, commit without attribution lines, push branch, confirm draft PR body uses `Closes #613`, and record PR URL, per-gate SHAs, red-before lines, and gate outcomes.

### G6 — Review fixes (review-617)

- [x] Finding 1 — Status never bulk-loads decoded messages: compute whole-session counts with a narrow aggregate/bounded cursor retaining only classification fields and lookahead, resolve compaction via narrow anchor lookups, and add a long-session regression proving status performs no bulk message decode (not merely that the response omits `messages`).
- [x] Finding 2 — Check whether `main` (`1129e22a`, `setInterval` follower) also loses active follows on supervisor process restart; if pre-existing, record it under Follow-ups and do not implement it here (only fix minimally if this PR made it worse). Decision: verified pre-existing on `main` (`context.mjs` rebuilds the manifest from queued tasks; the in-memory `setInterval` follower has no startup recovery and `nextPollAt` is not read before the first tick), recorded under Follow-ups, not implemented.
- [x] Finding 3 — Whole-session `message_count` includes the visible synthetic history rows (compaction lifecycle, fork marker, auto-failover notices) with the same inclusion rules as history, without building their payloads; compare the complete summary against history in a fixture containing those rows, not only per-type counters.
- [x] Finding 4 — Use one probe budget covering CLI startup, status detection, and history fallback so the legacy history read keeps its allowance; add a silent-old-daemon fixture test for one supervisor-style probe including a history reply near the budget.
- [x] Finding 5 — Apply PR labels `type/performance`, `comp/agent`, `comp/tools` (if it fits the supervisor skill), and the appropriate `size/*` with `gh` (applied `type/performance`, `comp/agent`, `comp/tools`, `size/large`).

### G7 — Re-check fix

- [x] Keep a responsive current daemon on the status path after slow CLI startup: while the outer probe budget is live an unknown daemon always gets a small positive status window, fallback to history happens only on existing unsupported/no-response signals using the remaining budget, and an already-spent outer budget returns a timeout instead of forcing history; add a red-first responsive-current-daemon slow-startup test proving status with zero history, keep the silent-old-daemon near-budget test, and cover the spent-budget timeout.

## Shared invariants

- **Bounded status:** `get_session_status` never loads a history page, projects history rows, bulk-decodes/retains active message rows, or returns `messages`; counts come from a narrow streaming SQL classification scan and compaction visibility from narrow active-row anchor lookups (streaming fingerprint fallback only for relocated anchors). Its payload is bounded to identity/route/timestamps, snapshot, in-flight, notice, pending request, whole-session summary/count, visible compaction count, and latest compaction.
- **Parity:** whole-session summary typed counters match `_summarizeMessages` rules (including steered embedded user rows and terminal final answers); `message_count` includes visible synthetic history rows (compaction lifecycle, fork marker, automatic-failover notices) with the same inclusion rules as history, excluding manual route transitions; latest compaction matches `_latestCompaction` selection; unknown session omits identity.
- **No default history poll:** `session show` default and `session retry` pre-check issue zero `get_session_history` commands on a current daemon; only `--include-messages` requests history; version-skew fallback happens once per process and never masks transport failures.
- **Probe budget:** one CLI probe budgets process startup, status detection, and history fallback together from process entry inside `min(connectTimeout + requestTimeout, 19s)`; status detection consumes only what remains after reserving the legacy history request allowance, and while the outer budget is live an unknown daemon always gets a small positive status window so a responsive current daemon stays on status after slow startup; fallback uses the remaining budget only on existing unsupported/no-response signals, a spent outer budget returns a timeout instead of forcing history, and explicit timeouts retain their caller-supplied behavior.
- **Ratchet:** `local_gateway_cli_client.dart` shrinks and its allowlist number is lowered in the same PR; no non-generated `lib/` file exceeds 1000 lines.
- **Backoff/reset/promptness:** idle follow cadence grows 30→60→120s capped, resets to base on activity/transition/retry, stays base while unreadable, and detects pending question/blocked/completion at the follow boundary; policy is handshake-reported and persisted.
- **Quiet probes:** anonymous read-only status probes emit zero INFO connect/register/command/response/disconnect records; hello-identified lifecycle keeps concise INFO lines; mutating commands remain INFO.
- **DoD:** tests are failing-first with captured red-before lines, docs/contracts update in the same session, no attribution lines, commits pushed per gate, and final draft PR uses `Closes #613`.

## Acceptance criteria

- [x] `get_session_status` answers a bounded `session_status` payload with no `messages`, never calls `getPersistedMessagePage` or `SessionHistoryProjector`, preserves pending/notice/snapshot/route/timestamp fields, omits identity for unknown sessions, and returns whole-session `summary`/`message_count` plus latest compaction matching existing `session show` semantics.
- [x] CLI default `session show` calls `getSessionStatus` with zero history calls; `--include-messages` uses history; `session retry` pre-check makes zero history calls on a current daemon; fallback to history occurs once per process on unknown/unsupported response or no-response timeout without masking transport failures.
- [x] Session query extraction lowers `local_gateway_cli_client.dart`'s allowlist entry and ratchet guard stays green.
- [x] Follow policy exposes `maxPollMs`; pure `nextFollowPollMs` yields 30→60→120s cap, resets on activity/transition/retry, and uses base cadence while unreadable; follower uses one-shot timers and persists idle/next-poll state; compressed tests prove fewer polls than fixed 30s and prompt pending/blocked/completion detection.
- [x] Anonymous status probe produces zero INFO connect/register/command/response/disconnect logs; hello-identified client lifecycle keeps concise INFO connect/disconnect; mutating commands remain INFO (including `tool_permission_response`).
- [x] All gates have red-before/green-after evidence; analyzer, focused required suites, ratchet, and supervisor node tests pass; docs/contracts updated; commits pushed per gate; draft PR body uses `Closes #613`; follow-ups (`run --attach` re-attach and stop/steer pre-checks) remain listed.
- [x] Review-617 findings 1, 3, and 4 are fixed with red-before/green-after tests: status counts use a narrow streaming scan with no bulk decode, `message_count` includes visible synthetic rows matching history, and one CLI probe budgets startup/status/history under the supervisor cap; finding 2 is verified pre-existing on `main` as a recorded follow-up; PR labels applied.

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/`; focused/full required Node and Dart suites green with bounded output preserving exit status.
- [x] Failing-first tests captured red before each implementation gate and green after; no file-size ratchet bound raised.
- [x] Owning docs/contracts updated in this session: `agent/lib/interfaces/platforms/sanad_gateway/AGENTS.md` (status projection and logging), `docs/technical/communication_protocols.md`, `docs/technical/sanad_cli_architecture.md`, `docs/technical/agent_runtime.md`, `docs/agent_engine/sanad_delegate_relay.md`, `.agents/skills/delegate-task-supervisor/SKILL.md`, `docs/qa_maintenance/cli_session_observability_intervention_qa.md`, `docs/llms.txt` as needed, plus relevant `AGENTS.md` statements only where laws change.
- [x] Commits use `Sanad Agent <sanad-agent@eaststarai.com>` with no attribution lines; no secrets, absolute paths in tracked files, or private infrastructure.
- [x] Draft PR stays draft with title `perf(agent,supervisor): lightweight session status for supervisor follow`; body switches to `Closes #613` only after every gate is ticked; final report lists PR URL, per-gate SHAs, red-before lines, gate outcomes, and follow-ups.

## Delivery record

- Draft PR: https://github.com/EastStarAI/sanad-agent/pull/617 — title `perf(agent,supervisor): lightweight session status for supervisor follow`, body `Closes #613` after G5 closure.
- Per-gate commits (pushed to `perf/613-supervisor-follow-light`):
  - G0: `2195f119cfc99562a34498c0e1c35578f2e6f62c`
  - G1: `21ca27d59ef3fe1834f919e3a7a56b63776fbcd2`
  - G2: `96ec6759`
  - G3: `022d718d`
  - G4: `403ecdf1`
  - G5: `674c2e8f1c67f90168c89b8fb7138465fd667285`
  - G6: `5c96adce08750cac999266f623d86fbde313f45a`
  - G7: this closure commit (recorded in the final report).
- Red-before evidence:
  - G1: failing-first `session_status_projection_test.dart` did not compile against absent `CanonicalEventTypes.getSessionStatus`, `SessionStatusHandler`, whole-session summary, and compaction anchor APIs.
  - G2: `local_gateway_cli_client_test.dart` failed loading on missing `getSessionStatus`/`resetSessionStatusFallbackForTesting`; `session_command_test.dart` failed default `session show` bounded-status/zero-history and retry pre-check cases; ratchet guard failed while the allowlist remained `1247`.
  - G3: `SyntaxError: The requested module '../scripts/supervisor-follow.mjs' does not provide an export named 'DEFAULT_FOLLOW_MAX_POLL_MS'`; follow handshake assertion failed with `actual: undefined, expected: 320`.
  - G4: anonymous probe log-capture test failed with `Expected: empty` against server INFO connect/register/command/response/disconnect records; hello lifecycle INFO count assertion failed.
  - G6: long-session status failed with `type 'String' is not a subtype of type 'List<dynamic>?' in type cast` through `MessageHistoryIdentity.fromRow`/`getPersistedMessages`/`projectStatusHistory`; synthetic summary fixture failed with `Expected: message_count 7, Actual: 3` and compaction parity with `Expected: 8, Actual: 5`; silent old-daemon probe failed `Expected: not null, Actual: <null>` (`silent status detection must leave room to begin history inside one supervisor probe budget`).
  - G7: responsive current daemon after slow startup failed `Expected: not null, Actual: <null>` (`slow startup must still let a responsive current daemon answer status`); spent-budget case also sent history instead of returning a timeout.
- Gate outcomes: G0 plan/PR opened; G1 bounded status owner and counts/compaction tests green; G2 CLI default/fallback/ratchet tests green (`local_gateway_cli_client.dart` lowered `1247 → 1222`); G3 one-shot backoff/handshake/persisted views tests green; G4 quiet probe logging tests green; G5 docs/contracts updated, `fvm dart analyze` clean, focused required Agent suites (215 passed, 1 optional AOT skip), ratchet guard (4 passed), and supervisor node suite (152 passed) green; G6 review-617 findings 1/3/4 fixed (narrow streaming summary and compaction lookups, synthetic-row `message_count` parity, shared startup/status/history probe budget), finding 2 verified pre-existing on `main` `1129e22a` and kept as follow-up, finding 5 labels applied (`type/performance`, `comp/agent`, `comp/tools`, `size/large`); G6 verified clean; G7 re-check fixed slow-startup current-daemon status routing (small positive status window while outer budget live, remaining-budget fallback only on unsupported/no-response, spent-budget timeout instead of forced history), kept silent-old-daemon near-budget parity, added responsive-current-daemon and spent-budget tests, and updated the owning docs/contracts; `fvm dart analyze` clean, `local_gateway_cli_client_test.dart` and `session_status_projection_test.dart` passed separately, and `git diff --check` clean.
- Follow-ups (out of scope): `sanad run --attach` streaming re-attach transport; switching `session stop`, `session steer`, and oneshot pre-checks to bounded status; supervisor process restart recovery for active follows (pre-existing on `main` at `1129e22a`: `context.mjs` rebuilds the manifest from queued tasks and the in-memory `setInterval` follower keeps no startup recovery, so this PR does not worsen it).

## Current status

Current gate: **closed** — G0–G7 complete. All acceptance criteria and Definition of Done items are ticked; review-617 findings 1, 3, and 4 are fixed, finding 2 is verified pre-existing on `main` as a recorded follow-up, finding 5 labels are applied, and the G7 re-check fix keeps responsive current daemons on status after slow startup while spending the outer budget as a timeout instead of forcing history. Follow-ups remain the `sanad run --attach` re-attach transport, switching `session stop`/`session steer`/oneshot pre-checks to bounded status, and supervisor process restart recovery for active follows.
