import Foundation

/// The channel contract shared by the iOS bridge and its pure core.
enum SanadPushContract {
    static let tapIdKey = "tap_id"

    /// Same bound as the Android bridge: the oldest tap is dropped first, and a
    /// tap disappears only when the engine acknowledges it.
    static let maxPendingInteractions = 16

    /// How long a pressed action holds the system completion handler and its
    /// background task while Dart answers. iOS grants a short background
    /// budget whose expiration handler is the backstop; Dart's own ask wait is
    /// 15 s from the start of the press (`MobilePushService.askWaitTimeout`),
    /// so 25 s covers it with cold-start room and stays under that budget.
    static let pressHoldLimit: TimeInterval = 25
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
        actionId: String,
        onEvict: ((String) -> Void)? = nil
    ) -> (message: [String: String], sink: Sink?) {
        let tapId = "tap-\(nextTapId)"
        nextTapId += 1
        var message = data
        message["type"] = "interaction"
        message["action_id"] = actionId
        message[SanadPushContract.tapIdKey] = tapId
        if pendingInteractions.count >= maxPendingInteractions {
            let evicted = pendingInteractions.removeFirst()
            if let evictedTapId = evicted[SanadPushContract.tapIdKey] {
                onEvict?(evictedTapId)
            }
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

/// The ask identity a notification carries, whichever transport delivered it.
///
/// A delivered dispatch is stored on the phone either as the relay's payload
/// (`sanad_envelope` plus a top-level `session_id`) or as the Client's own
/// presentation payload (`payload`, written by `flutter_local_notifications`).
/// A withdrawal arrives as the flat identity keys the relay sends. One parser
/// serves both so matching can never disagree with what was shown.
struct SanadPushAskIdentity: Equatable {
    let sessionId: String
    let kind: String
    let eventId: String
    let requestId: String
    let deviceId: String

    init(
        sessionId: String,
        kind: String,
        eventId: String,
        requestId: String,
        deviceId: String = ""
    ) {
        self.sessionId = sessionId
        self.kind = kind
        self.eventId = eventId
        self.requestId = requestId
        self.deviceId = deviceId
    }
}

enum SanadPushIdentity {
    static let envelopeKey = "sanad_envelope"
    static let presentationKey = "payload"
    static let instructionKey = "sanad_instruction"
    static let withdrawInstruction = "withdraw"
    static let localAskKey = "sanad_local_ask"

    /// Identity of one delivered notification, or `nil` when it carries none.
    static func ask(fromUserInfo userInfo: [String: String]) -> SanadPushAskIdentity? {
        if let raw = userInfo[envelopeKey], let envelope = object(raw) {
            let payload = envelope["payload"] as? [String: Any] ?? [:]
            let block = payload["notification"] as? [String: Any] ?? [:]
            let deepLink = block["deep_link"] as? [String: Any] ?? [:]
            let blockSession = string(block, "session_id")
            let deepSession = blockSession.isEmpty ? string(deepLink, "session_id") : blockSession
            let resolvedSession = deepSession.isEmpty ? string(payload, "session_id") : deepSession
            let blockRequest = string(block, "request_id")
            let resolvedRequest = blockRequest.isEmpty ? string(deepLink, "request_id") : blockRequest
            let device = string(envelope, "device_id")
            let blockDevice = device.isEmpty ? string(block, "device_id") : device
            return identity(
                sessionId: resolvedSession.isEmpty ? (userInfo["session_id"] ?? "") : resolvedSession,
                kind: string(block, "kind"),
                eventId: string(block, "event_id"),
                requestId: resolvedRequest,
                deviceId: blockDevice.isEmpty ? (userInfo["device_id"] ?? "") : blockDevice
            )
        }
        if let raw = userInfo[presentationKey], let presented = object(raw) {
            return identity(
                sessionId: string(presented, "session_id"),
                kind: string(presented, "kind"),
                eventId: string(presented, "event_id"),
                requestId: string(presented, "request_id"),
                deviceId: string(presented, "device_id")
            )
        }
        return nil
    }

    /// Identity named by one silent withdrawal push, or `nil` when this push is
    /// not one. Only the relay's flat identity keys are read.
    static func withdraw(fromUserInfo userInfo: [String: String]) -> SanadPushAskIdentity? {
        guard userInfo[instructionKey] == withdrawInstruction else { return nil }
        guard let parsed = identity(
            sessionId: userInfo["session_id"] ?? "",
            kind: userInfo["kind"] ?? "",
            eventId: userInfo["event_id"] ?? "",
            requestId: userInfo["request_id"] ?? "",
            deviceId: userInfo["device_id"] ?? ""
        ) else { return nil }
        // A withdrawal carrying neither event id nor request id cannot prove which ask it means.
        guard !parsed.eventId.isEmpty || !parsed.requestId.isEmpty else { return nil }
        return parsed
    }

    /// Converts a plugin fallback ask's presentation payload into a canonical
    /// `sanad_envelope` JSON string so cold-start taps travel the single replay
    /// queue. Non-ask kinds and malformed payloads return `nil`.
    static func envelopeFromPresentationPayload(_ userInfo: [String: String]) -> String? {
        guard let raw = userInfo[presentationKey], let presented = object(raw) else {
            return nil
        }
        let kind = trimmed(string(presented, "kind"))
        let sessionId = trimmed(string(presented, "session_id"))
        guard (kind == "permission_request" || kind == "user_question"), !sessionId.isEmpty else {
            return nil
        }
        let eventId = trimmed(string(presented, "event_id"))
        let requestId = trimmed(string(presented, "request_id"))
        let deviceId = trimmed(string(presented, "device_id"))
        let hardwareId = trimmed(string(presented, "hardware_id"))
        var deepLink: [String: Any] = ["session_id": sessionId]
        if !requestId.isEmpty { deepLink["request_id"] = requestId }
        var notification: [String: Any] = [
            "event_id": eventId,
            "kind": kind,
            "urgency": string(presented, "urgency").isEmpty ? "high" : string(presented, "urgency"),
            "title": string(presented, "title"),
            "body": string(presented, "body"),
            "deep_link": deepLink,
        ]
        if !requestId.isEmpty { notification["request_id"] = requestId }
        let expiresAt = trimmed(string(presented, "expires_at"))
        if !expiresAt.isEmpty { notification["expires_at"] = expiresAt }
        if let actions = presented["actions"] { notification["actions"] = actions }
        if let hints = presented["platform_hints"] { notification["platform_hints"] = hints }
        var envelope: [String: Any] = [
            "event": "notification.dispatch",
            "event_id": eventId,
            "payload": ["notification": notification],
        ]
        if !deviceId.isEmpty { envelope["device_id"] = deviceId }
        if !hardwareId.isEmpty { envelope["hardware_id"] = hardwareId }
        guard let data = try? JSONSerialization.data(withJSONObject: envelope),
              let json = String(data: data, encoding: .utf8)
        else { return nil }
        return json
    }

    /// Whether a withdrawal names exactly the ask a delivered notification shows.
    ///
    /// A newer ask of the same session and kind has a different event id and is
    /// never removed. When both sides carry no event id, a request id decides;
    /// with neither, an unidentified delivered copy is kept, because nothing
    /// proves it is the ask being withdrawn.
    static func matches(
        withdraw: SanadPushAskIdentity,
        delivered: SanadPushAskIdentity
    ) -> Bool {
        guard withdraw.sessionId == delivered.sessionId,
              withdraw.kind == delivered.kind
        else { return false }
        if !withdraw.deviceId.isEmpty && !delivered.deviceId.isEmpty && withdraw.deviceId != delivered.deviceId {
            return false
        }
        if !withdraw.eventId.isEmpty && !delivered.eventId.isEmpty {
            return withdraw.eventId == delivered.eventId
        }
        if !withdraw.requestId.isEmpty && !delivered.requestId.isEmpty {
            return withdraw.requestId == delivered.requestId
        }
        return withdraw.eventId.isEmpty
            && withdraw.requestId.isEmpty
            && delivered.eventId.isEmpty
            && delivered.requestId.isEmpty
    }

    /// Shared selector check for lane removals, reconciliation, and queued posts.
    static func matchesRemoval(
        ask: SanadPushAskIdentity,
        sessionId: String,
        kinds: Set<String>?,
        eventId: String?,
        requestId: String?,
        deviceId: String?,
        allowWholeSession: Bool
    ) -> Bool {
        let session = trimmed(sessionId)
        guard !session.isEmpty, ask.sessionId == session else { return false }
        if let kinds, !kinds.isEmpty, !kinds.contains(ask.kind) { return false }
        let device = trimmed(deviceId ?? "")
        if !device.isEmpty && !ask.deviceId.isEmpty && device != ask.deviceId { return false }
        let event = trimmed(eventId ?? "")
        if !event.isEmpty { return !ask.eventId.isEmpty && ask.eventId == event }
        let request = trimmed(requestId ?? "")
        if !request.isEmpty { return !ask.requestId.isEmpty && ask.requestId == request }
        return allowWholeSession
    }

    private static func identity(
        sessionId: String,
        kind: String,
        eventId: String,
        requestId: String,
        deviceId: String
    ) -> SanadPushAskIdentity? {
        let session = trimmed(sessionId)
        let kind = trimmed(kind)
        guard !session.isEmpty, !kind.isEmpty else { return nil }
        return SanadPushAskIdentity(
            sessionId: session,
            kind: kind,
            eventId: trimmed(eventId),
            requestId: trimmed(requestId),
            deviceId: trimmed(deviceId)
        )
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func string(_ object: [String: Any], _ key: String) -> String {
        (object[key] as? String) ?? ""
    }

    private static func object(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data),
              let object = value as? [String: Any]
        else { return nil }
        return object
    }
}

/// The delivered notifications a withdrawal reads and removes.
///
/// A protocol instead of `UNUserNotificationCenter` so the ordering is testable
/// without a phone: removal has no callback of its own, and only the read
/// issued after it proves the system received it.
protocol SanadDeliveredNotifications {
    /// Delivered entries, each with its system handle and flattened payload.
    func delivered(_ body: @escaping ([(handle: String, userInfo: [String: String])]) -> Void)

    /// Hands the removal to the system, ordered before the next [delivered].
    func remove(handles: [String])
}

/// Native removal of one withdrawn ask.
enum SanadPushWithdrawal {
    /// Removes every delivered copy of [withdraw] and answers exactly once.
    ///
    /// The answer is `true` only after the removal reached the system: the
    /// delivered read after [remove] is the ordering point, because removal
    /// itself has no callback. Nothing to remove answers `false`.
    static func remove(
        _ withdraw: SanadPushAskIdentity,
        from notifications: SanadDeliveredNotifications,
        answer: @escaping (Bool) -> Void
    ) {
        let once = CompletionOnce(answer)
        notifications.delivered { delivered in
            let handles = delivered.compactMap { entry -> String? in
                guard let ask = SanadPushIdentity.ask(fromUserInfo: entry.userInfo) else {
                    return nil
                }
                return SanadPushIdentity.matches(withdraw: withdraw, delivered: ask)
                    ? entry.handle
                    : nil
            }
            guard !handles.isEmpty else {
                once.call(false)
                return
            }
            notifications.remove(handles: handles)
            notifications.delivered { _ in once.call(true) }
        }
    }
}

/// One ask copy the Client presents itself, named by the platform identity it
/// shares with the relay's copy and by the ask it shows.
struct SanadAskCopyIdentity: Equatable {
    let identifier: String
    let ask: SanadPushAskIdentity
}

/// What happened to one ask-copy operation.
enum SanadAskCopyOutcome: String {
    case posted
    case cancelled
    case superseded
    case removed
    case absent
    case failed
}

/// The delivered store the ask-copy lane reads and writes.
protocol SanadAskCopyStore {
    associatedtype Content
    func delivered(_ body: @escaping ([(handle: String, userInfo: [String: String])]) -> Void)
    func add(identifier: String, content: Content, completion: @escaping (Bool) -> Void)
    func remove(handles: [String])
}

/// Serial FIFO lane owning iOS ask-copy posts, exact-identity removals, and
/// silent withdrawals. Every store wait is bounded and answered once; a late
/// add callback after timeout reconciles against removals that ran meanwhile.
final class SanadAskCopyLane<Store: SanadAskCopyStore> {
    init(
        store: Store,
        timeout: TimeInterval = 2.0,
        maxRecentRemovals: Int = 64,
        scheduleTimeout: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    ) {
        self.store = store
        self.timeout = timeout
        self.maxRecentRemovals = maxRecentRemovals
        self.scheduleTimeout = scheduleTimeout
    }

    private let store: Store
    private let timeout: TimeInterval
    private let maxRecentRemovals: Int
    private let scheduleTimeout: (TimeInterval, @escaping () -> Void) -> Void

    private struct RemovalRecord {
        let seq: UInt64
        let sessionId: String
        let kinds: Set<String>?
        let eventId: String?
        let requestId: String?
        let deviceId: String?
        let allowWholeSession: Bool
    }

    private enum Operation {
        case post(identity: SanadAskCopyIdentity, content: Store.Content, answer: (SanadAskCopyOutcome) -> Void)
        case remove(
            sessionId: String,
            kinds: Set<String>?,
            eventId: String?,
            requestId: String?,
            deviceId: String?,
            allowWholeSession: Bool,
            answer: (SanadAskCopyOutcome) -> Void
        )
        case withdraw(identity: SanadPushAskIdentity, answer: (Bool) -> Void)
    }

    private var queue: [Operation] = []
    private var recentRemovals: [RemovalRecord] = []
    private var runningOpId: UInt64?
    private var nextSeq: UInt64 = 0

    func post(
        _ identity: SanadAskCopyIdentity,
        content: Store.Content,
        answer: @escaping (SanadAskCopyOutcome) -> Void
    ) {
        queue.append(.post(identity: identity, content: content, answer: answer))
        runNext()
    }

    func remove(
        sessionId: String,
        kinds: Set<String>? = nil,
        eventId: String? = nil,
        requestId: String? = nil,
        deviceId: String? = nil,
        allowWholeSession: Bool = false,
        answer: @escaping (SanadAskCopyOutcome) -> Void = { _ in }
    ) {
        queue.append(
            .remove(
                sessionId: sessionId,
                kinds: kinds,
                eventId: eventId,
                requestId: requestId,
                deviceId: deviceId,
                allowWholeSession: allowWholeSession,
                answer: answer
            )
        )
        runNext()
    }

    func withdraw(
        _ identity: SanadPushAskIdentity,
        answer: @escaping (Bool) -> Void
    ) {
        queue.append(.withdraw(identity: identity, answer: answer))
        runNext()
    }

    private func runNext() {
        guard runningOpId == nil, !queue.isEmpty else { return }
        nextSeq += 1
        let opId = nextSeq
        runningOpId = opId
        switch queue.removeFirst() {
        case let .post(identity, content, answer):
            runPost(opId: opId, identity: identity, content: content, answer: answer)
        case let .remove(sessionId, kinds, eventId, requestId, deviceId, allowWholeSession, answer):
            recordRemoval(
                seq: opId,
                sessionId: sessionId,
                kinds: kinds,
                eventId: eventId,
                requestId: requestId,
                deviceId: deviceId,
                allowWholeSession: allowWholeSession
            )
            runMatchingRemoval(opId: opId, matcher: { ask in
                SanadPushIdentity.matchesRemoval(
                    ask: ask,
                    sessionId: sessionId,
                    kinds: kinds,
                    eventId: eventId,
                    requestId: requestId,
                    deviceId: deviceId,
                    allowWholeSession: allowWholeSession
                )
            }) { removed in
                answer(removed ? .removed : .absent)
            }
        case let .withdraw(identity, answer):
            recordRemoval(
                seq: opId,
                sessionId: identity.sessionId,
                kinds: [identity.kind],
                eventId: identity.eventId,
                requestId: identity.requestId,
                deviceId: identity.deviceId,
                allowWholeSession: false
            )
            runMatchingRemoval(opId: opId, matcher: { ask in
                SanadPushIdentity.matches(withdraw: identity, delivered: ask)
            }, answer: answer)
        }
    }

    private func finish(opId: UInt64) {
        guard runningOpId == opId else { return }
        runningOpId = nil
        runNext()
    }

    private func recordRemoval(
        seq: UInt64,
        sessionId: String,
        kinds: Set<String>?,
        eventId: String?,
        requestId: String?,
        deviceId: String?,
        allowWholeSession: Bool
    ) {
        recentRemovals.append(
            RemovalRecord(
                seq: seq,
                sessionId: sessionId,
                kinds: kinds,
                eventId: eventId,
                requestId: requestId,
                deviceId: deviceId,
                allowWholeSession: allowWholeSession
            )
        )
        if recentRemovals.count > maxRecentRemovals {
            recentRemovals.removeFirst(recentRemovals.count - maxRecentRemovals)
        }
    }

    private func runPost(
        opId: UInt64,
        identity: SanadAskCopyIdentity,
        content: Store.Content,
        answer: @escaping (SanadAskCopyOutcome) -> Void
    ) {
        let once = CompletionOnce(answer)
        let ahead = outcomeAhead(for: identity)
        if ahead == .cancelled {
            once.call(.cancelled)
            finish(opId: opId)
            return
        }
        scheduleTimeout(timeout) { [weak self] in
            guard once.isPending else { return }
            once.call(.failed)
            self?.finish(opId: opId)
        }
        store.add(identifier: identity.identifier, content: content) { [weak self] added in
            guard let self else { return }
            if !once.isPending {
                // Late add after timeout: undo only if a matching removal ran since and it is still our copy.
                if added {
                    self.reconcileLateAdd(postSeq: opId, identity: identity)
                }
                return
            }
            guard added else {
                once.call(.failed)
                self.finish(opId: opId)
                return
            }
            // Leave actual tray removal to the queued remove/withdraw so it verifies exact identity once.
            once.call(self.outcomeAhead(for: identity))
            self.finish(opId: opId)
        }
    }

    private func reconcileLateAdd(postSeq: UInt64, identity: SanadAskCopyIdentity) {
        let shouldUndo = recentRemovals.contains { record in
            record.seq > postSeq && SanadPushIdentity.matchesRemoval(
                ask: identity.ask,
                sessionId: record.sessionId,
                kinds: record.kinds,
                eventId: record.eventId,
                requestId: record.requestId,
                deviceId: record.deviceId,
                allowWholeSession: record.allowWholeSession
            )
        }
        guard shouldUndo else { return }
        store.delivered { [weak self] entries in
            guard let self else { return }
            let handles = entries.compactMap { entry -> String? in
                guard let ask = SanadPushIdentity.ask(fromUserInfo: entry.userInfo) else { return nil }
                return SanadPushIdentity.matches(withdraw: identity.ask, delivered: ask)
                    ? entry.handle
                    : nil
            }
            if !handles.isEmpty {
                self.store.remove(handles: handles)
            }
        }
    }

    private func runMatchingRemoval(
        opId: UInt64,
        matcher: @escaping (SanadPushAskIdentity) -> Bool,
        answer: @escaping (Bool) -> Void
    ) {
        let once = CompletionOnce(answer)
        scheduleTimeout(timeout) { [weak self] in
            guard once.isPending else { return }
            once.call(false)
            self?.finish(opId: opId)
        }
        store.delivered { [weak self] entries in
            guard let self, once.isPending else { return }
            let handles = entries.compactMap { entry -> String? in
                guard let ask = SanadPushIdentity.ask(fromUserInfo: entry.userInfo) else {
                    return nil
                }
                return matcher(ask) ? entry.handle : nil
            }
            guard !handles.isEmpty else {
                once.call(false)
                self.finish(opId: opId)
                return
            }
            self.store.remove(handles: handles)
            self.store.delivered { [weak self] _ in
                guard let self, once.isPending else { return }
                once.call(true)
                self.finish(opId: opId)
            }
        }
    }

    /// Walks queued operations in order: the first matching remove cancels,
    /// the first post sharing [identity.identifier] supersedes without deleting.
    private func outcomeAhead(for identity: SanadAskCopyIdentity) -> SanadAskCopyOutcome {
        for operation in queue {
            switch operation {
            case let .post(next, _, _):
                if next.identifier == identity.identifier { return .superseded }
            case let .remove(sessionId, kinds, eventId, requestId, deviceId, allowWholeSession, _):
                if SanadPushIdentity.matchesRemoval(
                    ask: identity.ask,
                    sessionId: sessionId,
                    kinds: kinds,
                    eventId: eventId,
                    requestId: requestId,
                    deviceId: deviceId,
                    allowWholeSession: allowWholeSession
                ) {
                    return .cancelled
                }
            case let .withdraw(withdraw, _):
                if SanadPushIdentity.matches(withdraw: withdraw, delivered: identity.ask) {
                    return .cancelled
                }
            }
        }
        return .posted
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

/// Holds a pressed notification action's system completion handler and its
/// background task until Dart finishes with that press.
///
/// A press is released exactly once: when Dart acknowledges its `tap_id`
/// (answered or opened), when the bounded FIFO drops it, when the hold limit
/// passes, or when the background task's expiration handler runs. The hold
/// keeps a cold-started or suspended app alive until Dart can answer; an
/// ordinary tap never enters this type.
final class SanadPressHold<Token: Hashable> {
    private final class Entry {
        let completion: () -> Void
        var token: Token?
        var released = false

        init(completion: @escaping () -> Void) {
            self.completion = completion
        }
    }

    init(
        limit: TimeInterval,
        scheduleTimeout: @escaping (TimeInterval, @escaping () -> Void) -> Void,
        beginBackgroundTask: @escaping (@escaping () -> Void) -> Token?,
        endBackgroundTask: @escaping (Token) -> Void
    ) {
        self.limit = limit
        self.scheduleTimeout = scheduleTimeout
        self.beginBackgroundTask = beginBackgroundTask
        self.endBackgroundTask = endBackgroundTask
    }

    private let limit: TimeInterval
    private let scheduleTimeout: (TimeInterval, @escaping () -> Void) -> Void
    private let beginBackgroundTask: (@escaping () -> Void) -> Token?
    private let endBackgroundTask: (Token) -> Void
    private var entries: [String: Entry] = [:]

    /// Number of presses still held, for tests and diagnostics.
    var pendingCount: Int { entries.count }

    /// Holds [completion] for [tapId] and requests background time.
    ///
    /// The system may run the expiration closure synchronously when it refuses
    /// the assertion; that releases the completion before the identifier
    /// returns, and a granted identifier is ended at once to keep the pair
    /// balanced. A repeated hold for an already held tap is ignored.
    func hold(tapId: String, completion: @escaping () -> Void) {
        guard entries[tapId] == nil else { return }
        let entry = Entry(completion: completion)
        entries[tapId] = entry
        let token = beginBackgroundTask { [weak self] in
            self?.release(tapId: tapId)
        }
        if entry.released {
            if let token { endBackgroundTask(token) }
        } else {
            entry.token = token
        }
        scheduleTimeout(limit) { [weak self] in
            self?.release(tapId: tapId)
        }
    }

    /// Releases the press for [tapId] exactly once; a later call does nothing.
    @discardableResult
    func release(tapId: String) -> Bool {
        guard let entry = entries.removeValue(forKey: tapId) else { return false }
        entry.released = true
        if let token = entry.token {
            entry.token = nil
            endBackgroundTask(token)
        }
        entry.completion()
        return true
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
