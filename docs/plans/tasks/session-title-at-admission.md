---
title: "Conversation title at admission — model upgrade concurrent with the turn"
status: in-review
current_gate: handoff
remaining: "Independent review; no live runtime, provider call, or Client verification was run"
---

# Conversation title at admission

## Goal

A new conversation's model-generated title is produced from the user's opening
message alone, concurrently with the running turn, and replaces the existing
instant placeholder through the existing compare-and-set against that
placeholder plus `pending`. The placeholder still appears immediately, the
title request never delays the turn, terminal delivery, cleanup, or queue
drain, and no second request is made per turn.

## Problem

Title generation was a post-terminal job: a long, tool-heavy turn delayed the
upgrade by the whole turn, so a conversation could stay named with a truncated
slice of its first message for minutes. The owner approved moving the *existing*
background upgrade to start right after admission rather than at turn end, while
keeping the instant placeholder and every existing durability boundary.

## Locked decisions and scope

Accepted direction (owner-approved, unchanged):

- The instant placeholder stays exactly as it is: a bounded slice of the first
  user message persisted with `title_status = pending`; the eager Client
  creation command still carries `title_is_placeholder = true`.
- The model upgrade starts right after turn admission and runs concurrently
  with the turn. It is never awaited by the turn, terminal commit, delivery,
  cleanup, or queue drain.
- One request per admitted turn at most, one in-flight request per session, and
  no second request per turn.
- No new durable state: no schema column, no protocol field, no Client change.

Reference decisions adopted from Hermes (`78a5896c`), adapted to this stack:

- JSON-only reply (`{"title": "..."}`) with tolerant extraction: fenced or
  prefixed JSON first, then a first-line prose fallback, and never a truncated
  structured fragment.
- Reject answer-shaped output (more than about twelve words) and any output that
  echoes the prompt's own examples.
- Ask for 3–7 words, sentence case, and the user's own language; keep technical
  terms, filenames, numbers, and error codes exact; never answer the message.
- Input is the user's opening message only. When the opener carries no text, the
  input is an attachment preview built from the attachment's safe basename and
  kind — never a filesystem reference, so no truncated path can become a title.
- A bare greeting gets a predictable provisional title and must not settle the
  session: the placeholder stays `pending` and a later substantive message
  upgrades it.
- Bounded retry while the session is still `pending` and the turn is a real user
  turn: a small in-memory ceiling, never per-turn forever.
- No same-provider retry after a full-budget timeout.

Limits kept from the current implementation:

- `pending`/`final` durability and the single compare-and-set requiring both the
  captured placeholder and `pending`.
- A manual rename still wins absolutely; deletion and newer winners win too.
- The request stays bound to the session's own adapter, provider instance, and
  model; when that route cannot be resolved no request is made and the title
  stays eligible.
- 30 s timeout, 500-token output bound, 80-character storage cap.
- Fork children, named schedules, explicit titles, and migrated titles stay
  final.
- No session row and no provider request before turn admission.
- No title text and no transcript content in logs. Recovery never invents a
  title: a pending session without a usable persisted opener, without its own
  route, or with a greeting opener stays `pending`.
- Restart recovery finalizes from a persisted user opener alone, because a
  first-message-triggered title no longer guarantees a persisted
  user + assistant exchange.

Out of scope: Client changes, protocol fields, schema columns, auxiliary or
cheaper model routing, platform renames, and any loop/drain semantic change.

## Gates

### G0 — Discovery
- [x] Read `docs/llms.txt`, the root/`agent`/`evolution`/`interfaces/runtime`
      contracts, `docs/technical/agent_runtime.md` (title section),
      `docs/qa_maintenance/session_title_generation_qa.md`, and the current
      owners: `TitleService`, `SessionTitleRefresher`,
      `SessionCreationProjector`, `SessionTurnExecutor.runTurn` (the only call
      site), and `bin/daemon.dart` `_recoverPendingTitlesSafely`.
- [x] Bounded Graphify lookup (`graphify explain SessionTitleRefresher`) to
      confirm the single call site, then direct source for the admission path.
- [x] Confirm the admission seam: `SessionRunOrchestrator` creates the row and
      publishes `session_created`, then admits the turn; the executor's
      `runTurn` owns the first provider call and is therefore the last place
      before the turn can occupy the provider.

### G1 — Title generation from the opener alone
- [x] `TitleService.generateTitle` takes `sessionId` + the opening `Message` and
      returns a typed outcome (generated, greeting, no input, no route, empty,
      rejected, unavailable, timed out) instead of `String?`.
- [x] Opener input: trimmed text bounded to 500 characters, or an attachment
      preview from safe basenames and kinds when the text is empty.
- [x] Bare-greeting detection (bounded token set, ≤ four words) makes no
      provider request and reports the greeting outcome.
- [x] Hermes-derived JSON-only prompt with in-prompt examples for the
      echo-rejection rule.
- [x] Tolerant extraction: fenced/prefixed JSON, then first-line prose, and a
      rejected outcome for a structured fragment that does not parse.
- [x] Reject answer-shaped output above twelve words and exact echoes of the
      prompt's examples; keep the 80-character cap and existing cleaning.
- [x] A failed, empty, rejected, or timed-out attempt returns no title, so the
      persisted placeholder stays `pending` and upgradeable instead of being
      finalized from a failed call.
- [x] Route resolution prefers the session's persisted provider instance and
      model (authoritative at admission and after restart) and falls back to the
      live signature; an unresolved route returns no-route with no request.
- [x] Timeout is reported as its own outcome with the provider instance used, so
      the caller can refuse a same-provider retry.

### G2 — Admission trigger
- [x] `SessionTitleRefresher` owns the concurrent start, the per-session
      in-flight guard, the bounded retry budget, and timeout-provider
      suppression; it publishes `session_updated` only after the
      compare-and-set succeeds.
- [x] `SessionTurnExecutor.runTurn` starts it once, after admission and before
      the turn's first provider call, and never waits for it; the post-terminal
      title block, its in-flight set, and its now-unused `isNewSession`,
      `existingSession`, and `payloadModel` parameters are gone.
- [x] `SessionRunOrchestrator` and `SessionCreationProjector` stop carrying the
      terminal title owner.
- [x] Resumed turns, queued turns, fork children, and schedules never start a
      title upgrade; a session that is already `final` is skipped.
- [x] Bounded retry: at most three attempts per session while it stays
      `pending`, no attempt for a greeting or missing route, and no attempt on
      the provider that already timed out at full budget.

### G3 — Restart recovery from the opener
- [x] `recoverPendingTitles` builds the title from the first persisted user
      message (text or attachments) alone and compare-and-sets as before.
- [x] Recovery skips a greeting, a missing opener, and an unresolvable route
      without writing anything.
- [x] The existing case — a pending session with a persisted user + assistant
      exchange — still generates and finalizes.

### G4 — Verification
- [x] Focused failing-then-passing coverage for: instant placeholder, the
      request starting after admission and before the turn ends, a long
      tool-heavy turn not delaying it, greeting provisional then later upgrade,
      failure keeping the placeholder upgradeable, manual rename winning over a
      late title, restart recovery finalizing from the opener, no request
      without a resolved route, and no transcript in logs.
- [x] `fvm dart analyze` clean; the focused suites named in the evidence.
- [x] File-size ratchet lowered (never raised) for the files this change shrinks.

### G5 — Documentation and handoff
- [x] `docs/technical/agent_runtime.md` title section and owner table updated.
- [x] `docs/qa_maintenance/session_title_generation_qa.md` rewritten for the
      admission trigger, the opener-only input, the rejection rules, the retry
      ceiling, and the failure/recovery behaviour.
- [x] `agent/lib/evolution/AGENTS.md` and
      `agent/lib/interfaces/runtime/AGENTS.md` title laws updated.
- [x] `docs/llms.txt` indexes this page.
- [x] Local commit only, with the exact head and the honest one-shot exit
      statement in the handoff; no push, no PR, no live runtime, no provider
      call, no Home or user data, no release, no private repository.

## Acceptance criteria

- [x] Given a new conversation, when the turn is admitted, then the placeholder
      is published before any title request and its row is `pending`.
- [x] Given a turn that keeps running (including a long tool-heavy one), the
      title request starts while the turn is still streaming, and its
      `session_updated` lands before the terminal answer when the provider
      answers sooner.
- [x] Given a slow or hung title request, the terminal answer, cleanup, and
      queue drain are unaffected.
- [x] Given an opener that is a bare greeting, no provider request is made, the
      row stays `pending` with its placeholder, and a later substantive message
      produces and applies the model title.
- [x] Given a failed, rejected, empty, or timed-out attempt, no title is written
      and the placeholder stays `pending` for a later real user turn.
- [x] Given a manual rename while the request is in flight, the generated title
      loses the compare-and-set and no `session_updated` is emitted.
- [x] Given a daemon restart with a pending session whose only persisted content
      is the user opener, recovery generates and finalizes the title from that
      opener; a greeting or an unresolved route writes nothing.
- [x] Given a session whose own provider route cannot be resolved, no provider
      request is made and the title stays `pending`.
- [x] Given any of the above, no log record carries title text or transcript
      content.

## Definition of Done

- [x] `fvm dart analyze` clean in `agent/`.
- [x] Focused suites pass; no full suite, no live runtime, no provider call.
- [x] Owning documentation and contracts updated in the same change.
- [x] File-size ratchet lowered, never raised.
- [x] Local commit only; no push, PR, or GitHub mutation.
- [x] Handoff states honestly whether `sanad run` one-shot processes can exit
      before the title write lands, and what the user sees when they do.

## Evidence

- `cd agent && fvm dart analyze` → `No issues found!`
- `fvm dart test test/evolution/title_service_test.dart` → 26 passed.
- `fvm dart test test/interfaces/runtime/session_title_refresher_test.dart` →
  7 passed.
- `fvm dart test test/interfaces/runtime/session_title_admission_test.dart` →
  2 passed.
- `fvm dart test test/interfaces/interfaces_test.dart` → 83 passed.
- `fvm dart test test/interfaces/gateway_delivery_routing_test.dart
  test/interfaces/run_session_permission_projection_test.dart
  test/interfaces/compaction_queue_integration_test.dart
  test/guards/file_size_ratchet_guard_test.dart
  test/evolution/session_title_update_test.dart` → 33 passed.
- Mockito mocks regenerated for the changed `TitleService` signature
  (`fvm dart run build_runner build --delete-conflicting-outputs`, 12 outputs).
- Size ratchet lowered, never raised: `session_run_orchestrator.dart` 1557 →
  1547, and `session_turn_executor.dart` dropped under the 1000-line limit so its
  allowlist entry was removed instead of renumbered.
- Documentation updated: `docs/technical/agent_runtime.md` (title section and
  owner table), `docs/technical/agent_interface_runtime.md`,
  `docs/qa_maintenance/session_title_generation_qa.md`,
  `agent/lib/evolution/AGENTS.md`, `agent/lib/interfaces/runtime/AGENTS.md`, and
  this page indexed in `docs/llms.txt`.
- Not run, by instruction: any live runtime, any provider call, any Home or user
  data, any Client suite, E2E, release, or private-repository action.

## Acceptance evidence map

| Acceptance criterion | Test |
| --- | --- |
| Placeholder published first, row `pending` at creation | `session_title_admission_test.dart` › publishes the placeholder first and starts the title mid-turn |
| Title starts at admission, not at turn end; one request per turn | same test (`titleRequests == 1` before and after the terminal answer) |
| Long tool-heavy turn does not gate the title | `session_title_admission_test.dart` › a long tool-heavy turn does not gate the title |
| Greeting keeps a provisional title, later message upgrades it | `session_title_refresher_test.dart` › a greeting stays provisional and a later message upgrades it; `title_service_test.dart` › bare greeting makes no provider request |
| Failure keeps the placeholder upgradeable | `session_title_refresher_test.dart` › a provider failure leaves the placeholder upgradeable |
| Real output written once, never over a manual rename | `session_title_refresher_test.dart` › a manual rename wins over a late generated title; › writes once per attempt and stops after the title is final |
| Restart recovery finalizes from the opener alone | `title_service_test.dart` › restart recovery finalizes from a persisted opener alone; › still finalizes a pending session with an exchange |
| No request without a resolved route | `title_service_test.dart` › skips without a request when no route resolves; `session_title_refresher_test.dart` › makes no request when the session route cannot resolve |
| No transcript or title text in logs | `title_service_test.dart` › a generated title is logged by size, never by text; › a rejected or failed reply is never logged |
| JSON-only handling rejects answers, echoes, fragments | `title_service_test.dart` › rejects answer-shaped output; › rejects an echo of the prompt examples; › rejects a truncated JSON fragment instead of storing it |
| Arabic input survives greeting detection and cleaning | `title_service_test.dart` › bare greeting makes no provider request and writes no title (Arabic greeting); › keeps an Arabic title intact through extraction and cleaning |
| Bounded retry and timeout-provider suppression | `session_title_refresher_test.dart` › spends at most three attempts while the session is pending; › never asks again after a full-budget timeout on that provider |

## One-shot processes and the title write

Yes — a `sanad run` process can exit before the title write lands. An attached
run is safe, because the daemon owns the request and writes the title after the
CLI has exited. `sanad run --standalone` runs the turn in-process: it detaches
the response sink, disposes the orchestrator, closes the state database, and
releases the Home lease at the end of the run, then the CLI entry calls
`exit(result)`. A title request still in flight at that moment is dropped, so
that Home's `state.db` keeps the placeholder with `title_status = pending`. The
user sees the opener-slice placeholder in `sanad sessions list` and in the
Client; it upgrades at the next daemon start on that Home (recovery now works
from the persisted opener alone) or on that conversation's next user message.
The exposure is bounded to short standalone runs and slow or failing title
providers; a long turn usually outlives the request.

## Not proven here

- The same-language rule is a prompt instruction, not a detection: no test
  asserts that an Arabic opener yields an Arabic title, because that requires a
  real model. `title_service_test.dart` proves only that an Arabic greeting is
  recognized as a greeting and that Arabic title text survives extraction and
  cleaning byte-for-byte.
- The 3–7 word range is requested in the prompt and enforced only as an upper
  rejection bound (about twelve words). A shorter non-empty title is accepted
  deliberately, so a two-word title is not rejected as out of range.
- Sentence case is requested in the prompt and not machine-enforced; only prefix
  labels, quotes, and trailing punctuation are normalized.
- No live daemon or Client run: the mid-turn `session_updated` ordering is proven
  against the orchestrator with a mocked platform, not over a real socket.

## Current status

Implementation, focused verification, and documentation are complete in this
worktree. Delivery is a local commit only; independent review is the next step.
