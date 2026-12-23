import Foundation

/// The channel contract shared by the iOS bridge and its pure core.
enum SanadPushContract {
    static let tapIdKey = "tap_id"

    /// Same bound as the Android bridge: the oldest tap is dropped first, and a
    /// tap disappears only when the engine acknowledges it.
    static let maxPendingInteractions = 16
}

/// State and engine-binding rules for the iOS push bridge.
///
/// Kept free of Flutter, UIKit, and UserNotifications types so the FIFO, engine
/// ownership, acknowledgement, and completion rules are compiled and tested
/// without a phone. One `SanadPushCore` lives for the process; each Flutter
/// engine that registers the plugin receives its own `Binding`, and only the
/// active binding may listen, cancel, drain, or acknowledge.
final class SanadPushCore<Engine: AnyObject, Sink> {
    /// One engine's registration.
    ///
    /// The engine is weak because the binding outlives an engine that was
    /// replaced: the core keeps the last binding until the next engine
    /// attaches, and must not keep a dead engine alive.
    final class Binding {
        weak var engine: Engine?
        var sink: Sink?
        let unbind: () -> Void

        init(engine: Engine, unbind: @escaping () -> Void) {
            self.engine = engine
            self.unbind = unbind
        }
    }

    private let maxPendingInteractions: Int
    private var activeBinding: Binding?
    private var deviceToken: String?
    private var nextTapId: UInt64 = 1
    /// The one FIFO of interactions awaiting acknowledgement.
    private var pendingInteractions: [[String: String]] = []

    init(maxPendingInteractions: Int = SanadPushContract.maxPendingInteractions) {
        self.maxPendingInteractions = maxPendingInteractions
    }

    /// Makes [engine] the active owner, unbinding the engine it replaces.
    ///
    /// Returns `nil` when [engine] is already the active owner.
    @discardableResult
    func attach(engine: Engine, unbind: @escaping () -> Void) -> Binding? {
        if let current = activeBinding, current.engine === engine { return nil }
        if let current = activeBinding {
            current.sink = nil
            current.unbind()
        }
        let binding = Binding(engine: engine, unbind: unbind)
        activeBinding = binding
        return binding
    }

    /// Detaches [engine] only when it is still the active owner.
    @discardableResult
    func detach(engine: Engine) -> Bool {
        guard let current = activeBinding, current.engine === engine else { return false }
        current.sink = nil
        current.unbind()
        activeBinding = nil
        return true
    }

    /// Binds the event sink to [binding] only when it is the active owner.
    @discardableResult
    func listen(_ binding: Binding, sink: Sink) -> Bool {
        guard binding === activeBinding else { return false }
        binding.sink = sink
        return true
    }

    /// Releases the sink only when [binding] is still the active owner, so a
    /// superseded engine's cancel cannot silence the live one.
    @discardableResult
    func cancel(_ binding: Binding) -> Bool {
        guard binding === activeBinding else { return false }
        binding.sink = nil
        return true
    }

    func activeSink() -> Sink? {
        activeBinding?.sink
    }

    func currentToken() -> String {
        deviceToken ?? ""
    }

    func recordToken(_ token: String, provider: String = "apns") -> [String: String] {
        deviceToken = token
        return ["type": "token", "value": token, "provider": provider]
    }

    /// The canonical display message for one foreground arrival.
    func displayMessage(_ data: [String: String]) -> [String: String] {
        var message = data
        message["type"] = "message"
        return message
    }

    /// Records one interaction in the bounded FIFO and returns the sink that
    /// should receive it live, if any. The entry stays queued until the active
    /// engine acknowledges its generated `tap_id`.
    func enqueueInteraction(
        _ data: [String: String],
        actionId: String
    ) -> (message: [String: String], sink: Sink?) {
        let tapId = "tap-\(nextTapId)"
        nextTapId += 1
        var message = data
        message["type"] = "interaction"
        message["action_id"] = actionId
        message[SanadPushContract.tapIdKey] = tapId
        if pendingInteractions.count >= maxPendingInteractions {
            pendingInteractions.removeFirst()
        }
        pendingInteractions.append(message)
        return (message, activeBinding?.sink)
    }

    /// Non-destructive peek at the oldest queued interaction.
    func peekInitialMessage(_ binding: Binding) -> [String: String]? {
        guard binding === activeBinding else { return nil }
        return pendingInteractions.first
    }

    /// Unhandled interactions in FIFO order, still owned until acknowledged.
    func takePendingInteractions(_ binding: Binding) -> [[String: String]]? {
        guard binding === activeBinding else { return nil }
        return pendingInteractions
    }

    /// Removes [tapId] only when the active engine asks for it.
    @discardableResult
    func acknowledge(_ binding: Binding, tapId: String) -> Bool {
        guard binding === activeBinding, !tapId.isEmpty else { return false }
        let before = pendingInteractions.count
        pendingInteractions.removeAll { $0[SanadPushContract.tapIdKey] == tapId }
        return pendingInteractions.count != before
    }
}

/// Exactly-once ownership of one system completion handler.
///
/// The first call wins and later calls are ignored, so forwarding a handler to
/// another delegate cannot complete the same system callback twice.
final class CompletionOnce<Value> {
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

/// Hands one system callback to the first predecessor that claims it.
enum SanadCallback {
    /// One candidate owner of a callback.
    struct Handler<Value> {
        /// Whether this delegate implements the selector at all.
        let responds: Bool

        /// Invokes the delegate with the guarded completion.
        let deliver: (@escaping (Value) -> Void) -> Void
    }

    /// Forwards to the first responding handler, which then owns completion.
    ///
    /// A handler that responds owns the callback even when it answers later:
    /// this never answers early on its behalf with [fallback]. The caller
    /// supplies [fallback] only for the case where nobody claims the callback.
    /// A responding handler that never answers leaves the system callback
    /// unanswered rather than guessing for it.
    static func forward<Value>(
        _ handlers: [Handler<Value>],
        fallback: Value,
        completion: @escaping (Value) -> Void
    ) {
        let once = CompletionOnce(completion)
        for handler in handlers where handler.responds {
            handler.deliver { once.call($0) }
            return
        }
        once.call(fallback)
    }
}
