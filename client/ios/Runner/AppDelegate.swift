import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
        // Installed before the engine exists: the response of a tap that started
        // this process is delivered right after launch, and a delegate set only
        // at engine initialization would lose it. The bridge buffers it.
        SanadPushBridge.installNotificationDelegate()
        return launched
    }

    /// With the UIScene life cycle the `FlutterViewController` comes from the
    /// storyboard and the engine is created implicitly, so plugins have to be
    /// registered on the engine bridge instead of on the app delegate.
    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
        // The push bridge is registered after the plugins so the notification
        // delegate wraps whatever chain they installed instead of replacing it.
        if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SanadPushBridge") {
            SanadPushBridge.register(with: registrar)
        }
        if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SanadPermissionsChannel") {
            Self.registerPermissionsChannel(with: registrar)
        }
        // Idempotent: re-wraps whatever delegate the engine or a plugin set
        // during initialization, keeping the launch-time chain intact.
        SanadPushBridge.installNotificationDelegate()
    }

    private static func registerPermissionsChannel(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: "com.eaststarai.sanad/permissions",
            binaryMessenger: registrar.messenger()
        )
        channel.setMethodCallHandler { call, result in
            guard call.method == "checkNotificationAuthorization" else {
                result(FlutterMethodNotImplemented)
                return
            }
            // The plugin flattens UNAuthorizationStatus; undecided is only visible here.
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                let answer: String
                switch settings.authorizationStatus {
                case .notDetermined: answer = "notDetermined"
                case .denied: answer = "denied"
                case .authorized, .provisional, .ephemeral: answer = "granted"
                @unknown default: answer = "unavailable"
                }
                DispatchQueue.main.async { result(answer) }
            }
        }
    }

    /// APNs hands the device token to the application delegate. The bridge keeps
    /// a copy for Dart, and the super call keeps the plugin chain: other plugins
    /// still receive the registration callback through the life-cycle delegate.
    override func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        SanadPushBridge.handleDeviceToken(deviceToken)
        super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
    }

    override func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        SanadPushBridge.handleRegistrationFailure(error)
        super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
    }

    /// UIKit asks this before calling the background handler. The engine
    /// answers NO unless a plugin implements the selector, and a silent push
    /// can start the process with no engine or plugin at all, so this one
    /// selector is answered here. Every other selector keeps the engine's
    /// answer.
    override func responds(to aSelector: Selector!) -> Bool {
        if aSelector == #selector(
            UIApplicationDelegate.application(_:didReceiveRemoteNotification:fetchCompletionHandler:)
        ) {
            return true
        }
        return super.responds(to: aSelector)
    }

    /// A silent (`content-available`) push may arrive with no engine at all, so
    /// the bridge answers a withdrawal natively: it removes the delivered
    /// notification the identity names.
    ///
    /// The completion is answered exactly once either way.
    override func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let once = CompletionOnce(completionHandler)
        if SanadPushBridge.handleBackgroundArrival(userInfo, completion: { once.call($0) }) {
            return
        }
        // Nothing is forwarded: no plugin implements this callback, and the
        // engine never reports that none took it. A plugin that starts using
        // silent pushes needs its own forwarding here.
        once.call(.noData)
    }
}

/// The iOS half of the mobile push boundary.
///
/// The Dart side owns every notification rule; this part only moves bytes between
/// APNs and the Flutter engine, and holds the state the engine needs before Dart
/// can be involved: the device token and the unacknowledged taps.
///
/// Two facts shape the implementation and are recorded in
/// `docs/technical/mobile_push_delivery.md`:
///
/// - No provider credentials live here. APNs identifies the app by its signing
///   identity and the `aps-environment` entitlement, so nothing secret ships in
///   the bundle and no third-party push SDK is linked.
/// - The foreground case has one presentation owner. The operating system asks
///   this app before Dart sees the arrival, so the bridge forwards the payload to
///   the Dart pipeline and answers "present nothing": the Client then applies its
///   foreground rule (in-app only for the session on screen, a heads-up banner
///   otherwise) and raises exactly one entry carrying the copy that came over the
/// socket, deduplicated against it by `event_id`.
final class SanadPushBridge: NSObject, FlutterPlugin, FlutterStreamHandler {
    static let methodChannelName = "com.eaststarai.sanad/mobilePush"
    static let eventChannelName = "com.eaststarai.sanad/mobilePushEvents"

    private typealias Core = SanadPushCore<SanadPushBridge, FlutterEventSink>

    /// One core for the process: the token and the unacknowledged taps outlive
    /// both the engine and this plugin instance.
    private static let core = Core()

    /// One hold registry for the process: a pressed action keeps the system
    /// completion handler and background time while Dart answers, even across
    /// an engine replacement, until its `tap_id` is acknowledged or released.
    private static let pressHolds = SanadPressHold<UIBackgroundTaskIdentifier>(
        limit: SanadPushContract.pressHoldLimit,
        scheduleTimeout: { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        },
        beginBackgroundTask: { expiration in
            let token = UIApplication.shared.beginBackgroundTask(expirationHandler: expiration)
            return token == .invalid ? nil : token
        },
        endBackgroundTask: { token in
            UIApplication.shared.endBackgroundTask(token)
        }
    )

    /// One serial lane for the process: posts, removals, and silent withdrawals
    /// of ask copies are ordered against each other with bounded waits.
    private static let askCopies = SanadAskCopyLane(store: SystemNotificationStore())
    private static var notificationDelegate: SanadNotificationDelegate?

    /// This engine's registration; only the active binding may act.
    private var binding: Core.Binding?

    static func register(with registrar: FlutterPluginRegistrar) {
        let bridge = SanadPushBridge()

        let methods = FlutterMethodChannel(
            name: methodChannelName,
            binaryMessenger: registrar.messenger()
        )
        registrar.addMethodCallDelegate(bridge, channel: methods)

        let events = FlutterEventChannel(
            name: eventChannelName,
            binaryMessenger: registrar.messenger()
        )
        events.setStreamHandler(bridge)

        // Attaching retires the previous engine's binding: its channels are
        // cleared and its later listen/cancel/ack calls are ignored.
        bridge.binding = core.attach(engine: bridge) {
            methods.setMethodCallHandler(nil)
            events.setStreamHandler(nil)
        }
    }

    // MARK: - FlutterPlugin

    func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let binding = binding else {
            result(FlutterMethodNotImplemented)
            return
        }
        switch call.method {
        case "currentToken":
            result(["value": Self.core.currentToken(), "provider": "apns"])
        case "ensureRegistration":
            // Registering for remote notifications is what obtains the APNs
            // token. It does not ask the user for permission: Dart asks once
            // after sign-in in the foreground when never asked, and Settings
            // stays the way to change it afterwards.
            DispatchQueue.main.async {
                UIApplication.shared.registerForRemoteNotifications()
            }
            result(nil)
        case "takeInitialMessage":
            // A non-destructive peek, the same contract as the Android bridge.
            result(Self.core.peekInitialMessage(binding))
        case "takePendingInteractions":
            result(Self.core.takePendingInteractions(binding) ?? [])
        case "ackInteraction":
            let tapId = (call.arguments as? [String: Any])?[SanadPushContract.tapIdKey] as? String ?? ""
            let acknowledged = Self.core.acknowledge(binding, tapId: tapId)
            if acknowledged {
                // Dart finished with this press (answered or opened): release
                // its held completion handler and background task exactly once.
                Self.pressHolds.release(tapId: tapId)
            }
            result(acknowledged)
        case "setVisibleSession":
            // Dart decides foreground presentation; the mirror is accepted so
            // both platforms answer the same channel contract.
            result(nil)
        case "deliveredAsks":
            // Identity only: the Dart side removes the asks of the
            // conversation that becomes visible.
            UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
                let records: [[String: String]] = delivered.compactMap { entry in
                    guard
                        let ask = SanadPushIdentity.ask(
                            fromUserInfo: SanadPushBridge.flatten(
                                entry.request.content.userInfo
                            )
                        )
                    else { return nil }
                    return [
                        "handle": entry.request.identifier,
                        "session_id": ask.sessionId,
                        "kind": ask.kind,
                        "event_id": ask.eventId,
                        "request_id": ask.requestId,
                        "device_id": ask.deviceId,
                    ]
                }
                DispatchQueue.main.async { result(records) }
            }
        case "removeDeliveredAsks":
            let arguments = call.arguments as? [String: Any] ?? [:]
            if let asks = arguments["asks"] as? [[String: Any]], !asks.isEmpty {
                let group = DispatchGroup()
                for entry in asks {
                    let kind = entry["kind"] as? String
                    group.enter()
                    Self.askCopies.remove(
                        sessionId: entry["session_id"] as? String ?? "",
                        kinds: (kind?.isEmpty == false) ? [kind!] : nil,
                        eventId: entry["event_id"] as? String,
                        requestId: entry["request_id"] as? String,
                        deviceId: entry["device_id"] as? String,
                        allowWholeSession: false
                    ) { _ in
                        group.leave()
                    }
                }
                group.notify(queue: .main) { result(nil) }
                return
            }
            let handles = arguments["handles"] as? [String] ?? []
            UNUserNotificationCenter.current()
                .removeDeliveredNotifications(withIdentifiers: handles)
            result(nil)
        case "removeAskCopies":
            let arguments = call.arguments as? [String: Any] ?? [:]
            let kinds = (arguments["kinds"] as? [String]).map { Set($0) }
                ?? (arguments["kind"] as? String).flatMap { $0.isEmpty ? nil : Set([$0]) }
            let eventId = arguments["event_id"] as? String
            let requestId = arguments["request_id"] as? String
            let allowWholeSession = (eventId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                && (requestId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                && (arguments["allow_whole_session"] as? Bool == true)
            Self.askCopies.remove(
                sessionId: arguments["session_id"] as? String ?? "",
                kinds: kinds,
                eventId: eventId,
                requestId: requestId,
                deviceId: arguments["device_id"] as? String,
                allowWholeSession: allowWholeSession
            ) { _ in
                result(nil)
            }
        case "postAskCopy":
            guard let arguments = call.arguments as? [String: Any] else {
                result(SanadAskCopyOutcome.failed.rawValue)
                return
            }
            Self.postAskCopy(arguments) { outcome in
                result(outcome.rawValue)
            }
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: - FlutterStreamHandler

    func onListen(
        withArguments arguments: Any?,
        eventSink events: @escaping FlutterEventSink
    ) -> FlutterError? {
        guard let binding = binding else { return nil }
        Self.core.listen(binding, sink: events)
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        guard let binding = binding else { return nil }
        Self.core.cancel(binding)
        return nil
    }

    // MARK: - Native entry points

    /// Installs the per-event presentation decision.
    ///
    /// The existing chain is preserved: whatever the engine or another plugin had
    /// installed keeps receiving the callbacks for the notifications it owns, so
    /// taking over the delegate cannot silence local notifications.
    static func installNotificationDelegate() {
        let center = UNUserNotificationCenter.current()
        guard !(center.delegate is SanadNotificationDelegate) else { return }
        let delegate = SanadNotificationDelegate(previous: center.delegate)
        notificationDelegate = delegate
        center.delegate = delegate
    }

    static func handleDeviceToken(_ data: Data) {
        let token = data.map { String(format: "%02x", $0) }.joined()
        emit(core.recordToken(token))
    }

    static func handleRegistrationFailure(_ error: Error) {
        // Diagnostic only: there is no token to register, and the Dart side
        // keeps reporting that no token exists.
        NSLog("Sanad push registration failed: %@", error.localizedDescription)
    }

    /// Removes the delivered notification one silent withdrawal names and
    /// answers the system exactly once.
    ///
    /// Runs with no Flutter engine: a background push can start the process.
    /// Matching is by ask identity, so a withdrawal that arrives first or twice
    /// removes nothing and a newer ask of the same session survives. Returns
    /// whether the push was a withdrawal this build understood.
    @discardableResult
    static func handleBackgroundArrival(
        _ userInfo: [AnyHashable: Any],
        completion: @escaping (UIBackgroundFetchResult) -> Void
    ) -> Bool {
        let flat = flatten(userInfo)
        guard let withdraw = SanadPushIdentity.withdraw(fromUserInfo: flat) else {
            return false
        }
        // Routed through the ask-copy lane so a withdrawal waits for an in-flight
        // post instead of replying .noData before the withdrawn ask appears.
        Self.askCopies.withdraw(withdraw) { removed in
            completion(removed ? .newData : .noData)
        }
        return true
    }

    /// Presents one background ask natively under the relay's shared identity.
    private static func postAskCopy(
        _ arguments: [String: Any],
        answer: @escaping (SanadAskCopyOutcome) -> Void
    ) {
        let envelope = arguments["envelope"] as? String ?? ""
        guard
            !envelope.isEmpty,
            let identifier = arguments["identifier"] as? String,
            !identifier.isEmpty,
            let ask = SanadPushIdentity.ask(fromUserInfo: [
                SanadPushIdentity.envelopeKey: envelope,
                "session_id": arguments["session_id"] as? String ?? "",
                "device_id": arguments["device_id"] as? String ?? "",
            ])
        else {
            answer(.failed)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = arguments["title"] as? String ?? ""
        content.body = arguments["body"] as? String ?? ""
        if let category = arguments["category"] as? String, !category.isEmpty {
            content.categoryIdentifier = category
        }
        if let thread = arguments["thread"] as? String, !thread.isEmpty {
            content.threadIdentifier = thread
        }
        if arguments["sound"] as? Bool == true {
            content.sound = .default
        }
        var userInfo: [String: Any] = [
            SanadPushIdentity.envelopeKey: envelope,
            "session_id": ask.sessionId,
            SanadPushIdentity.localAskKey: "1",
        ]
        if !ask.deviceId.isEmpty {
            userInfo["device_id"] = ask.deviceId
        }
        content.userInfo = userInfo
        askCopies.post(
            SanadAskCopyIdentity(identifier: identifier, ask: ask),
            content: content,
            answer: answer
        )
    }

    /// Whether this notification carries the canonical envelope (relay or local ask copy).
    static func isEnvelopeCopy(_ request: UNNotificationRequest) -> Bool {
        flatten(request.content.userInfo)[SanadPushIdentity.envelopeKey] != nil
    }

    /// Whether this notification was posted locally by [postAskCopy].
    static func isLocalAskCopy(_ request: UNNotificationRequest) -> Bool {
        !(request.trigger is UNPushNotificationTrigger)
            && flatten(request.content.userInfo)[SanadPushIdentity.localAskKey] == "1"
    }

    /// `UNUserNotificationCenter` as the lane's delivered store.
    private struct SystemNotificationStore: SanadAskCopyStore, SanadDeliveredNotifications {
        func delivered(
            _ body: @escaping ([(handle: String, userInfo: [String: String])]) -> Void
        ) {
            UNUserNotificationCenter.current().getDeliveredNotifications { entries in
                let records = entries.map {
                    (
                        handle: $0.request.identifier,
                        userInfo: SanadPushBridge.flatten($0.request.content.userInfo)
                    )
                }
                DispatchQueue.main.async { body(records) }
            }
        }

        func add(
            identifier: String,
            content: UNNotificationContent,
            completion: @escaping (Bool) -> Void
        ) {
            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request) { error in
                DispatchQueue.main.async { completion(error == nil) }
            }
        }

        func remove(handles: [String]) {
            UNUserNotificationCenter.current()
                .removeDeliveredNotifications(withIdentifiers: handles)
        }
    }

    /// Hands one foreground arrival to Dart, the only presentation owner.
    ///
    /// The operating system's own copy is suppressed by the caller, so this
    /// message is the single entry: the Dart pipeline applies the foreground
    /// rule, the user's preferences, and `event_id` dedupe against the socket
    /// copy, exactly as it does for an Android data message. A display with no
    /// listening engine is dropped: this delegate only runs while the app is in
    /// the foreground, where an engine exists, and parking it would be an
    /// unbounded second queue.
    static func handleArrival(_ notification: UNNotification) {
        emit(core.displayMessage(flatten(notification.request.content.userInfo)))
    }

    /// Records one interaction in the bounded FIFO and tells Dart which action
    /// was pressed.
    ///
    /// The tap stays queued until Dart acknowledges its generated `tap_id`, so a
    /// tap that arrives while the engine is being replaced is drained by the
    /// next engine instead of being lost with the old one. A pressed action
    /// (Allow or Deny) also holds [completion] and background time until Dart
    /// acknowledges the tap or the hold is released, so iOS cannot suspend a
    /// closed or suspended app before Dart answers. An ordinary tap, and a
    /// dismissal that enqueues nothing, answers [completion] at once.
    static func handleResponse(
        _ response: UNNotificationResponse,
        envelopeOverride: String? = nil,
        completion: @escaping () -> Void
    ) {
        // Notification responses can arrive off-main; keep enqueue and hold
        // registration together on the same queue as Dart ack and expiration.
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                handleResponse(response, envelopeOverride: envelopeOverride, completion: completion)
            }
            return
        }
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier else {
            completion()
            return
        }
        let isPressedAction = response.actionIdentifier != UNNotificationDefaultActionIdentifier
        // The default action means "the user opened the notification"; anything
        // else is the action the registered category offered.
        let actionId = isPressedAction ? response.actionIdentifier : "open"
        var flat = flatten(response.notification.request.content.userInfo)
        if let envelopeOverride {
            flat[SanadPushIdentity.envelopeKey] = envelopeOverride
        }
        let (message, sink) = core.enqueueInteraction(flat, actionId: actionId) { tapId in
            // The bounded FIFO dropped this press; it can never be acknowledged.
            Self.pressHolds.release(tapId: tapId)
        }
        if isPressedAction, let tapId = message[SanadPushContract.tapIdKey] {
            pressHolds.hold(tapId: tapId, completion: completion)
        }
        sink?(message)
        if !isPressedAction {
            // An ordinary tap keeps answering the system at once.
            completion()
        }
    }

    static func flatten(_ userInfo: [AnyHashable: Any]) -> [String: String] {
        var flat: [String: String] = [:]
        for (key, value) in userInfo {
            guard let name = key as? String else { continue }
            switch value {
            case let text as String:
                flat[name] = text
            case let number as NSNumber:
                flat[name] = number.stringValue
            default:
                flat[name] = String(describing: value)
            }
        }
        return flat
    }

    /// Delivers to the listening engine, or drops the message when none listens.
    private static func emit(_ message: [String: String]) {
        core.activeSink()?(message)
    }
}

/// Routes notification-center callbacks without hiding the existing chain.
///
/// The predecessor is held strongly: `UNUserNotificationCenter.delegate` is
/// weak, so a chain that kept only a weak reference would silently lose the
/// plugin's callbacks as soon as its owner replaced it.
final class SanadNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    init(previous: UNUserNotificationCenterDelegate?) {
        self.previous = previous
        self.fallback = UIApplication.shared.delegate as? UNUserNotificationCenterDelegate
    }

    private let previous: UNUserNotificationCenterDelegate?
    private let fallback: UNUserNotificationCenterDelegate?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.trigger is UNPushNotificationTrigger {
            // Dart presents this arrival; the operating system copy would be a
            // second entry with the relay's copy instead of the socket's.
            SanadPushBridge.handleArrival(notification)
            completionHandler([])
            return
        }
        if SanadPushBridge.isLocalAskCopy(notification.request) {
            // Already decided by Dart; show once instead of re-emitting a consumed event id.
            let options: UNNotificationPresentationOptions = notification.request.content.sound != nil
                ? [.banner, .list, .sound]
                : [.banner, .list]
            completionHandler(options)
            return
        }
        // Everything else keeps the behavior it had before this delegate existed.
        let selector = #selector(
            UNUserNotificationCenterDelegate.userNotificationCenter(
                _:willPresent:withCompletionHandler:
            )
        )
        SanadCallback.forward(
            [
                SanadCallback.Handler<UNNotificationPresentationOptions>(
                    responds: previous?.responds(to: selector) ?? false,
                    deliver: { callback in
                        self.previous?.userNotificationCenter?(
                            center,
                            willPresent: notification,
                            withCompletionHandler: callback
                        )
                    }
                ),
                SanadCallback.Handler<UNNotificationPresentationOptions>(
                    responds: fallback?.responds(to: selector) ?? false,
                    deliver: { callback in
                        self.fallback?.userNotificationCenter?(
                            center,
                            willPresent: notification,
                            withCompletionHandler: callback
                        )
                    }
                ),
            ],
            fallback: [],
            completion: completionHandler
        )
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.notification.request.trigger is UNPushNotificationTrigger
            || SanadPushBridge.isEnvelopeCopy(response.notification.request)
        {
            SanadPushBridge.handleResponse(response, completion: completionHandler)
            return
        }
        if let envelope = SanadPushIdentity.envelopeFromPresentationPayload(
            SanadPushBridge.flatten(response.notification.request.content.userInfo)
        ) {
            // Route plugin fallback ask taps through the same replay-aware FIFO.
            SanadPushBridge.handleResponse(
                response,
                envelopeOverride: envelope,
                completion: completionHandler
            )
            return
        }
        let selector = #selector(
            UNUserNotificationCenterDelegate.userNotificationCenter(
                _:didReceive:withCompletionHandler:
            )
        )
        SanadCallback.forward(
            [
                SanadCallback.Handler<Void>(
                    responds: previous?.responds(to: selector) ?? false,
                    deliver: { callback in
                        self.previous?.userNotificationCenter?(
                            center,
                            didReceive: response,
                            withCompletionHandler: { callback(()) }
                        )
                    }
                ),
                SanadCallback.Handler<Void>(
                    responds: fallback?.responds(to: selector) ?? false,
                    deliver: { callback in
                        self.fallback?.userNotificationCenter?(
                            center,
                            didReceive: response,
                            withCompletionHandler: { callback(()) }
                        )
                    }
                ),
            ],
            fallback: (),
            completion: completionHandler
        )
    }
}
