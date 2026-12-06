---
title: "Task 481 — Remote Media Fetch Admission and Retry"
description: "Issue 481: admission-owned hosted conversation media, typed relay failures, one bounded retry for the confirmed transient class, and localized temporary/permanent media surfaces."
---

# Task 481 — Remote Media Fetch Admission and Retry

Issue: [EastStarAI/sanad-agent#481](https://github.com/EastStarAI/sanad-agent/issues/481)
Scope: `client/` only, plus this file, `docs/product/client_interface.md`, the client-owned rows of
`docs/qa_maintenance/view_image_tool_qa.md`, and one paragraph in the hosted-transport subsection of
`docs/technical/multimodal_tool_results_and_view_image.md`. `agent/` is read-only for this task, and so are
that page's other sections.

## Goal

On the hosted (cloud relay) connection, a conversation holding more images than the relay admits stops
failing a subset forever. Hosted conversation media is admitted through one lifetime-owned FIFO at the
transport boundary, a refusal for the one documented transient class is retried exactly once, and the row
then states either a temporary condition with a localized Retry or a known-permanent condition with no
action. Local media, uploads, byte-cache hits, the wire contract, and the 30-second deadline keep their
current behavior.

## Locked decisions

- **Admission owner.** The FIFO lives in `HostedMediaRelayClient`, which is constructed once per
  `SanadSocketService` and lives for the transport's lifetime. It never lives in
  `HostedViewImageMediaRepository` (rebuilt on every `ConversationMediaLoaderResolver.resolve`) and never
  in a widget.
- **Budget.** Two permits (`HostedMediaRelayClient.hostedMediaAdmissionLimit`), matching the coordinator's
  verification that the relay admits two concurrent media streams per requester connection and target
  device and refuses excess as `rate_limited`.
- **Admission scope.** Only `fetchHostedConversationMedia`, which serves both hosted tool images
  (`view_image`, media-bearing `system_screenshot`) and hosted message-attachment media. Uploads
  (`admitHostedAttachments`), the Local authenticated repository, and byte-cache hits are not gated.
- **Deadline.** The existing 30-second route deadline starts when a permit is granted. Queue time never
  counts against it.
- **Cancellation.** A waiter cancelled before admission never emits `conversation_media_fetch`. One route
  emits at most one `conversation_media_cancel`, only while it is still open. No server cancel
  acknowledgement is claimed or awaited, because none exists.
- **Disconnection.** On transport loss, queued and in-flight routes end immediately with a typed
  transport-loss outcome. Nothing is re-emitted automatically and no permit is leaked. Events from an
  older connection generation never complete a newer route.
- **Deadline outcome.** An admitted route that reaches the 30-second deadline ends as its own typed
  `deadlineExceeded` outcome rather than the ambiguous `unavailable`. It is temporary for the reader and
  keeps the manual Retry, but it is never retried by the transport: a silent route is not a documented
  refusal, and only `rate_limited` may re-enter the FIFO on its own.
- **Teardown.** Disposal settles what the boundary still holds — a queued waiter and an in-flight route
  both end as `disconnected` — emits nothing, sends no cancel for a socket it no longer owns, and is
  idempotent. Settlement is called directly instead of through the transport-loss helper, whose
  `_isDisposed` guard exists only to ignore late transport events; permit release also runs before the
  per-route broadcast subscription is detached, because such a cancel future completes only with its
  controller and must never hold a permit.
- **Typed outcomes.** `HostedMediaFailure` with the closed `HostedMediaFailureKind` replaces
  `StateError('Media fetch failed: <code>')`. Presentation classifies through one helper and never parses
  an exception message.
- **Retry budget.** Exactly one automatic retry, only for `rate_limited`, re-admitted through the same
  FIFO so the retry itself competes for a permit. `cancelled`, integrity, authentication, definite `404`,
  `unavailable`, `size_limit`, `invalid_request`, and unknown codes never retry automatically.
- **Presentation classes.** Known permanent (media metadata `availability == false`, or a definite
  `http_404`) renders a permanent sentence with no action. Temporary (`rate_limited` after its bounded
  retry, transport loss, deadline expiry) renders a localized temporary sentence with a Retry control.
  Every other failure keeps the existing generic unavailable sentence with no action.
- **Ambiguity preservation.** The Agent's `unavailable` remains ambiguous: it never claims deletion and
  never retries. No new backend or wire code is introduced.
- **Account generation.** `ConversationMediaByteCache` publishes a monotonic account generation, and the
  hosted repository writes bytes only when the generation it started under is still current, so a fetch
  that lands after a sign-out or account change cannot repopulate hosted entries.
- **Excluded.** The local unconditional cache-write change, disk persistence, a probe of the relay limit,
  and raising the 30-second deadline stay out of scope.

## Gates

### G0 — Typed hosted outcome and lifetime-owned admission

- [x] `hosted_conversation_media.dart` owns the closed `HostedMediaFailureKind` and `HostedMediaFailure`.
- [x] `HostedMediaRelayClient` owns one FIFO with two permits, shared by every hosted media consumer.
- [x] The route deadline starts after admission; queued waiters never emit before a permit is granted.
- [x] A waiter cancelled while queued emits nothing and leaks no permit; an active route emits one cancel.
- [x] Disconnect and superseded-generation events end routes without leaks, and no permit outlives its
      route.
- [x] Disposal settles queued and in-flight requests, emits nothing, refuses later work, and is
      idempotent; the permit is released before the per-route subscription is detached.
- [x] An admitted route with no answer ends as `deadlineExceeded`, classified temporary, and is never
      retried automatically.

### G1 — Bounded retry and cache-generation safety

- [x] `rate_limited` gets exactly one retry, re-admitted through the FIFO; the retry never happens for any
      other class.
- [x] `HostedViewImageMediaRepository` writes bytes only under the account generation it started with.

### G2 — Presentation classes and localized surfaces

- [x] One classifier (`classifyMediaLoadFailure`) maps a failed load to permanent / temporary / unavailable.
- [x] `ViewImageToolCard` and the attachment image card render the three classes with stable keys
      (`view_image_retry`, `user_attachment_retry_<id>`, `view_image_no_longer_available`,
      `user_attachment_no_longer_available_<id>`) and no Arabic literal in Dart.
- [x] `app_en.arb` and `app_ar.arb` carry every new sentence.

### G3 — Regression evidence

- [x] Relay admission suite: mixed load above the bound, FIFO progression, queued/active cancellation,
      refusal, late event, disconnect, deadline-after-admission on fake test time, the typed deadline
      outcome, disposal of queued and in-flight requests, readiness.
- [x] Repository suite: typed classification, retry budget, account-generation guard.
- [x] Widget suite: temporary Retry path (refusal, transport loss, deadline expiry), permanent no-action
      path, generic unavailable, late disposal.

### G4 — Documentation and handoff

- [x] `docs/product/client_interface.md` states the temporary/permanent media behavior.
- [x] Client-owned rows of `docs/qa_maintenance/view_image_tool_qa.md` carry the new matrix rows.
- [x] The hosted-transport subsection of `docs/technical/multimodal_tool_results_and_view_image.md`
      carries one paragraph for the client admission, deadline, and teardown law (retention/pruning
      untouched).
- [x] Analyzer and focused tests recorded; `graphify update .` run in this worktree.

## Acceptance criteria

- [x] Given five mixed hosted media requests (tool images and attachment media), when they are issued at
      once, then at most two `conversation_media_fetch` envelopes are outstanding and every request
      completes in FIFO order.
- [x] Given a queued request whose wait exceeds the route deadline, when a permit is finally granted, then
      the route is still emitted and completes; the deadline is measured from admission only.
- [x] Given a queued request cancelled before admission, when the permit arrives, then no
      `conversation_media_fetch` and no `conversation_media_cancel` reference that route.
- [x] Given an in-flight request cancelled or abandoned for an integrity failure, then exactly one
      `conversation_media_cancel` is emitted for a still-open route and the permit is released.
- [x] Given an admitted route with no answer, when the 30-second deadline elapses on fake test time, then
      the caller receives `deadlineExceeded` and the still-open route asks to stop exactly once.
- [x] Given queued and in-flight requests at the moment the owner is disposed, then each settles with
      `disconnected`, the socket sees no new frame, and a second disposal changes nothing.
- [x] Given a relay refusal `rate_limited`, then the client emits exactly one retry through the FIFO and
      then surfaces a temporary failure; every other refusal class surfaces without a retry.
- [x] Given transport loss, then queued and in-flight routes fail fast, no further envelope is emitted, and
      the next admission still works after reconnect.
- [x] Given an account switch during an in-flight hosted fetch, then the completed bytes are not written to
      the hosted byte cache.
- [x] Given a permanent media condition, then the row states the permanent sentence and offers no action.
- [x] Given a temporary failure, then the row states the localized temporary sentence, and activating its
      Retry control issues one new admitted request and paints the image.
- [x] Given the Local transport, hosted uploads, and byte-cache hits, then admission is unchanged.

## Definition of Done

- [x] `fvm flutter analyze` passes in `client/`.
- [x] Focused relay, repository, and widget suites pass; the bounded output keeps its exit status.
- [x] No `agent/` file, no wire envelope, and no Task 533 file is touched. The only line added to
      `docs/technical/multimodal_tool_results_and_view_image.md` is one paragraph inside the
      hosted-transport subsection; the retention/pruning section is untouched.
- [x] No runtime, Test Home, or supervisor process is started, stopped, or killed by this task.
- [x] Documentation above is updated in the same change.

## Evidence (this worktree, `fix/481-remote-media-fetch` at `61d193a7`)

All commands ran from `client/`; successful output is bounded to its final lines while the exit status is
preserved.

| Command | Result |
|---|---|
| `fvm flutter pub get` | Worktree dependencies resolved (no dependency version changed). |
| `fvm flutter gen-l10n` | Generated catalogs refreshed from the edited ARBs (generated Dart is git-ignored). |
| `fvm flutter analyze` | `No issues found!` |
| `fvm flutter test test/unit/services/hosted_media_relay_client_test.dart` | 14 passed (13 baseline + the disposal regression; the deadline cases now run on fake test time). |
| `fvm flutter test test/unit/conversations/conversation_media_cache_test.dart` | 12 passed. |
| `fvm flutter test test/widget/view_image_media_retry_test.dart` | 9 passed (the deadline-expiry Retry row is new). |
| `fvm flutter test test/unit/services/sanad_socket_service_test.dart test/unit/services/socket_service_decomposition_test.dart` | 54 passed. |
| `fvm flutter test test/guards` | 17 passed. |
| `fvm flutter test test/widget` | 843 passed. |
| `fvm flutter test` | 2963 passed, 3 skipped (full fast suite, baseline revision; not re-run for the review delta). |
| `graphify update .` (worktree root) | Rebuilt 50581 nodes / 73118 edges in the worktree's own `graphify-out`. |

Failing-before evidence is behavioral rather than historical, because the typed outcome and the queue did
not exist before this change: the new suites cannot compile against the previous API at all, and a mutation
check proved the bound is what the test observes — raising `hostedMediaAdmissionLimit` to `100` makes the
five-request case fail with `Expected: an object with length of <2>`, and restoring `2` makes it pass.

The review delta has its own failing-before evidence. The disposal regression fails against the previous
tear-down (`_abandonMediaForTransportLoss` returned early because `_isDisposed` was already set, so the
queued waiter and both in-flight routes stayed pending), and the deadline cases failed as
`Expected: HostedMediaFailureKind:<HostedMediaFailureKind.deadlineExceeded> Actual: <null>` until the route
reported the typed outcome. The same run surfaced a real teardown defect: `_runMediaRoute` awaited a
broadcast subscription's `cancel()` before releasing its permit, and that future completes only with its
controller, so cleanup stalled. Release now precedes detach, and the two deadline cases run on
`flutter_test` fake time (`testWidgets` + `tester.pump`) instead of wall-clock sleeps.

The three focused suites were rerun once more before delivery (analyzer plus 14 relay, 12 cache, and 9 widget
tests) and stayed green on the same tree that was committed.

## Current status

Gate: **G4 closed**, including the review delta. Delivered as one commit on `fix/481-remote-media-fetch` with
a single Draft pull request against `main`; review, protected labels, CI, and merge stay outside this task's
authority.

Live acceptance, performed by the owner outside this worktree and not by any agent run: a remote conversation
containing many images was opened manually in the prepared Test 1 build, and every image loaded on that first
opening without a problem. No refusal counts and no time-to-first-paint numbers were collected, so the
quantitative relay measurement below remains open.

## Follow-ups (out of scope, recorded)

- The rest of `docs/technical/multimodal_tool_results_and_view_image.md` (cache, lightbox, retention) still
  describes those areas without the client admission law; the hosted-transport subsection is now current,
  and any further change to that page belongs to its owner.
- The non-image attachment file card still renders a hard-coded `Unavailable` label; it belongs to the
  tracked remaining-hard-coded-strings inventory, not to this retry scope.
- Whether a transport loss should also be auto-retried is not decided here: only `rate_limited` is a
  documented transient, so transport loss offers the user-initiated Retry and never retries on its own.
- A live hosted-relay measurement (refused-request count and time-to-first-paint on a many-image
  conversation) remains the shared live scenario for a later run.
