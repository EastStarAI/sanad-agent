import Flutter
import UIKit
import XCTest

#if canImport(Runner)
@testable import Runner
#endif

/// A plugin that claims the silent-push callback, as a real one would.
private final class BackgroundPushPlugin: NSObject, FlutterApplicationLifeCycleDelegate {
    var answer: UIBackgroundFetchResult = .newData
    private(set) var arrivals = 0

    @objc func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        arrivals += 1
        completionHandler(answer)
    }
}

/// The application delegate's silent-push entry point.
final class RunnerAppDelegateTests: XCTestCase {
    private let selector = #selector(
        UIApplicationDelegate.application(_:didReceiveRemoteNotification:fetchCompletionHandler:)
    )

    /// One unique identity per call, so a delivered notification left by
    /// another run can never match.
    private func withdrawalPayload() -> [AnyHashable: Any] {
        [
            "aps": ["content-available": 1],
            "sanad_instruction": "withdraw",
            "session_id": UUID().uuidString,
            "kind": "permission_request",
            "event_id": "ask-1",
            "request_id": "req-1",
        ]
    }

    private func ordinaryPayload() -> [AnyHashable: Any] {
        ["aps": ["content-available": 1], "session_id": UUID().uuidString]
    }

    /// Calls the real handler and records every answer it gives.
    private func answers(
        of delegate: AppDelegate,
        to userInfo: [AnyHashable: Any]
    ) -> [UIBackgroundFetchResult] {
        let answered = expectation(description: "completion")
        let lock = NSLock()
        var results: [UIBackgroundFetchResult] = []
        delegate.application(UIApplication.shared, didReceiveRemoteNotification: userInfo) { result in
            lock.lock()
            results.append(result)
            lock.unlock()
            answered.fulfill()
        }
        wait(for: [answered], timeout: 5)
        // Let a late second answer land before the count is read.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        lock.lock()
        defer { lock.unlock() }
        return results
    }

    func testTheRealApplicationDelegateAnswersTheSilentPushSelector() {
        XCTAssertTrue(UIApplication.shared.delegate is AppDelegate)
        XCTAssertTrue(UIApplication.shared.delegate?.responds(to: selector) ?? false)
    }

    func testTheSelectorIsAnsweredWithNoPluginOrEngine() {
        // No engine and no plugin exists on a fresh delegate, so only the
        // delegate's own override can answer this selector.
        XCTAssertTrue(AppDelegate().responds(to: selector))
    }

    func testAWithdrawalAnswersExactlyOnce() {
        XCTAssertEqual(answers(of: AppDelegate(), to: withdrawalPayload()), [.noData])
    }

    func testAnOrdinaryPushAnswersExactlyOnceWhenNoPluginTakesIt() {
        XCTAssertEqual(answers(of: AppDelegate(), to: ordinaryPayload()), [.noData])
    }

    func testAPluginTakingThePushOwnsTheSingleAnswer() {
        let delegate = AppDelegate()
        let plugin = BackgroundPushPlugin()
        plugin.answer = .newData
        (delegate as FlutterAppLifeCycleProvider).add(plugin)

        XCTAssertEqual(answers(of: delegate, to: ordinaryPayload()), [.newData])
        XCTAssertEqual(plugin.arrivals, 1)
    }
}
