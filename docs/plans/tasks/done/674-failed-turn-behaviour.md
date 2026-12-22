---
title: "460a follow-up (card 63) — Restore the old provider-failure behaviour; keep (a) Retry with a new message and (b) Retry always shown"
description: "Behavioural revert of 460a's turn closure for provider failures: the conversation parks as blocked/resumable with its runtime notice as before 280d8328, while Retry stays available and effective when a new message is queued and is always shown. Existing failed_turn rows stay display-only and stripped."
base_branch: main
merge_into: main
status: done
depends_on: []
size: M
weight: 5
estimate_lines: 320
estimate_time: 5h
estimate_rationale: "M by scope (one agent decision point, one admission guarantee, two client surfaces) and weight 5 by cross-side tests plus a legacy-history guard; the risk is durable state across cancel, retry and restart."
---

# 460a follow-up (card 63) — Restore the old failure behaviour

## Goal

After a terminal provider failure the conversation is parked exactly as before
460a (`280d8328`): a blocked/waiting durable work item, a resumable request and
the runtime notice with Stop/Retry. Two fixes stay: (a) a new message in that
blocked conversation cancels the failed request and starts a new one that carries it, and (b) Retry is always shown.
No new display-only `failed_turn` row is created, and rows already written stay
display-only and stripped from every provider request.

Merge target: `main`.

## Locked decisions and scope

From the study `REPORT.md` (same folder):

- Targeted behavioural revert, not a wholesale merge revert. Keep 460a's
  non-failure machinery (startup recovery extraction, duplicate-request guard,
  `SessionHistoryPageReader`, interrupted-tool resolution).
- Keep `message_history_identity.dart:63` (`isDisplayOnlyFailedTurn`) and its
  projection consumers; existing rows must never reach a provider request.
- The camelCase notice-action widening (`session_runtime_projection.dart:102`)
  is pre-existing (`8b1f6335`), not part of this task's regression.

Decisions in force (owner 12-19 and 12-22, Decision card 185; the rest closed by the coordinator):

- **O1 (owner):** the behaviour from before `280d8328` returns: a provider failure parks the conversation, with the
  old error card over the composer (Stop, Retry). Blocked is a state of the conversation.
- **O2 (owner, 12-22):** a NEW message sent while the conversation is blocked CANCELS the failed request and starts a
  new request that carries the new message. The failed request is not run again first, and the new message never waits
  in the queue behind it. The failed user message stays visible in the history, so the new request contains both; what
  the failed turn had already completed (tool results, partial text) is kept the way an interrupted turn keeps it.
  Pressing Retry WITHOUT a new message resumes the failed request as before 460a.
- **O2a:** messages already queued before the failure stay queued and keep their order; a new message then runs after
  them, all in new turns, the failed request cancelled once.
- **O3 (owner):** Retry is always shown while the conversation is blocked, for every failure class, and enabled
  whenever a resumable request exists. After a new message replaced the failed request its card disappears.
- **O4:** `failed_turn` rows already written stay, are stripped from every provider request, and render read-only.
- **O5:** after a daemon restart a blocked conversation is still blocked with its card, Retry works, and a new message
  follows O2 (in the old behaviour it queued forever; that is a defect, not something to restore).
- **O6:** provider failures create no new `failed_turn` rows.
- **O7:** 460b (card 65), its retry ladder and the provider-primary copy are not part of this task.

Rework 1 (review 63, coordinator 12-22): all seven findings and the card-184
note are accepted. These locked decisions supersede any earlier bullet they
contradict:

Rework 2 (critic after REVIEW-2) is binding and supersedes the Round-1 shape
where they differ: **keep D1's atomic handoff; delete the parallel
interruption path.** Reuse the Stop *chain* and the existing DB writers, not
the Stop *command* (Stop removes the whole FIFO and only terminalizes tools
with a live runner; send-now's narrower interruption still clears recovery
before settlement and its finalizer can cancel without results; public Stop
from inside its own chain deadlocks). One transaction for cancellation and
admission stays because two commits would leave the first message visible
with its Retry gone and the second absent after a crash. After commit: the
owner is cancelled, the FIFO row durable, no Retry for that owner, and a lost
acknowledgement settles by the same request ID; after the FIFO claim or
provider dispatch, existing in-flight recovery applies. This promises no
second local admission and no replay of the cancelled owner, not exactly-once
execution at a remote provider across arbitrary process death. Rejected:
cancel-first UX with draft reconciliation, a persisted replacement-intent
record, and claiming inside the aggregate.

- **D1 (findings 1, 2, 4, 6b):** ONE transaction, inside the session's existing
  `serializeSessionOperation` chain. Inside the chain, pick the owner first;
  if a parked provider failure still owns the session, the same transaction
  writes the new message's queued row, cancels exactly that parked work item,
  commits the prepared tool terminals, deletes its notice and suspended
  checkpoints, and recomputes the execution state. Memory (suspended owner,
  recovery service, busy/active run) and events (`stopped`, tool terminals,
  classification) change only AFTER the commit, then drain. A failed
  transaction changes nothing: the parked request and Retry still stand, and
  the message is reported as not accepted the way a storage failure is today.
  Never use the cancel-without-tool-results fallback on this path. Restart
  needs no new marker: either the parked owner is intact without the new
  message, or only queued rows are left and the existing startup drain runs
  them. No replacement-intent table, column or service. Prefer extending the
  existing interruption/finalization owner over a second copy; if the shared
  Stop/Send-now path would have to change its own behaviour, keep that change
  out and say so.
- **D2 (finding 3):** a terminal provider failure with no owned automatic
  attempt is always recorded as `blocked` (or `fatal` where it is today),
  never `waiting`, with no deadline. `waiting` means an owned scheduled
  attempt or a usage-window/interactive wait, exactly as today.
- **D3 (finding 5):** one rule for the Retry action used by live events,
  hydration and the persisted fallback: shown when parked, absent while an
  automatic attempt is scheduled.
- **D4 (finding 6a):** completed tool results and the partial streamed text of
  the failed turn are kept as an interrupted turn keeps them. Prove it with
  the test the review describes; fix only if that test is red.
- **D5 (finding 7):** seed a real legacy `failed_turn` row for the
  provider-boundary assertion; assert exact states and exact request
  sequences for both race winners; replace the parked old fixture with a new
  message after restart.
- **D6 (card 184):** notice upsert and delete go through 184's existing
  bounded retry boundary; remove the now unused `allowLegacyBlockedOwner`
  switch.

Out of scope: 460b's classification ladder, provider-primary copy, client-owned
action plan, and any change to the 460b branch; the pre-existing camelCase
hydration bug (card 65 G2); any edit to `~/.sanad`.

## Gates

### G0 — Discovery and re-pin

- [x] Read `REPORT.md` and the owner item 0 in
      `orchestrator-checklist.local-mode-final.md`; confirm the
      decisions above against the code before editing. Proven by the locked
      decisions and the Rework 1-3 code/source reviews (REVIEW-3, REVIEW-4).
- [x] Re-pin `runner_recovery_coordinator.dart` terminal branch
      (`:852` now, `:821-843` before the merge), `session_turn_executor.dart`
      `:658`/`:677`, and the client surfaces (`failed_turn_tile.dart:35`,
      `turn_replay_actions.dart:27`, `runtime_notice_card.dart:231`) on
      then-current `main`. Proven by REVIEW-2's source diff.
- [x] Confirm no later commit changed the `failed_turn` strip predicate or the
      closures' ownership. Proven by diff; `display-only failed_turn rows are
      excluded from terminal classification ...` plus the local closure
      event-order test.

### G1 — Agent behavioural revert (red first)

- [x] Write the failing tests first (named below; the four contract fences
      are mutation-red in REVIEW-3). Proven by `Parked unresolved tool writes
      one ordered durable call/result pair`, `replacement rollback retains
      Retry; same-ID resend carries once`, `Transient claim failure preserves
      head and drains once without another Send`, and `concurrent same-ID Send
      admits once`.
  - [x] `runner_recovery_coordinator_test.dart`: terminal provider failure
        (`invalidRequest`, bare 500) parks the turn (blocked/waiting work item,
        notice present, `RuntimeRecoveryRequired`), creates no `failed_turn`
        row. Proven: `a bare provider 500 parks the turn with Retry`, `an
        invalid request parks the turn and still shows Retry`, and `a terminal
        provider failure parks the turn ... commits no failed_turn row`.
  - [x] Provider-projection guard: an existing `failed_turn` row is stripped
        from provider/compaction/fork/search payloads. Proven by `stored
        failed_turn row is display-only and stripped from the provider
        projection`, `display-only failed_turn rows are excluded from terminal
        classification, fork terminality, and search surfaces`, `a failed_turn
        row is not a replay root and latest-root replay`, and the shared
        `isDisplayOnlyFailedTurn` filter in `model_projection_builder.dart:44`.
- [x] Route ordinary provider failures in the terminal branch back through
      `recovery.reportFailure(...)` + `RuntimeRecoveryRequired`; keep the
      usage-window path untouched and keep `_throwTurnFailed` for non-provider
      paths that still need a durable close. Proven for the locked behaviour by
      `a terminal overload after streaming parks blocked with no deadline`, `a
      trusted usage window waits exactly for its reset deadline`, and
      `deterministic local failures ... close with a failed_turn row and no
      notice`.
- [x] Keep the closure machinery and `failed_turn` repository in place; only
      stop the provider-failure entry point. Proven by `event order is notice
      cleared, authoritative snapshot, then failed_turn` and the SQLITE_FULL
      closure fixture.
- [x] Run the focused agent suites; no allowlist increase. Proven by the
      touched suites and `test/guards`, including the file-size ratchet.

### G2 — New message replaces the failed request (O2), restart (O5)

- [x] Tests first (SQLite-backed, fake provider): blocked turn + new message -> the parked request ends as cancelled
      exactly once, the new turn starts at once, its provider request holds the failed user message and the new one
      with a valid role order, the notice is gone, nothing is left queued. Proven by `a new message replaces the
      blocked request: the failed request is cancelled once and the new turn carries both user messages` and `fresh
      database images before and after the replacement commit`.
- [x] Same after a daemon restart; Retry without a new message after a restart resumes the parked request.
      Proven: `after a daemon restart a new message still replaces the blocked
      request`, `after a daemon restart Retry without a new message resumes the
      parked request`, and the old-schema case.
- [x] Races: Retry and a new message together, two new messages quickly, a new message while a retry is already
      running (it queues as today), Stop then a new message; the failed request never runs twice. Proven by `a new
      message wins the race: the failed request is cancelled and Retry never runs it again`, `two new messages
      quickly: one replacement, both run in order`, `a new message while a retry is already running queues as
      today`, `Stop-first starts the later Send`, and `Send-first receives explicit Stop outcome`.
- [x] O2a order test. Edit/Retry of an earlier message and session switching keep working. Proven by `O2a:
      messages queued before the failure keep their order and run as new turns after the replacement`, `safe latest
      turn is resolved and soft-rewound at its user boundary`, and `switching sessions clears the error and never
      restores it from the draft cache`.
- [x] Implement with one owner for "replace the blocked request"; reuse the existing cancel path. Proven by
      `BlockedRequestReplacementCoordinator.settle` and `Parked unresolved tool writes one ordered durable call/result
      pair`.

### G3 — (b) Retry always shown

- [x] Agent: make Retry presence an explicit rule for provider-failure notices
      (per O3), not a side effect of the `8b1f6335` widening. Proven by `scheduled legacy Retry absent live, hydrated
      and in fallback`, `an overloaded automatic wait offers no manual Retry`, and `a bare provider 500 parks the turn
      with Retry`.
- [x] Client: widget test that Retry renders for every class on the notice card
      and dispatches `session.runtime_retry` with a queued message. Proven at
      the Client unit/widget boundary: `every provider-failure class renders
      Retry and it dispatches`, `retryRuntimeNotice dispatches while a message
      is queued`; the real Agent-to-Client round trip needs the live run.
- [x] Client: legacy failed-turn tile visibility per O4; do not hide Retry
      behind latest-root unless the owner chose it. Proven by the unchanged
      Client implementation and the round-1 `failed_turn_tile_test` /
      `failed_turn_replay_test` runs; the coordinator exception is retained.

### G4 — Docs, QA and verification

- [x] Update the owning `AGENTS.md` contracts and the technical docs that
      describe the failure path (`agent_interface_runtime.md`,
      `communication_protocols.md`, `message_edit_retry_ux.md`) in the same PR.
      Proven by diff, except the promises ahead of the D1/D3 code handled below.
- [x] Update the QA recovery matrix rows for parked provider failures and
      new-message-replaces. Proven by diff in
      `docs/qa_maintenance/message_edit_retry_qa.md`.
- [x] `fvm dart analyze` (agent) and `fvm flutter analyze` (client); focused
      suites; file-size ratchet guards; `git diff --check`. Proven by the
      review runs; Rework 2 repeats them and records durations below.
- [x] Live verification on an already-seeded Test Home: failure parks, a new
      message replaces the failed request, Retry resumes the same request, also
      after an agent restart. Passed in two live runs (0d061b62, bf2b70ea) with a
      scripted provider and one real provider failure (the owner allowed real
      providers on 2026-12-22). Seen live for authentication and overload; the
      other classes and the stripped failed_turn rows are proven by their tests.
- [x] Move this plan to `docs/plans/tasks/done/` and update `docs/llms.txt`.

### G5 - Rework 1 evidence after REVIEW-2

Ticks follow REVIEW-2's evidence table. Proven items keep their test names;
reopened items say why.

- [x] D5 (round 1): a real legacy `failed_turn` row is seeded for the
      provider-boundary assertion (timeline retention plus provider exclusion),
      the resumed owner asserts the exact `blocked` state, the old-schema parked
      fixture is replaced by a new message after restart, and both Retry
      orderings assert exact histories.
- [x] D6 (round 1): notice upsert/delete through card 184's bounded retry
      boundary (`a busy notice upsert and clear retry the BEGIN once and then
      win`, `notice and owner work item roll back together or commit
      together`); the unused `allowLegacyBlockedOwner` switch is removed.
- [x] D4 (round 1): `a completed tool result and the partial reply of the
      failed turn survive replacement` proves content survives the fake
      adapter boundary. Reopened by REVIEW-2 #6 for non-terminal hydration and
      real ordered wire validity: see G6-4.
- [x] Crash around the replacement commit: proven by `fresh database images
      before and after the replacement commit` (fresh connections at both
      sides; before image dispatches nothing, after image drains once).
- [x] Failing replacement transaction: proven by `replacement rollback retains
      Retry; same-ID resend carries once` (SQLite fault in the aggregate).
- [x] Send racing Stop in both orders: `Stop-first starts the later Send` and
      `Send-first receives explicit Stop outcome` (queued acknowledgement
      before `stopped`, req-2 cancelled once, no carrying dispatch).
      Immediate/idle-path serialization is baseline follow-up card 201.
- [x] Post-stream overload live and after restart: passed in the first live run
      (blocked notice with Retry and no countdown, no replay after restart, the
      next message carried the full chain once). It was reopened as a pair: the
      live unit path is `a terminal overload after streaming parks blocked with
      no deadline`; the restart case is G6-4. The restart image still reuses
      in-memory state and a 100 ms real wait (critic finding 4 follow-up).
- [x] Live and hydrated Retry actions follow D3: `scheduled legacy Retry absent
      live, hydrated and in fallback` plus the projection tests.
- [x] Focused suites, guards and analyzers with durations: agent 239 in
      17.6 s (previous 238 in 17.2 s), client 89 in 6.6 s after a 498.5 s
      queue wait under machine memory pressure (previous 89 in 61.3 s), agent
      `fvm dart analyze` 15.4 s, client `fvm flutter analyze --no-pub` 14.1 s.
- [x] Append the rework report to the delegate `REPORT.md`: written in
      `write-63-final/REPORT.md` for this round.

### G6 - Rework 2 (critic re-scope, binding)

Red first for every named test, then the smallest change, then commit and push
to `gitlab`. Tick a gate only in the commit that closes it.

#### G6-1 - One Send decision (critic order 1)

- [x] Red: `Stop-first starts the later Send` (red proven by reverting only
      the post-chain drain condition).
- [x] Red: `Send-first receives explicit Stop outcome` (pinned to the observed
      deterministic outcome: no carrying dispatch, one `stopped` for req-2, the
      durable row cancelled, empty FIFO, and the queued acknowledgement before
      `stopped`; microtask hops instead of a fixed wait). The ordering assertion
      is not red-provable in this harness: the old code and a deferred
      publication mutation both pass it.
- [x] Red: `concurrent same-ID Send admits once` (red proven by bypassing the
      in-chain duplicate lookup).
- [x] Both Retry winners pinned and older FIFO order pinned (round-2 sequences
      plus `O2a: messages queued before the failure keep their order ...`).
- [x] Implementation: on the parked/queue path, the existing-session Send
      lookup, owner/disposition re-read, duplicate-ID result, durable
      admission/claim handoff and the accepted/queued/classified publication
      all run on the Stop chain; the chain is held only through
      reservation/publication, not provider execution. The immediate/idle path
      keeps its baseline outside-chain lookup and enqueue (follow-up card 201).
      A Stop winner still starts or hands off FIFO with no owner; no
      `replaced == false` escape outside the chain. Retry keeps its synchronous
      claim fence: no await between winning the parked-owner check and commit.
      Preserve explicit session-Stop semantics.
- [x] Replace the sequential `Stop then a new message starts a fresh turn`
      test with the two overlapping orderings, using the public chain barrier
      (`stopCoordinatorForTesting`, the existing coordinator at the composition
      seam) and the fake adapter dispatch barrier (no sleeps).

#### G6-2 - One small parked-owner commit (critic order 2)

- [x] Red: `Parked unresolved tool writes one ordered durable call/result
      pair`.
- [x] Red: `replacement rollback retains Retry; same-ID resend carries once`
      (SQLite fault).
- [x] Test: `fresh database images before and after the replacement commit`
      (file-backed disposable state home and fresh connections at both sides
      of the commit: the before image restores owner, notice and history and
      dispatches nothing; the after-commit image, held by a claim fault right
      after the settlement, has the old owner cancelled, the notice gone and
      exactly one queued carrying row that a new connection dispatches once
      with both inputs in order). `reopen before/after commit` remains the
      in-memory orchestrator reopen.
- [x] Replace `blocked_request_replacement_coordinator.dart` with the narrow
      settlement body, not a second admission coordinator.
- [x] Restore `session_stop_coordinator.dart` to baseline except a small
      shared tool-preparation primitive; remove the duplicated capture
      records, the public projection release and the replacement's no-op live
      cleanup.
- [x] Transaction fences: exact suspended work ID, `blocked` state, notice
      request/run and continuation generation. Commit required tool pairs
      before cancellation through `tool_terminal_commit_coordinator.dart` via
      `session_execution_state_coordinator.dart` with an explicit
      parked-owner fence. A stale or incomplete settlement rolls back.
- [x] Delete the matching recovery state, recompute, and insert through the
      same durable queue writer; delete the duplicated enqueue field
      plumbing.
- [x] After commit: install FIFO/memory and emit, with no second notice
      delete. On rollback: request-correlated refusal and no queued/stopped
      event.

#### G6-3 - One FIFO claim (critic order 3)

- [x] Red: `Transient claim failure preserves head and drains once without
      another Send.`
- [x] Validate the expected durable head before mutation; dequeue only after a
      matching claim; never dispatch on a null or throwing claim.
- [x] Orchestrator drain: retain the accepted FIFO on failure and re-drive a
      transient failure without another Send, bounded. On an exhausted storage
      failure keep the queue and expose recovery instead of a Send rejection.
- [x] Restorer re-drive: moved to card 202; the startup restorer still claims
      once and only logs a transient failure, so the queued head can wait for
      the next Send or restart. Handed over as follow-up card 202.

#### G6-4 - Keep the narrow behavior changes (critic order 4)

- [x] Red: `post-stream overload reopens blocked, no timer, carries both
      inputs once` (extend the existing restart replacement case with the
      partial-stream-then-overload script; new recovery service and fake
      clock dispatch nothing before Send).
- [x] Red: `scheduled legacy Retry absent live, hydrated and in fallback`
      (seed a scheduled row with legacy Retry; strip it before constructing
      the fallback list in `session_runtime_projection.dart`).
- [x] Red: `hydrated partial plus notice, no final answer, ordered provider
      context` (mark or provider-preserve the interrupted text as
      non-terminal in both the Dart and SQL predicates of
      `terminal_assistant_classifier.dart`; assert the ordered non-empty
      sequence around call/result/partial).
- [x] Keep: seeded legacy exclusion, Retry-only restart, and card 184
      notice-write tests. Keep D2 in the runner.
- [x] Reopen unsupported G5 ticks (done above) and trim contract/QA docs to
      the verified guarantees.
- [x] Touched agent and client suites, both packages' guard tests, both
      analyzers in independent lanes, durations beside 238 in 17 s and 89 in
      61 s (recorded in G5 above).

#### G6-5 - Landing job 60 reds (agent lane)

- [x] `compaction_queue_integration_test.dart` `drains queued messages FIFO
      after compaction barrier clears`: regression, no decision covers it.
      `SessionQueueCoordinator.claimNext` returned null whenever no
      `PersistedRuntimeStateRepository` was registered, so the drain kept the
      head queued forever. Fixed in `session_queue_coordinator.dart`: with no
      durable queue the in-memory FIFO drains as before; with one, a null or
      throwing claim still keeps the head. Proof for two queued messages:
      `drains two queued messages FIFO after compaction barrier clears` (the
      second runs when the first turn closes).
- [x] `sanad_bridge_provider_test.dart` `Gate B: get_session_history returns
      a persisted waiting notice when it is not active in-memory`: locked
      decision D3. A waiting notice already owns its next automatic attempt,
      so the persisted projection now offers no manual Retry, like live and
      hydrated notices. Test updated to expect Stop and Change provider.
- [x] `sanad_bridge_provider_test.dart` `new message during waiting resumes
      suspended work first then executes queued message on the new route`:
      regression, the same `claimNext` cause. The wake resumed on the new
      route; the message queued during the countdown was never drained. Green
      after the claim fix, nothing lost or sent twice.
- [x] `usage_window_lifecycle_test.dart` `a valid reset after streaming
      starts is persisted terminal with no wake`: locked decision D2. A
      terminal failure is parked with no deadline and no wait metadata, so
      `resumeAt` and `waitKind` are null in memory and in the row. Test
      updated.
- [x] `interfaces_test.dart` `stop A preserves message B received while
      subscription cancellation waits`: regression, no decision covers it.
      A Send admitted after the stop chain released (the stop ack can finish
      on its cleanup deadline while the subscription cancellation is still
      pending) drained and started message B. Fixed by tracking that pending
      cancellation on the run (`run_stream_cancellation.dart`), keeping the
      session owned while it cancels, and draining when it settles
      (`session_stop_coordinator.dart`); the handoff decision moved into the
      admission result so the orchestrator did not grow.
- [x] Every agent test file run once before delivery (whole `agent/test`
      lane): 5625 tests in 6 m 34 s at concurrency 2; agent analyzer 8 s.
      Both green.

#### G6-6 - Bounded Stop owns "still cancelling" (REVIEW-7)

- [x] Coordinator decision: the bounded Stop is the only owner of "still
      cancelling". A Send that arrives during a Stop waits on the shared
      chain, is accepted when that Stop releases it (at settlement or at the
      existing cleanup deadline), and then starts once.
- [x] Removed the rejected pending-cancellation tracking
      (`RunStreamCancellation`, the stop-coordinator map and the admission
      gate); the executor cancels its subscription plainly again. `claimNext`
      keeps its durable-head rule.
- [x] `interfaces_test.dart` `stop A preserves message B received while
      subscription cancellation waits`: the Send is no longer awaited before
      the cancellation is released; the test proves B is neither admitted nor
      started while the Stop owns the chain, then releases and awaits both.
- [x] Added `a never-settling cancellation still hands off B at the bounded
      stop deadline`: with a 50 ms stop cleanup timeout (the orchestrator now
      takes the owner's default as an injectable value), B starts exactly once
      after the deadline and a late settlement starts nothing.
- [x] Verification: affected files 180 tests in 91 s wall (runner 37.3 s, 49 s
      queue wait) with the analyzer in parallel (36 s, clean); whole agent lane
      5626 tests in 16 m 5 s at concurrency 2 (19 m 28 s wall including 200 s
      queue wait); net production +13/-8 against `20d41646` excluding main's
      generated skills file.

## Live-run defects (card 63 writer round)

The live run on `fix/63-failed-turn-behaviour` found three defects. Each is
recorded below with its cause and origin; A and C are fixed here, B is
reported as a separate baseline Client defect.

### A - a storage refusal leaves the composer waiting for acceptance forever

- Cause: when the replacement settlement rolls back (for example a SQLite
  storage failure), the daemon refuses the send with a canonical `error`
  event, payload `code: replacement_refused` plus the send's `request_id`
  (`agent/lib/interfaces/runtime/session_command_outcome_publisher.dart:116`
  `steerRejected`, published from
  `agent/lib/interfaces/runtime/session_send_admission_coordinator.dart:119`).
  The Client routes only `final_answer` and `session.runtime_notice` to
  `_releaseRefusedAcceptanceWait`
  (`client/lib/features/conversations/presentation/bloc/session_cubit.dart:217`),
  and that method only recognizes a refused `final_answer` or a `blocked`
  notice (`:235-261`), so the canonical error is ignored. The wait itself is
  `ConversationDraft.pendingRequestId`
  (`client/lib/features/conversations/domain/models/conversation_draft.dart:23`),
  restored into `isAwaitingMessageAcceptance` by
  `_loadDraft` (`client/lib/features/conversations/presentation/widgets/conversation_input_panel.dart:570`),
  which is why it survived the Client restart, the agent restart and the
  session switch.
- Origin: branch. The refusal is emitted by this branch's replacement path;
  `main` has no replacement settlement and no refusal.
- Fix: release the wait from the canonical error refusal, matched by request
  id. The wait is not guessed after a restart; the live refusal clears the
  persisted draft before any restart.

### B - composer provider/model switch does not reach the next message while a notice is active

- Cause: with a runtime notice active, `ConversationInputCubit.selectModel`
  calls `setNextMessagePreferences`
  (`client/lib/features/conversations/presentation/bloc/conversation_input_cubit.dart:829`),
  which stages the route for display and returns without writing
  `_nextMessageProviderByAgentId`/`_nextMessageModelByAgentId`
  (`client/lib/features/conversations/presentation/bloc/session_messages_cubit.dart:1122`).
  The send reads those maps through `_effectiveProviderFor` (`:1282`), so the
  picked route never reaches the next work item.
- Origin: baseline Client. The same code exists on `main`; the Agent's
  replacement never reuses the failed owner's route - it builds the queued row
  from the incoming request (`agent/lib/interfaces/runtime/session_queue_coordinator.dart:283`
  `_workItemArguments` uses `request.effectiveProviderInstanceId`/`request.model`,
  and `agent/lib/interfaces/runtime/session_turn_request_helpers.dart:18` builds
  that request from the event payload). The named cause "the replacement takes
  the failed request's route" is not present, so per the brief this is
  reported, not fixed here.

### C - notice card painted but absent from the driver tree

- Cause: `Key('composer_focus_surface')` wraps the whole composer card
  (`client/lib/features/conversations/presentation/widgets/conversation_input/composer_container.dart:239`),
  including the runtime notice card
  (`client/lib/features/conversations/presentation/widgets/conversation_input/conversation_input_composer.dart:101`).
  The inspect_ui walker consolidates any keyed container and afterwards walks
  only keyed descendants (`client/lib/driver/inspect_ui_extension.dart:225`,
  `:292-308`). `RuntimeNoticeCard` and its `_ActionChip`/`OutlinedButton` rows
  carry no keys, so neither the card nor Retry/Stop/Change Provider can appear
  in the tree.
- Origin: baseline. The walker rule and the unkeyed card both exist on `main`.
- Fix: give the notice card and each action stable keys so the existing walker
  surfaces them; no walker change.

### Origin evidence (same test on branch and main)

Each test was run in a temporary detached `main` worktree (`15ab09f4`) with the
branch test file copied in, never a stash.

- A `a canonical replacement refusal releases the wait it names`: fails on the
  branch (red before the fix) and fails on `main`. The wait is never released
  for this refusal on either side.
- B `a model picked while a runtime notice is active reaches the next message`:
  fails on the branch and fails on `main` (the origin test ran from a copy of
  main's own test file plus only this case). The cause is therefore baseline
  Client code, not the replacement route. The proof test was removed from the
  branch afterwards because B is report-only and the suite must stay green.
- C `every notice action is tappable through its stable key`: fails on `main`
  (no stable keys) and passes on the branch.

### Implementation and verification (writer round)

- [x] Restart reconciliation removed after REVIEW-5 finding 1: it could release an in-flight wait from a stale or partial snapshot; the canonical `error` release and the notice keys stay.
- A: the refusal release moved to
  `client/lib/features/conversations/presentation/bloc/refused_acceptance_release.dart`
  (`releaseRefusedAcceptanceWait`) and now also ends the wait for a canonical
  `error` refusal that names the pending request. An unattributed error
  (missing or empty request id) releases nothing, and the release stays
  device/session scoped.
- C: stable keys on the notice card and each action; no walker change.
- Both allowlisted cubits stayed inside the size ratchet without raising a
  number: `session_cubit.dart` shrank from 1216 to 1169 lines and
  `session_messages_cubit.dart` is unchanged at 1355; the panel is back under
  the 1000 limit.
- Verification durations (concurrent, after merging main `1df5a774`):
  focused Client suites 119 tests in 56 s; Client guards 24 tests in 73 s
  (62 s queue wait behind the focused suite); Client analyzer 8 s.

## Acceptance Criteria

- [x] Given a terminal provider failure, when the turn ends, then the work item
      is blocked/waiting, the runtime notice is present, the request is
      resumable, and no new `failed_turn` row exists. Proven by `a terminal
      provider failure parks the turn with a blocked work item and notice,
      commits no failed_turn row, and the next message replaces it` and `a bare
      provider 500 parks the turn with Retry`.
- [x] Given a blocked conversation, when the user sends a new message, then the failed request is cancelled and a new
      request with the new message starts at once; before and after a daemon restart. Proven by `a new message
      replaces the blocked request...`, `after a daemon restart a new message still replaces the blocked request`,
      and `fresh database images before and after the replacement commit`.
- [x] Given a blocked conversation, when the user presses Retry, then the same request resumes. Proven by `after a
      daemon restart Retry without a new message resumes the parked request` and `replacement rollback retains Retry;
      same-ID resend carries once`.
- [x] Given any provider-failure class, then Retry is shown on the card. The live runs showed the real
      Agent-to-Client round trip for authentication and overload; the rule and Client widget boundary are proven by `scheduled legacy Retry absent
      live, hydrated and in fallback` and `every provider-failure class renders Retry and it dispatches`.
- [x] Given an existing `failed_turn` row, then it is still display-only and
      absent from every provider request payload. Proven by `stored failed_turn
      row is display-only and stripped from the provider projection` and the
      seeded legacy assertion in `a terminal provider failure parks the turn
      with a blocked work item and notice, commits no failed_turn row, and the
      next message replaces it`.
- [x] Automated coverage proves each item above, written red before the fix. Proven by the named tests above and
      the four mutation-red fences in REVIEW-3; the fresh-image test now fails on a lost queued row (REVIEW-4), while
      the publication-order assertion is construction-checked rather than mutation-red.

## Definition of Done

- [x] Decisions O1–O7 above implemented as written. Proven by the named G1-G6 tests, including `post-stream overload
      reopens blocked, no timer, carries both inputs once` and the seeded legacy row tests.
- [x] `fvm dart analyze` clean in `agent/` and `fvm flutter analyze` clean in
      `client/`; focused suites and ratchet guards green. Proven by REVIEW-4 agent
      239 tests + guards (runner 26.441 s, shell 28.900 s) and analyzer 14.386 s;
      Client 89 + guards and analyzer were clean in the unchanged prior run.
- [x] Owning contracts and technical/QA docs updated in the same PR. Proven by
      the diff to `agent_interface_runtime.md`, `communication_protocols.md`,
      `message_edit_retry_ux.md`, and `message_edit_retry_qa.md`; the startup
      claim-failure sentence was corrected in 607bba15.
- [x] Live verification completed on a seeded Test Home with bounded logs; the
      test providers, server and trigger were removed. The coordinator owns
      closing the Test Home.
- [x] Commit author `Sanad Agent <sanad-agent@eaststarai.com>`; no attribution
      trailers, absolute paths, secrets or private infrastructure in tracked
      files. Proven by the branch commit log and `git diff --check`; the review
      commit uses the same identity and this docs/hygiene check.
- [x] Task plan moved to `docs/plans/tasks/done/` and `docs/llms.txt` updated.

## Timing

| Role | Model | Active min | Waiting min | Wait reason | Note |
|---|---|---:|---:|---|---|
| study [run 1] | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 20.9 | 0.0 | - | route terminal-only |
| critic [run 1] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 2.6 | 0.0 | - | route terminal-only |
| writer [run 1] | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 198.4 | 15.9 | rework round | 3 attempts; rework round 15.9m |
| reviewer r1 [run 1] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 5.9 | 0.0 | - | route terminal-only |
| reviewer r2 [run 1] | a51b285d-c36d-403f-b7f1-9b8acdbd420f/gpt-6.2-sol (terminal) | 4.4 | 59.9 | rework round | route terminal-only |
| reviewer r3 [run 1] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 14.1 | 39.2 | rework round | route changed from gpt-6.2-sol |
| critic | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 4.2 | 0.0 | - | route terminal-only |
| writer | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 81.6 | 66.7 | rework round | 3 attempts; route terminal-only; rework round 66.7m |
| reviewer r1 [review-63-final] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 6.7 | 0.0 | - | route terminal-only |
| reviewer r2 [review-63-final] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 6.9 | 90.6 | rework round | route terminal-only |
| reviewer r3 [review-63-final] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 6.7 | 5.5 | rework round | route terminal-only |
| reviewer r4 [review-63-final] | 411a17e1-393e-4c59-b1fa-88575db044ed/deepseek-v4.1-flash (terminal) | 5.6 | 0.3 | rework round | route terminal-only |
| live | 6982859f-48cb-4025-9821-1326b7d332bf/subq-savant-1.4-free (terminal) | 56.6 | 53.9 | rework round | 2 attempts; route terminal-only |

Estimate vs actual: time 300m vs 424.1m wall (two supervisor runs: 258.2m + 165.9m); lines 320 vs 4935; weight 5 vs -; review rounds 7
