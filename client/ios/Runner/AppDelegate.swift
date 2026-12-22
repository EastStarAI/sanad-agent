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
        // Idempotent: re-wraps whatever delegate the engine or a plugin set
        // during initialization, keeping the launch-time chain intact.
        SanadPushBridge.installNotificationDelegate()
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
    static let tapIdKey = "tap_id"

    /// Same bound as the Android bridge: the oldest tap is dropped first, and a
    /// tap disappears only when the engine acknowledges it.
    private static let maxPendingTaps = 16

    /// One shared instance: the delegate callbacks and the plugin share state.
    private static var shared: SanadPushBridge?
    private static var notificationDelegate: SanadNotificationDelegate?

    /// All of the state below is static because it must outlive both the engine
    /// and the plugin instance: a tap that launched the process arrives before
    /// either exists, and an engine replacement must find the unacknowledged
    /// taps again. The notification center and the method channel callbacks
    /// both run on the main thread, so no lock is needed.
    private static var pendingMessages: [[String: String]] = []
    private static var pendingTaps: [[String: String]] = []
    private static var nextTapId: UInt64 = 1
    private static var deviceToken: String?

    private var eventSink: FlutterEventSink?

    static func register(with registrar: FlutterPluginRegistrar) {
        let bridge = shared ?? SanadPushBridge()
        shared = bridge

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
    }

    // MARK: - FlutterPlugin

    func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "currentToken":
            result(Self.tokenPayload())
        case "ensureRegistration":
            // Registering for remote notifications is what obtains the APNs
            // token. It does not ask the user for permission: that stays an
            // explicit Settings action.
            DispatchQueue.main.async {
                UIApplication.shared.registerForRemoteNotifications()
            }
            result(nil)
        case "takeInitialMessage":
            // A non-destructive peek, the same contract as the Android bridge.
            result(Self.pendingTaps.first)
        case "takePendingInteractions":
            result(Self.pendingTaps)
        case "ackInteraction":
            let tapId = (call.arguments as? [String: Any])?[Self.tapIdKey] as? String ?? ""
            result(Self.acknowledge(tapId))
        case "setVisibleSession":
            // Dart decides foreground presentation; the mirror is accepted so
            // both platforms answer the same channel contract.
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: - FlutterStreamHandler

    func onListen(
        withArguments arguments: Any?,
        eventSink events: @escaping FlutterEventSink
    ) -> FlutterError? {
        eventSink = events
        for message in Self.pendingMessages {
            events(message)
        }
        Self.pendingMessages.removeAll()
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        eventSink = nil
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
        deviceToken = token
        emit([
            "type": "token",
            "value": token,
            "provider": "apns"
        ])
    }

    static func handleRegistrationFailure(_ error: Error) {
        // Diagnostic only: there is no token to register, and the Dart side
        // keeps reporting that no token exists.
        NSLog("Sanad push registration failed: %@", error.localizedDescription)
    }

    /// Hands one foreground arrival to Dart, the only presentation owner.
    ///
    /// The operating system's own copy is suppressed by the caller, so this
    /// message is the single entry: the Dart pipeline applies the foreground
    /// rule, the user's preferences, and `event_id` dedupe against the socket
    /// copy, exactly as it does for an Android data message.
    static func handleArrival(_ notification: UNNotification) {
        var data = flatten(notification.request.content.userInfo)
        data["type"] = "message"
        emit(data)
    }

    /// Records one interaction in the bounded FIFO and tells Dart which action
    /// was pressed.
    ///
    /// The tap stays queued until Dart acknowledges its generated `tap_id`, so a
    /// tap that arrives while the engine is being replaced is drained by the
    /// next engine instead of being lost with the old one.
    static func handleResponse(_ response: UNNotificationResponse) {
        guard response.notification.request.trigger is UNPushNotificationTrigger else { return }
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
        var data = flatten(response.notification.request.content.userInfo)
        data["type"] = "interaction"
        // The default action means "the user opened the notification"; anything
        // else is the action the registered category offered.
        data["action_id"] = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? "open"
            : response.actionIdentifier
        enqueueInteraction(data)
    }

    private static func enqueueInteraction(_ data: [String: String]) {
        let tapId = "tap-\(nextTapId)"
        nextTapId += 1
        var message = data
        message[tapIdKey] = tapId
        if pendingTaps.count >= maxPendingTaps {
            pendingTaps.removeFirst()
        }
        pendingTaps.append(message)
        emit(message)
    }

    /// Acknowledges one tap only when it is still queued.
    private static func acknowledge(_ tapId: String) -> Bool {
        guard !tapId.isEmpty else { return false }
        let before = pendingTaps.count
        pendingTaps.removeAll { $0[tapIdKey] == tapId }
        return pendingTaps.count != before
    }

    private static func flatten(_ userInfo: [AnyHashable: Any]) -> [String: String] {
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

    private static func tokenPayload() -> [String: Any] {
        guard let token = deviceToken, !token.isEmpty else {
            return ["value": "", "provider": "apns"]
        }
        return ["value": token, "provider": "apns"]
    }

    /// Delivers to the listening engine, or holds the message until one listens.
    private static func emit(_ message: [String: String]) {
        if let sink = shared?.eventSink {
            sink(message)
            return
        }
        pendingMessages.append(message)
    }
}

/// Exactly-once ownership of one system completion handler.
///
/// The delegate this app forwards to may ignore a payload it does not own and
/// never call the handler (flutter_local_notifications does exactly that), and
/// the system expects every response to complete. The first call wins, and the
/// forwarder completes it itself when the other delegate returned without doing
/// so.
private final class CompletionOnce<Value> {
    private let handler: (Value) -> Void
    private var completed = false

    init(_ handler: @escaping (Value) -> Void) {
        self.handler = handler
    }

    var isPending: Bool { !completed }

    func call(_ value: Value) {
        guard !completed else { return }
        completed = true
        handler(value)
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
        // Everything else keeps the behavior it had before this delegate existed.
        let once = CompletionOnce(completionHandler)
        let selector = #selector(
            UNUserNotificationCenterDelegate.userNotificationCenter(
                _:willPresent:withCompletionHandler:
            )
        )
        if let previous = previous, previous.responds(to: selector) {
            previous.userNotificationCenter?(
                center,
                willPresent: notification,
                withCompletionHandler: { once.call($0) }
            )
        } else if let fallback = fallback, fallback.responds(to: selector) {
            fallback.userNotificationCenter?(
                center,
                willPresent: notification,
                withCompletionHandler: { once.call($0) }
            )
        }
        // The forwarded delegate may not own this payload; the system still
        // needs its completion, and the wrapper makes it exactly once.
        if once.isPending {
            once.call([])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.notification.request.trigger is UNPushNotificationTrigger {
            SanadPushBridge.handleResponse(response)
            completionHandler()
            return
        }
        let once = CompletionOnce(completionHandler)
        let selector = #selector(
            UNUserNotificationCenterDelegate.userNotificationCenter(
                _:didReceive:withCompletionHandler:
            )
        )
        if let previous = previous, previous.responds(to: selector) {
            previous.userNotificationCenter?(
                center,
                didReceive: response,
                withCompletionHandler: { once.call(()) }
            )
        } else if let fallback = fallback, fallback.responds(to: selector) {
            fallback.userNotificationCenter?(
                center,
                didReceive: response,
                withCompletionHandler: { once.call(()) }
            )
        }
        if once.isPending {
            once.call(())
        }
    }
}
