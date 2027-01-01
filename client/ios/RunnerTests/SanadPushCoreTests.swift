import Foundation
import XCTest

#if canImport(Runner)
// The app's test target links the Runner module. The host harness compiles this
// file into the same module as SanadPushCore.swift, so it needs no import.
@testable import Runner
#endif

private final class FakeEngine {}

/// Covers the pure queue, engine-binding, and completion rules without a phone.
final class SanadPushCoreTests: XCTestCase {
    private typealias Core = SanadPushCore<FakeEngine, ([String: String]) -> Void>

    func testAttachReplacesTheEngineAndIgnoresSupersededCalls() {
        let core = Core()
        let first = FakeEngine()
        let second = FakeEngine()
        var unbinds = 0
        let firstBinding = core.attach(engine: first) { unbinds += 1 }
        XCTAssertNotNil(firstBinding)
        XCTAssertTrue(core.listen(firstBinding!, sink: { _ in }))
        // Re-attaching the same engine must not replace its own binding.
        XCTAssertNil(core.attach(engine: first) { unbinds += 1 })

        let secondBinding = core.attach(engine: second) { unbinds += 1 }

        XCTAssertNotNil(secondBinding)
        XCTAssertEqual(unbinds, 1)
        XCTAssertFalse(core.listen(firstBinding!, sink: { _ in }))
        XCTAssertFalse(core.cancel(firstBinding!))
        XCTAssertNil(core.takePendingInteractions(firstBinding!))
        XCTAssertNil(core.peekInitialMessage(firstBinding!))
        XCTAssertFalse(core.acknowledge(firstBinding!, tapId: "tap-1"))
    }

    func testOneBoundedFifoKeepsTheNewestTapsInOrder() {
        let core = Core(maxPendingInteractions: 3)
        let binding = core.attach(engine: FakeEngine()) {}!

        for index in 1...5 {
            let (message, sink) = core.enqueueInteraction(["n": "\(index)"], actionId: "open")
            XCTAssertNil(sink)
            XCTAssertEqual(message[SanadPushContract.tapIdKey], "tap-\(index)")
        }

        let queued = core.takePendingInteractions(binding)
        XCTAssertEqual(queued?.map { $0["n"] }, ["3", "4", "5"])
        XCTAssertEqual(core.peekInitialMessage(binding)?["n"], "3")
    }

    func testAcknowledgeOnlyFromTheActiveEngine() {
        let core = Core()
        let first = core.attach(engine: FakeEngine()) {}!
        let (message, _) = core.enqueueInteraction([:], actionId: "open")
        let tapId = message[SanadPushContract.tapIdKey]!
        let second = core.attach(engine: FakeEngine()) {}!

        XCTAssertFalse(core.acknowledge(first, tapId: tapId))
        XCTAssertEqual(core.takePendingInteractions(second)?.count, 1)
        XCTAssertTrue(core.acknowledge(second, tapId: tapId))
        XCTAssertEqual(core.takePendingInteractions(second)?.count, 0)
        XCTAssertFalse(core.acknowledge(second, tapId: "unknown"))
    }

    func testListenAndCancelAreScopedToTheActiveEngine() {
        let core = Core()
        let first = core.attach(engine: FakeEngine()) {}!
        let second = core.attach(engine: FakeEngine()) {}!

        XCTAssertFalse(core.listen(first, sink: { _ in }))
        XCTAssertNil(core.activeSink())
        XCTAssertTrue(core.listen(second, sink: { _ in }))
        // A superseded engine's cancel must not silence the live one.
        XCTAssertFalse(core.cancel(first))
        XCTAssertNotNil(core.activeSink())
        XCTAssertTrue(core.cancel(second))
        XCTAssertNil(core.activeSink())
    }

    func testTokenAndDisplayMessagesAreCanonical() {
        let core = Core()

        XCTAssertEqual(core.currentToken(), "")
        XCTAssertEqual(
            core.recordToken("abc"),
            ["type": "token", "value": "abc", "provider": "apns"]
        )
        XCTAssertEqual(core.currentToken(), "abc")
        XCTAssertEqual(
            core.displayMessage(["event_id": "e1"]),
            ["event_id": "e1", "type": "message"]
        )
    }

    func testCompletionBelongsToTheFirstResponderEvenWhenItAnswersLater() {
        var completions: [String] = []
        var answer: ((String) -> Void)?
        SanadCallback.forward(
            [
                SanadCallback.Handler(responds: true, deliver: { callback in answer = callback }),
                SanadCallback.Handler(responds: true, deliver: { _ in
                    XCTFail("a later handler must not run")
                }),
            ],
            fallback: "fallback",
            completion: { completions.append($0) }
        )

        // The responder owns the callback, so no early fallback is delivered.
        XCTAssertEqual(completions, [])
        answer?("late")
        XCTAssertEqual(completions, ["late"])
    }

    func testFallbackCompletesOnlyWhenNobodyResponds() {
        var completions: [String] = []
        SanadCallback.forward(
            [SanadCallback.Handler(responds: false, deliver: { _ in
                XCTFail("a non-responder must not run")
            })],
            fallback: "fallback",
            completion: { completions.append($0) }
        )

        XCTAssertEqual(completions, ["fallback"])
    }

    func testAResponderThatNeverAnswersIsNotAnsweredFor() {
        var completions: [String] = []
        SanadCallback.forward(
            [SanadCallback.Handler(responds: true, deliver: { _ in })],
            fallback: "fallback",
            completion: { completions.append($0) }
        )

        XCTAssertEqual(completions, [])
    }

    func testTwoAnswersFromOneHandlerCompleteOnce() {
        var completions: [String] = []
        var answer: ((String) -> Void)?
        SanadCallback.forward(
            [SanadCallback.Handler(responds: true, deliver: { answer = $0 })],
            fallback: "fallback",
            completion: { completions.append($0) }
        )

        answer?("first")
        answer?("second")

        XCTAssertEqual(completions, ["first"])
    }

    func testWithdrawIdentityComesFromTheFlatRelayPayload() {
        let withdraw = SanadPushIdentity.withdraw(fromUserInfo: [
            "sanad_instruction": "withdraw",
            "session_id": "s1",
            "kind": "permission_request",
            "event_id": "ask-1",
            "request_id": "req-1",
        ])

        XCTAssertEqual(
            withdraw,
            SanadPushAskIdentity(
                sessionId: "s1",
                kind: "permission_request",
                eventId: "ask-1",
                requestId: "req-1"
            )
        )
        // An ordinary dispatch or an incomplete identity is not a withdrawal.
        XCTAssertNil(SanadPushIdentity.withdraw(fromUserInfo: ["session_id": "s1"]))
        XCTAssertNil(
            SanadPushIdentity.withdraw(fromUserInfo: [
                "sanad_instruction": "withdraw",
                "session_id": "s1",
            ])
        )
    }

    func testDeliveredIdentityIsReadFromEitherStoredShape() {
        let envelope = #"""
        {"payload":{"session_id":"s1","notification":{"event_id":"ask-1","request_id":"req-1","kind":"user_question"}}}
        """#
        let presented = #"""
        {"event_id":"ask-1","kind":"user_question","session_id":"s1","request_id":"req-1"}
        """#
        let expected = SanadPushAskIdentity(
            sessionId: "s1",
            kind: "user_question",
            eventId: "ask-1",
            requestId: "req-1"
        )

        XCTAssertEqual(SanadPushIdentity.ask(fromUserInfo: ["sanad_envelope": envelope]), expected)
        XCTAssertEqual(SanadPushIdentity.ask(fromUserInfo: ["payload": presented]), expected)
        XCTAssertNil(SanadPushIdentity.ask(fromUserInfo: ["sanad_envelope": "not json"]))
    }

    func testDeliveredResultIdentityIsReadFromEitherStoredShape() {
        // A finished-work copy painted while the app slept carries no ask,
        // but its delivered identity must still parse for tray reconciliation.
        let envelope = #"""
        {"payload":{"session_id":"s1","notification":{"event_id":"evt-1","request_id":"req-1","kind":"completed"}}}
        """#
        let presented = #"""
        {"event_id":"evt-1","kind":"completed","session_id":"s1","request_id":"req-1"}
        """#
        let expected = SanadPushAskIdentity(
            sessionId: "s1",
            kind: "completed",
            eventId: "evt-1",
            requestId: "req-1"
        )

        XCTAssertEqual(SanadPushIdentity.ask(fromUserInfo: ["sanad_envelope": envelope]), expected)
        XCTAssertEqual(SanadPushIdentity.ask(fromUserInfo: ["payload": presented]), expected)
    }

    func testWithdrawalRemovesOnlyItsOwnAsk() {
        let withdraw = SanadPushAskIdentity(
            sessionId: "s1",
            kind: "permission_request",
            eventId: "ask-1",
            requestId: "req-1"
        )

        XCTAssertTrue(SanadPushIdentity.matches(withdraw: withdraw, delivered: withdraw))
        // A newer ask of the same session and kind survives.
        XCTAssertFalse(
            SanadPushIdentity.matches(
                withdraw: withdraw,
                delivered: SanadPushAskIdentity(
                    sessionId: "s1",
                    kind: "permission_request",
                    eventId: "ask-2",
                    requestId: "req-2"
                )
            )
        )
        XCTAssertFalse(
            SanadPushIdentity.matches(
                withdraw: withdraw,
                delivered: SanadPushAskIdentity(
                    sessionId: "s2",
                    kind: "permission_request",
                    eventId: "ask-1",
                    requestId: "req-1"
                )
            )
        )
        // A delivered copy with no event id is kept when the withdrawal has one:
        // nothing proves they are the same ask.
        XCTAssertFalse(
            SanadPushIdentity.matches(
                withdraw: withdraw,
                delivered: SanadPushAskIdentity(
                    sessionId: "s1",
                    kind: "permission_request",
                    eventId: "",
                    requestId: ""
                )
            )
        )
        // With no event id on either side, the request id decides.
        let anonymousWithdraw = SanadPushAskIdentity(
            sessionId: "s1",
            kind: "permission_request",
            eventId: "",
            requestId: "req-1"
        )
        XCTAssertTrue(
            SanadPushIdentity.matches(
                withdraw: anonymousWithdraw,
                delivered: SanadPushAskIdentity(
                    sessionId: "s1",
                    kind: "permission_request",
                    eventId: "",
                    requestId: "req-1"
                )
            )
        )
        XCTAssertFalse(
            SanadPushIdentity.matches(
                withdraw: anonymousWithdraw,
                delivered: SanadPushAskIdentity(
                    sessionId: "s1",
                    kind: "permission_request",
                    eventId: "",
                    requestId: "req-2"
                )
            )
        )
        // A request-id-specific withdrawal must not match an unidentified delivered copy.
        XCTAssertFalse(
            SanadPushIdentity.matches(
                withdraw: anonymousWithdraw,
                delivered: SanadPushAskIdentity(
                    sessionId: "s1",
                    kind: "permission_request",
                    eventId: "",
                    requestId: ""
                )
            )
        )
    }

    func testForwardedPresentationOptionsAreDeliveredUnchanged() {
        var delivered: [String]?
        SanadCallback.forward(
            [SanadCallback.Handler(responds: true, deliver: { callback in
                callback(["banner", "sound"])
            })],
            fallback: [],
            completion: { delivered = $0 }
        )

        XCTAssertEqual(delivered, ["banner", "sound"])
    }

    func testWithdrawalRemovesItsAskBeforeAnswering() {
        let notifications = FakeDeliveredNotifications()
        let own = #"{"session_id":"s1","kind":"permission_request","event_id":"ask-1","request_id":"req-1"}"#
        let newer = #"{"session_id":"s1","kind":"permission_request","event_id":"ask-2","request_id":"req-2"}"#
        notifications.reads = [
            [
                (handle: "newer", userInfo: ["payload": newer]),
                (handle: "own", userInfo: ["payload": own]),
            ],
            [],
        ]
        let withdraw = SanadPushAskIdentity(
            sessionId: "s1",
            kind: "permission_request",
            eventId: "ask-1",
            requestId: "req-1"
        )
        var answers: [Bool] = []
        var removedWhenAnswered: [[String]] = []

        SanadPushWithdrawal.remove(withdraw, from: notifications) { removed in
            removedWhenAnswered = notifications.removed
            answers.append(removed)
        }

        XCTAssertEqual(answers, [true])
        XCTAssertEqual(notifications.removed, [["own"]])
        // The answer comes from the read after the removal, never from remove.
        XCTAssertEqual(removedWhenAnswered, [["own"]])
        XCTAssertEqual(notifications.readCount, 2)
    }

    func testWithdrawalWithNothingDeliveredAnswersWithoutRemoving() {
        let notifications = FakeDeliveredNotifications()
        let withdraw = SanadPushAskIdentity(
            sessionId: "s1",
            kind: "permission_request",
            eventId: "ask-1",
            requestId: "req-1"
        )
        var answers: [Bool] = []

        SanadPushWithdrawal.remove(withdraw, from: notifications) { answers.append($0) }

        XCTAssertEqual(answers, [false])
        XCTAssertTrue(notifications.removed.isEmpty)
        XCTAssertEqual(notifications.readCount, 1)
    }

    func testAskCopyLanePostsAndCancelsQueuedMatchingAskWithoutTouchingWrongKind() {
        let store = FakeAskCopyStore()
        let lane = SanadAskCopyLane(store: store, timeout: 5.0)
        let ask1 = SanadAskCopyIdentity(
            identifier: "s1:permission_request",
            ask: SanadPushAskIdentity(
                sessionId: "s1",
                kind: "permission_request",
                eventId: "ask-1",
                requestId: "req-1",
                deviceId: "dev-a"
            )
        )
        var postOutcome: SanadAskCopyOutcome?
        lane.post(ask1, content: "body") { postOutcome = $0 }
        XCTAssertEqual(store.pendingAdds.count, 1)

        // A queued removal for a different kind must NOT cancel this post.
        var wrongKindOutcome: SanadAskCopyOutcome?
        lane.remove(
            sessionId: "s1",
            kinds: ["user_question"],
            eventId: "ask-1",
            requestId: "req-1"
        ) { wrongKindOutcome = $0 }

        // A queued removal for the matching kind and event DOES cancel it.
        var matchingOutcome: SanadAskCopyOutcome?
        lane.remove(
            sessionId: "s1",
            kinds: ["permission_request"],
            eventId: "ask-1",
            requestId: "req-1"
        ) { matchingOutcome = $0 }

        let ask1Delivered = (
            handle: "s1:permission_request",
            userInfo: ["sanad_envelope": #"{"device_id":"dev-a","payload":{"session_id":"s1","notification":{"kind":"permission_request","event_id":"ask-1","request_id":"req-1"}}}"#]
        )
        store.completeNextAdd(true)
        store.completeNextRead([ask1Delivered])
        store.completeNextRead([ask1Delivered])
        store.completeNextRead([])

        XCTAssertEqual(postOutcome, .cancelled)
        XCTAssertEqual(wrongKindOutcome, .absent)
        XCTAssertEqual(matchingOutcome, .removed)
        XCTAssertEqual(store.removed, [["s1:permission_request"]])
    }

    func testAskCopyLanePostDoesNotCancelWhenNewerPostIsAheadOfRemoval() {
        let store = FakeAskCopyStore()
        let lane = SanadAskCopyLane(store: store, timeout: 5.0)
        let ask1 = SanadAskCopyIdentity(
            identifier: "s1:permission_request",
            ask: SanadPushAskIdentity(
                sessionId: "s1",
                kind: "permission_request",
                eventId: "ask-1",
                requestId: "req-1"
            )
        )
        let ask2 = SanadAskCopyIdentity(
            identifier: "s1:permission_request",
            ask: SanadPushAskIdentity(
                sessionId: "s1",
                kind: "permission_request",
                eventId: "ask-2",
                requestId: "req-2"
            )
        )
        var outcomes: [String] = []
        lane.post(ask1, content: "first") { outcomes.append("1:\($0.rawValue)") }
        lane.post(ask2, content: "second") { outcomes.append("2:\($0.rawValue)") }
        lane.remove(
            sessionId: "s1",
            kinds: ["permission_request"],
            eventId: "ask-1",
            requestId: "req-1"
        ) { outcomes.append("rm:\($0.rawValue)") }

        store.completeNextAdd(true)
        store.completeNextAdd(true)
        store.completeNextRead([
            (
                handle: "s1:permission_request",
                userInfo: ["sanad_envelope": #"{"payload":{"session_id":"s1","notification":{"kind":"permission_request","event_id":"ask-2","request_id":"req-2"}}}"#]
            ),
        ])

        XCTAssertEqual(outcomes, ["1:superseded", "2:posted", "rm:absent"])
        XCTAssertTrue(store.removed.isEmpty)
    }

    func testAskCopyLaneSilentWithdrawalWaitsForInFlightPost() {
        let store = FakeAskCopyStore()
        let lane = SanadAskCopyLane(store: store, timeout: 5.0)
        let ask1 = SanadAskCopyIdentity(
            identifier: "s1:permission_request",
            ask: SanadPushAskIdentity(
                sessionId: "s1",
                kind: "permission_request",
                eventId: "ask-1",
                requestId: "req-1"
            )
        )
        let withdraw = SanadPushAskIdentity(
            sessionId: "s1",
            kind: "permission_request",
            eventId: "ask-1",
            requestId: "req-1"
        )
        var postOutcome: SanadAskCopyOutcome?
        var withdrawAnswers: [Bool] = []

        lane.post(ask1, content: "body") { postOutcome = $0 }
        lane.withdraw(withdraw) { withdrawAnswers.append($0) }

        // Withdrawal must NOT answer false before the in-flight post settles.
        XCTAssertTrue(withdrawAnswers.isEmpty)

        store.completeNextAdd(true)
        store.completeNextRead([
            (
                handle: "s1:permission_request",
                userInfo: ["sanad_envelope": #"{"payload":{"session_id":"s1","notification":{"kind":"permission_request","event_id":"ask-1","request_id":"req-1"}}}"#]
            ),
        ])
        store.completeNextRead([])

        XCTAssertEqual(postOutcome, .cancelled)
        XCTAssertEqual(withdrawAnswers, [true])
        XCTAssertEqual(store.removed.first, ["s1:permission_request"])
    }

    func testAskCopyLaneBoundsStalledAddAndWithdrawalCallbacksAndReconcilesLateAdd() {
        let store = FakeAskCopyStore()
        let scheduler = ManualTimeoutScheduler()
        let lane = SanadAskCopyLane(
            store: store,
            timeout: 1.0,
            scheduleTimeout: scheduler.schedule
        )
        let ask1 = SanadAskCopyIdentity(
            identifier: "s1:permission_request",
            ask: SanadPushAskIdentity(
                sessionId: "s1",
                kind: "permission_request",
                eventId: "ask-1",
                requestId: "req-1"
            )
        )
        var firstOutcomes: [SanadAskCopyOutcome] = []
        var withdrawAnswers: [Bool] = []

        lane.post(ask1, content: "body") { firstOutcomes.append($0) }
        lane.withdraw(ask1.ask) { withdrawAnswers.append($0) }

        // Stall the add callback; timeout answers .failed once and advances to withdraw.
        scheduler.fireNext()
        XCTAssertEqual(firstOutcomes, [.failed])
        XCTAssertEqual(store.pendingReads.count, 1)

        // Stall the withdraw read too; timeout answers false once.
        scheduler.fireNext()
        XCTAssertEqual(withdrawAnswers, [false])

        // Now the late add finally finishes with success: reconcile queues a fresh read and removes exact match.
        store.completeNextAdd(true)
        XCTAssertEqual(store.pendingReads.count, 2)
        // Complete the stalled withdraw read (must be ignored), then the reconcile read.
        store.completeNextRead([])
        store.completeNextRead([
            (
                handle: "s1:permission_request",
                userInfo: ["sanad_envelope": #"{"payload":{"session_id":"s1","notification":{"kind":"permission_request","event_id":"ask-1","request_id":"req-1"}}}"#]
            ),
        ])
        XCTAssertEqual(firstOutcomes, [.failed])
        XCTAssertEqual(withdrawAnswers, [false])
        XCTAssertEqual(store.removed, [["s1:permission_request"]])
    }

    func testDeviceIdPreventsCrossAgentMatch() {
        let agentA = SanadPushAskIdentity(
            sessionId: "s1",
            kind: "permission_request",
            eventId: "ask-1",
            requestId: "req-1",
            deviceId: "dev-a"
        )
        let agentB = SanadPushAskIdentity(
            sessionId: "s1",
            kind: "permission_request",
            eventId: "ask-1",
            requestId: "req-1",
            deviceId: "dev-b"
        )
        XCTAssertFalse(SanadPushIdentity.matches(withdraw: agentA, delivered: agentB))
        XCTAssertTrue(SanadPushIdentity.matches(withdraw: agentA, delivered: agentA))
    }

    func testAHeldPressReleasesOnceWhenDartAcknowledgesIt() {
        let host = FakePressHoldHost()
        let holds = host.makeHold()
        var releases = 0

        holds.hold(tapId: "tap-1") { releases += 1 }

        XCTAssertEqual(holds.pendingCount, 1)
        XCTAssertEqual(host.begun.count, 1)
        XCTAssertTrue(holds.release(tapId: "tap-1"))
        XCTAssertEqual(releases, 1)
        XCTAssertEqual(host.ended, host.begun)

        // A late limit, expiration, or repeated acknowledgement changes nothing.
        host.fireTimeout()
        host.expire(token: host.begun[0])
        XCTAssertFalse(holds.release(tapId: "tap-1"))
        XCTAssertEqual(releases, 1)
        XCTAssertEqual(host.ended.count, 1)
        XCTAssertEqual(holds.pendingCount, 0)
    }

    func testAPressDroppedByTheFifoReleasesItsHoldOnce() {
        let host = FakePressHoldHost()
        let holds = host.makeHold()
        let core = Core(maxPendingInteractions: 1)
        _ = core.attach(engine: FakeEngine()) {}
        var releases = 0

        let (first, _) = core.enqueueInteraction(["n": "1"], actionId: "allow_once") { tapId in
            holds.release(tapId: tapId)
        }
        let firstTapId = first[SanadPushContract.tapIdKey]!
        holds.hold(tapId: firstTapId) { releases += 1 }

        // The bounded FIFO drops the oldest press, which can never be acknowledged.
        let (second, _) = core.enqueueInteraction(["n": "2"], actionId: "deny") { tapId in
            holds.release(tapId: tapId)
        }

        XCTAssertNotEqual(second[SanadPushContract.tapIdKey], firstTapId)
        XCTAssertEqual(releases, 1)
        XCTAssertEqual(host.ended.count, 1)
        XCTAssertEqual(holds.pendingCount, 0)
        // Neither expiration nor a late release repeats the dropped press.
        host.expire(token: host.begun[0])
        XCTAssertFalse(holds.release(tapId: firstTapId))
        XCTAssertEqual(releases, 1)
    }

    func testAPressReleasedByTheHoldLimitEndsItsBackgroundTaskOnce() {
        let host = FakePressHoldHost()
        let holds = host.makeHold()
        var releases = 0

        holds.hold(tapId: "tap-1") { releases += 1 }

        XCTAssertEqual(host.scheduledDelays, [SanadPushContract.pressHoldLimit])
        host.fireTimeout()

        XCTAssertEqual(releases, 1)
        XCTAssertEqual(host.ended, host.begun)
        XCTAssertFalse(holds.release(tapId: "tap-1"))
        host.expire(token: host.begun[0])
        XCTAssertEqual(releases, 1)
    }

    func testBackgroundTaskExpirationReleasesAPressOnce() {
        let host = FakePressHoldHost()
        let holds = host.makeHold()
        var releases = 0

        holds.hold(tapId: "tap-1") { releases += 1 }
        host.expire(token: host.begun[0])

        XCTAssertEqual(releases, 1)
        XCTAssertEqual(host.ended, host.begun)
        XCTAssertFalse(holds.release(tapId: "tap-1"))
        host.fireTimeout()
        XCTAssertEqual(releases, 1)
        XCTAssertEqual(host.ended.count, 1)
    }

    func testTwoHeldPressesReleaseIndependentlyAndOnce() {
        let host = FakePressHoldHost()
        let holds = host.makeHold()
        var firstReleases = 0
        var secondReleases = 0

        holds.hold(tapId: "tap-1") { firstReleases += 1 }
        holds.hold(tapId: "tap-2") { secondReleases += 1 }
        XCTAssertEqual(holds.pendingCount, 2)
        XCTAssertEqual(host.begun.count, 2)

        // Acknowledging one press releases only that press's completion and task.
        XCTAssertTrue(holds.release(tapId: "tap-2"))
        XCTAssertEqual(firstReleases, 0)
        XCTAssertEqual(secondReleases, 1)
        XCTAssertEqual(host.ended, [host.begun[1]])

        // The other press releases at its own limit, and its neighbour's late
        // timer is a no-op.
        host.fireTimeout(at: 0)
        XCTAssertEqual(firstReleases, 1)
        XCTAssertEqual(host.ended.count, 2)
        host.fireTimeout()
        XCTAssertEqual(firstReleases, 1)
        XCTAssertEqual(secondReleases, 1)
        XCTAssertEqual(holds.pendingCount, 0)
    }

    func testEnvelopeFromPresentationPayloadConvertsAskOnly() {
        let askPayload = #"{"v":1,"event_id":"evt-9","kind":"permission_request","urgency":"high","session_id":"s1","request_id":"req-9","device_id":"dev-1","title":"Approve","body":"Run ls","expires_at":"2026-01-01T13:00:00Z","actions":[{"id":"allow_once"}]}"#
        let converted = SanadPushIdentity.envelopeFromPresentationPayload(["payload": askPayload])
        XCTAssertNotNil(converted)
        let identity = SanadPushIdentity.ask(fromUserInfo: ["sanad_envelope": converted ?? ""])
        XCTAssertEqual(
            identity,
            SanadPushAskIdentity(
                sessionId: "s1",
                kind: "permission_request",
                eventId: "evt-9",
                requestId: "req-9",
                deviceId: "dev-1"
            )
        )

        let resultPayload = #"{"v":1,"event_id":"evt-10","kind":"completed","session_id":"s1"}"#
        XCTAssertNil(SanadPushIdentity.envelopeFromPresentationPayload(["payload": resultPayload]))
        XCTAssertNil(SanadPushIdentity.envelopeFromPresentationPayload(["payload": "not json"]))
    }
}

/// Delivered notifications with a recorded order of reads and removals.
private final class FakeDeliveredNotifications: SanadDeliveredNotifications {
    var reads: [[(handle: String, userInfo: [String: String])]] = []
    private(set) var removed: [[String]] = []
    private(set) var readCount = 0

    func delivered(_ body: @escaping ([(handle: String, userInfo: [String: String])]) -> Void) {
        readCount += 1
        body(reads.isEmpty ? [] : reads.removeFirst())
    }

    func remove(handles: [String]) {
        removed.append(handles)
    }
}

private final class FakePressHoldHost {
    private(set) var begun: [Int] = []
    private(set) var ended: [Int] = []
    private(set) var timeouts: [(delay: TimeInterval, work: () -> Void)] = []
    private var expirations: [Int: () -> Void] = [:]

    var scheduledDelays: [TimeInterval] { timeouts.map(\.delay) }

    func makeHold() -> SanadPressHold<Int> {
        SanadPressHold(
            limit: SanadPushContract.pressHoldLimit,
            scheduleTimeout: { [weak self] delay, work in
                self?.timeouts.append((delay, work))
            },
            beginBackgroundTask: { [weak self] expiration in
                guard let self else { return nil }
                let token = self.begun.count + 1
                self.begun.append(token)
                self.expirations[token] = expiration
                return token
            },
            endBackgroundTask: { [weak self] token in
                self?.ended.append(token)
            }
        )
    }

    func fireTimeout(at index: Int = 0) {
        let entry = timeouts.remove(at: index)
        entry.work()
    }

    func expire(token: Int) {
        expirations[token]?()
    }
}

private final class ManualTimeoutScheduler {
    private var callbacks: [() -> Void] = []

    func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        callbacks.append(work)
    }

    func fireNext() {
        guard !callbacks.isEmpty else { return }
        callbacks.removeFirst()()
    }
}

private final class FakeAskCopyStore: SanadAskCopyStore {
    typealias Content = String
    var pendingReads: [([(handle: String, userInfo: [String: String])]) -> Void] = []
    var pendingAdds: [(identifier: String, content: String, completion: (Bool) -> Void)] = []
    private(set) var removed: [[String]] = []

    func delivered(_ body: @escaping ([(handle: String, userInfo: [String: String])]) -> Void) {
        pendingReads.append(body)
    }

    func add(identifier: String, content: String, completion: @escaping (Bool) -> Void) {
        pendingAdds.append((identifier, content, completion))
    }

    func remove(handles: [String]) {
        removed.append(handles)
    }

    func completeNextAdd(_ ok: Bool) {
        let entry = pendingAdds.removeFirst()
        entry.completion(ok)
    }

    func completeNextRead(_ entries: [(handle: String, userInfo: [String: String])]) {
        let body = pendingReads.removeFirst()
        body(entries)
    }
}
