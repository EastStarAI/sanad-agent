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
}
