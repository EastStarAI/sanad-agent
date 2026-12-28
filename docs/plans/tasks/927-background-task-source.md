---
title: "927: Background task source for the Client"
description: "The Agent serves live and finished background tasks, their output and a per-conversation count (Card 604)."
status: in_progress
current_gate: "G2"
base_branch: main
merge_into: main
size: M
weight: 5
estimate_lines: 450
estimate_time: 90m
estimate_rationale: "M by two additive reads, one live signal and one summary field over an existing table; weight 5 by the wire contract and the restart path."
---

# 927 — Background task source for the Client

## Goal

The Client can show every live background task, page through the finished ones
and read the output of one task without depending on the loaded messages.

## Locked decisions and scope

- The Agent is the source: durable `background_tool_tasks` rows plus the live
  registry. No new table, no migration, no stored output copy.
- Read 1, tasks of one session: all live tasks (running, awaiting the user) and
  one page of finished tasks, newest first, 10 by default, with an opaque
  cursor and whether more exist. An item carries task id, tool call id, tool
  name, the display projection of the arguments the ordinary row uses (names
  only for a secret request), state, started, moved and finished times and the
  runtime. No output in the list.
- Read 2, output of one task: a running task answers its latest partial output,
  bounded to the tail; a finished task answers its delivered result from the
  stored message. A task of another session is not found.
- The live list also changes on the Client without polling: a task that moves,
  waits, resumes or ends publishes the session's new counts, additively, on an
  existing live path when one fits.
- `sessions_list` carries the per-session counts of running and awaiting tasks,
  omitted when both are zero, read in one query for the page and never per row.
- Everything is additive and announced through the existing
  `background_tools_v1` capability block (a new additive member), so an older
  peer on either side keeps today's behavior.
- The cloud gateway needs no change: use only envelopes it already relays.
- Out of scope: Client code, streaming output push, the model's
  `background_task` tool (task 926), pruning old rows.

## Gates

### G0 — Discovery
- [x] Name the existing query/reply and live-update paths that are reused, Local and Cloud — proof: both reads ride the existing session-scoped request/response envelope (`_sessionScopedCommands` in `canonical_command_translator.dart`, dispatch in `sanad_protocol_bridge.dart`), counts ride the existing family channel as `session.background_tasks_changed`, and `background_contract_test.dart` proves the capability member and both command/event names need no cloud relay change.
- [x] Record how a finished task's result, arguments and runtime are found after a restart — proof: `docs/technical/background_tools_runtime.md` "The Client's task source" records the `background_tool_tasks` row (`result_message_id` = `background:<taskId>`) plus second-entry metadata (`background_task_status`, `background_tool_arguments`, `background_runtime_ms`), proven by the restart test in `background_task_query_handler_test.dart`.

### G1 — Implement
- [x] The two reads, their validation and session scoping — proof: `handlers/background_task_query_handler.dart` answers `get_background_tasks` and `get_background_task_output` with `invalid_request`, `invalid_limit`, `invalid_cursor` (session-bound) and `task_not_found`, reading durable rows and the live registry only.
- [x] The live counts signal and the `sessions_list` field — proof: `interfaces/runtime/background_task_summary_publisher.dart` publishes deduped `session.background_tasks_changed {background_tasks:{running,awaiting}}` from the repository's committed-write report, and `SessionQueryHandler.buildThreadsEnvelope` adds the same summary from one grouped query, omitted at 0/0.
- [x] The additive capability member — proof: `capabilities_loader.dart` advertises `task_source: 1` inside `background_tools_v1`.

### G2 — Verify and document
- [x] Focused tests: live task outside the history tail, paging without gaps or repeats, output live and finished, other session refused, counts in the list and on change, restart — proof: 146 tests across the nine affected files (handler, publisher, repository, contract, translator, bridge, refusal identity, session search, permission projection) pass in 2615 ms, including the named handler cases.
- [x] `fvm dart analyze` clean; Agent guards pass — proof: `fvm dart analyze` in `agent/` reports "No issues found!"; `sanad-dev test -- test/guards` passed 43 tests in 11499 ms after response translation moved to `AgentToCanonical` to keep `sanad_protocol_bridge.dart` at 982 lines.
- [x] `docs/technical/communication_protocols.md` and `docs/technical/background_tools_runtime.md` updated — proof: protocol §2.2 lists both command families and §4.7 carries the wire shapes, errors and count signal; the runtime page gains "The Client's task source"; owning `AGENTS.md` files updated.

## Acceptance Criteria

- [x] Given a task that moved more than 100 messages ago and still runs, when the Client reads the session's tasks, then it is listed as running — proof: `a task that moved 100 messages ago still runs, so it is listed`.
- [x] Given 25 finished tasks, when the Client pages, then it gets 10, 10 and 5, newest first, each once — proof: `25 finished tasks page 10, 10 and 5, newest first, each once`.
- [x] Given a finished task after an Agent restart, when its output is read, then the delivered result is returned — proof: `a finished task answers its delivered result after a restart` (fresh handler over the same DB and message rows).
- [x] Given a secret request in the background, then no secret value appears in any reply — proof: `a secret request in the background carries names only, never values`.
- [x] Given no background task, then `sessions_list` is unchanged — proof: `sessions_list carries the live background counts of its page only` in `sanad_bridge_test.dart` asserts the busy row carries `{running, awaiting}` and the quiet row has no `background_tasks` key.

## Definition of Done

- [x] Analyzer, focused tests and Agent guards pass.
- [x] Owning docs updated in the same change.
- [x] Committed locally without attribution lines; no push.
