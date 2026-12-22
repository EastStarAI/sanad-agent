---
title: "Task 662: Session Show and List Resource Visibility"
description: "Expose persisted context share in `sanad session show --json`, expose live-with-cache provider account usage limits (or explicit unsupported/not_fetched) through `session show` and a dedicated `sanad providers usage` command, and make session list paginate and look up an arbitrary session id."
status: "done"
current_gate: "G5 complete"
priority: "high"
depends_on: "Task 55 (provider account usage limits), Task 173 (OpenCode Go usage), Task 613 (bounded session status)"
file_budget: 30
---

# Task 662: Session Show and List Resource Visibility

## Goal

A coordinator managing agent resources from the CLI can:
1. read a session's **last persisted** context share (`context_usage` + derived `context_percent`) from `sanad session show <id> --json` for any session id;
2. see the session provider's account usage limits from the same projection by a bounded **live** read (~3 s daemon deadline, real cancellation) that falls back to the daemon's in-memory last-good reading with its age and `cached`/`stale` flags, and an explicit `unsupported` / `not_fetched` result when no reading exists — and the same projection through a dedicated `sanad providers usage <instance-id> [--json]` command;
3. enumerate older sessions with opt-in cursor pagination and resolve one arbitrary session id through `sanad session list --session <id> --json`.

## Locked decisions and scope (Owner decisions O1–O7)

- **O1 — Live bounded read with cache fallback.** `sanad session show` and `sanad providers usage` issue one daemon-owned live usage read per explicit request with a monotonic ~3 s deadline covering the whole attempt, including any detail request and body read. On expiry the attempt-owned transport is aborted/closed, no later request may start, and no late completion may publish. On timeout/failure the response falls back to the daemon's in-memory **last-good** reading and reports `cached: true`, the unchanged UTC `fetched_at`, nonnegative `age_seconds`, `stale` (age past the 60 s freshness threshold; stale remains usable), and the attempt's stable failure code separately. With no valid reading (including after a daemon restart) it reports `status: "not_fetched"`, `cached: false`, and the typed live failure reason (`timeout`, `auth_required`, `unavailable`, or `failed`) — never invented age or windows. A provider template without an adapter reports `status: "unsupported"` with the template id and a stable reason, with zero credential lookup and zero network I/O. A failed live read never turns a valid `show` into a session failure and never changes instance readiness.
- **O2 — Cache in daemon memory only.** No SQLite table or persisted snapshots. The cache holds only successful readings (never failed attempts), is bounded, tagged with the instance's `configRevision` and `credentialRevision`, and is validated before serving fallback and before publishing a successful read. Overlapping publishers (Client `provider.usage.get` refresh and resets included) are sequence-guarded so an older completion can never replace a newer reading; an effective reset invalidates the pre-reset reading and only a valid refresh repopulates it; a completion after cancellation, rotation, or deletion never revives an entry; reads and failures never refresh age.
- **O3 — Context share from persisted metadata only.** `context_usage` is the persisted session metadata map, unchanged; `context_percent` is derived only from finite positive `input_tokens` and `context_window_tokens`, clamped to 0–100 and rounded to one decimal; absent/invalid values omit the derived field; no separate status field. It is documented as the last persisted reading, not live context. `show` requests an explicitly persisted context source on the status and history routes so a history-derived row value can never be reported as persisted; on an old daemon that cannot establish the source the CLI omits the addition. The bounded status path stays history-free. Legacy single-row context fallback for metadata-less sessions is an explicit follow-up.
- **O4 — List compatibility.** `sanad session list --json` keeps its existing bare-array output and request/items by default. `--paged` is the opt-in envelope `{sessions, next_cursor, has_more}` using the daemon's actual page fields. Explicit `--limit` (1..100) and `--cursor` forward to the existing `get_sessions` query; existing `getSessions()` consumers keep their behavior. `--session <id>` (previously accepted globally and ignored by `list`) is an explicit point lookup through `get_session_status` with one list-shaped item, empty result on genuine not-found (not on transport/protocol errors), has no usage flag and never scans the list; ambiguous `--session` with `--limit`/`--cursor` is rejected without a query; `--paged` is allowed with terminal page fields.
- **O5 — Reset credits are counts only; deleted instances are unsupported.** The CLI projection is one allowlisted builder with reset counts (`available_resets`, optional `applicable_resets`) and no opaque credit ids, raw bodies, headers, account ids, or arbitrary exception text. Deleted/absent provider instances answer `unsupported` with a stable reason, with no fetch, no credential lookup, and no fallback to old data.
- **O6 — Dedicated usage command.** Add `sanad providers usage <instance-id> [--json]` through the same daemon operation and projection as `session show`. It has an explicit old-daemon unsupported-command outcome. Bare `sanad providers [--json]` remains the standalone provider listing (unchanged). The existing Client `provider.usage.get` wire contract is unchanged.
- **O7 — No new usage adapters.** Support stays owned by `ProviderUsageRegistry` (`opencode-go` and `openai-codex` only; every other template is `unsupported` with zero I/O). No refresh/reset side effects, new destinations, or adapters are added. Existing provider readiness is untouched.
- **Explicit enrichment boundary.** Plain session status/history, session list, and other polling consumers perform zero provider I/O. Only a request carrying the additive explicit-enrichment flag may perform the bounded usage read; unknown sessions never fetch; the provider instance is resolved from the authoritative session route, never from an override or the prior context sample. Old daemons retain existing show/history behavior; absence of the new field is not evidence of an unsupported provider.
- **Out of scope / follow-ups:** new provider usage adapters; persisting usage snapshots; legacy single-row persisted-context fallback for metadata-less sessions; list workspace filters; Client UI changes.

## Gates

### G0 — Locked plan and decisions
- [x] Map CLI → daemon → payload builders for `session show` and `session list` with file:line evidence (study).
- [x] Record per-template provider limits support table and fetch cost (study).
- [x] Record O1–O7 locked decisions and every accepted critique change in this task file before implementation; no owner decisions remain pending.

### G1 — Persisted context share in `session show`
- [x] Red-first tests: CLI `show --json` copies persisted `context_usage` and computes `context_percent` with clamp/round/omit boundaries; old-daemon response without the explicit persisted source omits both; history-route row-derived `context_usage` is not reported as persisted; plain status/history/list omit enrichment.
- [x] Daemon status and history projections accept an explicit enrichment flag and emit the persisted metadata map plus a persisted-source marker, keeping plain status/history payloads unchanged and the status path history-free.
- [x] `show_command.dart` reads only the explicit persisted source, derives `context_percent`, and appends concise context/usage human lines when available.

### G2 — Daemon usage live read, last-good cache, and allowlisted projection
- [x] Red-first tests in provider-usage service/transport owners with controlled fakes (no live provider calls): one live attempt under a bounded deadline; hung transport actually aborted/closed; sequential detail request shares the same deadline; timeout/failure returns cached age or typed `not_fetched` without hanging or late publication; concurrent coalescing shares one attempt without restarting its deadline; in-flight work across instances is bounded and queued work never starts after its deadline; unsupported/no-adapter and deleted instances do zero credential/adapter I/O; revision/credential rotation, deletion, effective reset invalidation, and out-of-order completion races; memory-only restart with failing fetch; fresh/stale age; log/output redaction with sentinel secrets and credit IDs; readiness unchanged.
- [x] Implement the allowlisted CLI projection builder (`available | unsupported | not_fetched`), last-good cache, revision/epoch/sequence guards, coalescing, capacity bound, real attempt cancellation, typed credential/config lookup failures, and removal of raw exception interpolation on the reused path.
- [x] Explicit enrichment on `get_session_status`/`get_session_history` (additive request flag) resolves the authoritative session route, skips unknown sessions, and never leaves the status path history-free; add the additive daemon usage-read command with the same projection and deadline+cache rule while keeping `provider.usage.get` unchanged.

### G3 — CLI wiring for both usage surfaces
- [x] Red-first tests through the real CLI dispatch and gateway request path: `show --json` copies `provider_usage` verbatim for available/cached/not_fetched/unsupported and makes no extra gateway calls; `--include-messages` uses the same projection; `providers usage <instance-id> [--json]` emits the same projection; old daemon yields the explicit unsupported-command outcome; bare `providers [--json]` stays unchanged; human output labels cached age and explicit unsupported/not_fetched outcomes; gateway budget stays above the usage deadline with response headroom and an enriched timeout falls back to history without masking transport failures; sentinel secrets/credit ids never appear in stdout/stderr.
- [x] Extend `local_gateway_session_queries.dart` for enrichment flags, persisted-context source, budget handling, and the provider-usage read while preserving existing callers; wire `show_command.dart` and the new `providers usage` subcommand (shared gateway client base, no duplicate resolution logic).
- Evidence: red on the received tree (tests and lib half-wired: analyzer exit 3, 4.7 s); green after wiring at gate close: `session_command_test.dart` 124 passed (~2.2 s), `local_gateway_cli_client_test.dart` 64 passed (~10.2 s). Later gates and the review repair added tests: the final run is `session_command_test.dart` 137 passed and `local_gateway_cli_client_test.dart` + relay contract 70 passed (see Current status).

### G4 — Session list opt-in pagination and point lookup
- [x] Red-first tests: `--limit`/`--cursor` forwarded; `--paged --json` envelope equals daemon page fields; default `--json` remains a bare array with the same request/items; `--session` does one point lookup returning one list-shaped item and never calls `getSessions`; unknown id returns empty on genuine not-found but never on transport/protocol error; `--session` with `--limit`/`--cursor` rejected without a query; `--paged` allowed with terminal page fields; invalid `--limit` exits usage error without a query; actual cursor round-trip with page size below fixture count reaches an older session.
- [x] Extend `local_gateway_session_queries.dart` with a page method keeping `getSessions()` behavior; implement `list_command.dart` options, validation, point lookup list-item projection, and envelope.
- Evidence: red 2.2 s (`SessionListPage` undefined, tests did not load); green `session_command_test.dart` 135 passed (~2.4 s), `local_gateway_cli_client_test.dart` 65 passed (~10.6 s).

### G5 — Documentation, verification, and delivery
- [x] Update `docs/technical/sanad_cli_architecture.md` §9.1/§9.4/§9.7 (including `providers usage` invocation and machine contract, persisted source, paging/point lookup), `docs/technical/provider_protocol.md` usage section (live read, last-good cache, projection, no-Client-contract change), `agent/lib/interfaces/platforms/sanad_gateway/AGENTS.md` (status/history enrichment boundary, persisted source, cache-only/allowlist), `agent/lib/core/AGENTS.md` (usage cache ownership), and `docs/qa_maintenance/cli_session_observability_intervention_qa.md`.
- [x] Regenerate `agent/test/fixtures/cli_relay_grammar.json` for the new command/options and keep the contract test green.
- [x] Focused tests pass; `fvm dart analyze` in `agent/` passes; affected CLI/relay verification passes; no unrelated files changed.
- [x] Run `graphify update .` if available for the workspace.
- [x] Move this file to `docs/plans/tasks/done/session-show-resources.md` with `git mv` and update `docs/llms.txt`.
- Evidence: relay grammar red 2.1 s (stale contract, 2 failures) then green 1.4 s; final focused set: `session_command_test` 135 (~1.8 s), `local_gateway_cli_client_test` 65 (~10.2 s), `provider_usage_service_test` 19 (~4.1 s), `session_provider_usage_enrichment_test` 7 (~3.2 s), `history_envelope_metadata_only_test` 5 (~1.9 s), `session_status_projection_test` 11 (~1.6 s), relay contract 4 (~1.4 s); `fvm dart analyze` clean (~7.3 s); `graphify update .` rebuilt 57827 nodes (~40.6 s).

## Acceptance Criteria

- [x] Given a session whose persisted metadata has `context_usage`, `sanad session show <id> --json` contains that exact map and a finite `context_percent` in 0..100 (one decimal); given absent/invalid values the derived field is omitted; a history-row-derived value never appears as the persisted reading; on an old daemon the addition is omitted.
- [x] Given a supported provider instance with a working controlled fake transport, `session show <id> --json` reports `provider_usage.status == "available"`, `cached: false`, `age_seconds` >= 0, `stale: false`, windows and `fetched_at`; the same projection is returned by `sanad providers usage <instance-id> --json`.
- [x] Given a hung transport under the live deadline, the attempt is actually aborted/closed, a sequential detail request does not start, the command returns within the budget, and: with a last-good reading `status == "available"`, `cached: true`, unchanged `fetched_at`, `age_seconds`, `stale`, and `attempt_failure == "timeout"`; without a reading `status == "not_fetched"`, `cached: false`, `attempt_failure == "timeout"` and no invented age/windows; any late completion cannot publish.
- [x] Given a session on an `anthropic` (or any adapter-less) instance or a deleted instance, `provider_usage.status == "unsupported"` with `provider_template_id`/reason as applicable, no fabricated windows, zero credential or adapter I/O, and old data is never served.
- [x] Plain `get_session_status`, `get_session_history`, `session list`, and other polling consumers perform zero provider I/O; an unknown session makes zero provider I/O; only explicit enrichment performs the bounded read.
- [x] Reset credits appear only as counts (`available_resets`, optional `applicable_resets`); sentinel secrets, tokens, account ids, raw bodies, and credit ids never appear in output or logs; instance readiness is unchanged by usage success or failure.
- [x] Given more than one page of sessions, `sanad session list --json --paged --limit N` (N below the fixture count) returns `sessions`, `next_cursor`, `has_more`; following `next_cursor` reaches an older session; default `session list --json` remains a bare array.
- [x] `sanad session list --session <arbitrary-old-id> --json` returns that session's list-shaped item (including persisted `context_usage`) through one point lookup without enumerating the list; unknown id is an empty result; transport/protocol errors stay failures; ambiguous `--session` with `--limit`/`--cursor` is rejected without a query.
- [x] `sanad providers usage <id> --json` on an old daemon yields the explicit unsupported-command outcome; bare `sanad providers [--json]` output is unchanged.
- [x] `fvm dart analyze` (agent), focused CLI/gateway/provider-usage tests, and the relay grammar contract pass.

## Definition of Done

- [x] Analyzer and focused tests pass; no unrelated files changed; size ratchet respected.
- [x] Documentation/contracts listed in G5 updated; relay grammar fixture regenerated for the new command/options.
- [x] Graph maintained (`graphify update .`).
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Current status

All gates complete (G0–G5); reviewed, repaired, and merged with `main` on `feat/session-show-resources`. Final focused run after the review repair: `session_command_test.dart` 137 passed, `local_gateway_cli_client_test.dart` + relay contract 70 passed, `provider_usage_service_test.dart` 21 passed, `sanad_bridge_provider_usage_test.dart` 11 passed; `fvm dart analyze` clean. File budget: 38 changed paths vs `file_budget: 30` (+8), recorded as a deviation rather than raising the budget.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---|---|---|---|
| writer (G3-G5) | subq-savant-1.4-free | 21.4 | 0.6 | resources or environment | one turn lost its end to a database lock |
| reviewer | deepseek-v4.1-flash | 10.0 | 0 | - | APPROVE with a `review:` repair |
| writer (rework) | subq-savant-1.4-free | 11.1 | 0 | - | four review suggestions |
| writer (landing fix) | subq-savant-1.4-free | 4.2 | 0 | - | size guard, queue job 47 |
| writer (landing fix) | subq-savant-1.4-free | 6.0 | 0 | - | Client relay grammar, queue job 48 |

Estimate vs actual: time - vs 42.5m for G3-G5 (G0-G2 of 12-19 not measured here); lines - vs 4970; weight - vs 5; review rounds 1
