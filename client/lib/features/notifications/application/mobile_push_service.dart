import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_seen_owner.dart';
import 'package:sanad_client/features/notifications/application/notification_service.dart';
import 'package:sanad_client/features/notifications/domain/models/delivered_push_ask.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_message.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_transport.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';
import 'package:sanad_client/features/notifications/domain/services/mobile_foreground_policy.dart';

/// Resolves the inventory an interaction may resolve its origin against.
///
/// The answer comes from the authoritative bootstrap, so a cached device list
/// cannot win over the account's current one. `null` means no fresh inventory
/// could be established, and an interaction then opens nothing.
typedef PushInventoryReader = Future<List<DeviceConfig>?> Function();

/// Opens the session a push interaction names.
///
/// [inventory] is the bootstrap snapshot, or `null` when it could not be read.
/// [isStillValid] is re-checked by the opener immediately before navigating.
typedef PushSessionOpener =
    Future<bool> Function(
      NotificationPayload payload,
      List<DeviceConfig>? inventory,
      bool Function() isStillValid,
    );

/// What the loaded authoritative state proves about one delivered ask copy.
enum DeliveredAskState { unknown, pending, answered }

/// Resolves one delivered ask against its own device's loaded state.
typedef DeliveredAskStateResolver = DeliveredAskState Function(DeliveredPushAsk ask);

/// Turns a push wake-up into the same visible outcome the socket produces.
///
/// Push adds no rules of its own. An arrival is decided by
/// [MobileForegroundPolicy] and then handed to the existing
/// [NotificationService], so preferences, permission, collapse, quiet window,
/// and dedupe stay in one place; an interaction is handed to the existing
/// [NotificationActionRouter], so an approval still travels the single
/// `tool_permission_response` path. What this class adds is the mobile-specific
/// sequencing: a push can arrive with no socket, and an interaction can start
/// the process.
class MobilePushService {
  MobilePushService({
    required MobilePushTransport transport,
    required NotificationService notifications,
    required NotificationActionRouter actionRouter,
    required NotificationPresence Function() readPresence,
    NotificationSeenOwner? seenOwner,
    required bool Function() isAppInForeground,
    bool Function()? isAuthenticated,
    bool Function()? isAuthPending,
    String? Function()? readSessionKey,
    PushSessionOpener? openPushSession,
    PushInventoryReader? awaitReady,
    Duration? readinessTimeout,
    bool Function(DeliveredPushAsk ask)? isAskResolvedByReplay,
    DeliveredAskStateResolver? resolveDeliveredAsk,
    Duration? deliveredReadTimeout,
    DateTime Function()? clock,
  }) : _transport = transport,
       _notifications = notifications,
       _actionRouter = actionRouter,
       _readPresence = readPresence,
       _seenOwner = seenOwner,
       _isAppInForeground = isAppInForeground,
       _isAuthenticated = isAuthenticated ?? _notAuthenticated,
       _isAuthPending = isAuthPending ?? _notPending,
       _readSessionKey = readSessionKey,
       _openPushSession = openPushSession,
       _awaitReady = awaitReady,
       _readinessTimeout = readinessTimeout,
       _isAskResolvedByReplay = isAskResolvedByReplay,
       _resolveDeliveredAsk = resolveDeliveredAsk,
       _deliveredReadTimeout = deliveredReadTimeout ?? const Duration(milliseconds: 400),
       _clock = clock ?? DateTime.now {
    _seenOwner?.addSeenChangedListener(_seenListener);
  }

  /// Bound on waiting for the Agent's replayed ask, counted from the press's
  /// real arrival; the live cold start can need more than 8 s.
  static const Duration askWaitTimeout = Duration(seconds: 15);

  static bool _notAuthenticated() => false;
  static bool _notPending() => false;

  /// Resolves and opens a push session strictly against the registered origin
  /// device, refreshing sessions on a cache miss and rechecking account
  /// generation and expiry right before navigation.
  ///
  /// The origin is the one explicitly registered device identity in the fresh
  /// inventory. A coincident hardware id is not an identity, and a snapshot
  /// that names two rows for one identity is ambiguous, so neither opens a
  /// session: the tap only opens the app.
  static Future<bool> openVerifiedPushSession({
    required NotificationPayload payload,
    required List<DeviceConfig> Function() readDevices,
    required List<Session> Function(String deviceId) sessionsForDevice,
    required Future<List<Session>> Function(DeviceConfig device) refreshSessions,
    required bool Function() isStillValid,
    required Future<bool> Function(ConversationDestination destination) openDestination,
  }) async {
    final origin = _matchOriginDevice(readDevices(), deviceId: payload.deviceId);
    if (origin == null) {
      _logger.info('dropped push tap: origin device is not registered');
      return false;
    }
    var exists = sessionsForDevice(origin.id).any((session) => session.id == payload.sessionId);
    if (!exists) {
      try {
        final refreshed = await refreshSessions(origin);
        exists = refreshed.any((session) => session.id == payload.sessionId);
      } catch (error) {
        _logger.fine('push session refresh failed: $error');
        return false;
      }
    }
    if (!exists) {
      _logger.info('dropped push tap: session is absent on origin device');
      return false;
    }
    if (!isStillValid()) {
      _logger.info('dropped push tap: session or expiry changed before navigation');
      return false;
    }
    return openDestination(
      ConversationDestination.session(deviceId: origin.id, sessionId: payload.sessionId),
    );
  }

  static DeviceConfig? _matchOriginDevice(List<DeviceConfig> devices, {String? deviceId}) {
    if (deviceId == null || deviceId.isEmpty) return null;
    final matches = <DeviceConfig>[
      for (final device in devices)
        if (device.canonicalDeviceKey == deviceId) device,
    ];
    // One explicit identity is an origin; none or several are not.
    return matches.length == 1 ? matches.single : null;
  }

  /// Projects one delivered ask copy against its own device's loaded open asks.
  ///
  /// The copy is answered only when its device is connected, its session is
  /// known, a complete pending snapshot arrived, and that snapshot does not
  /// hold the copy's request id. A waiting or blocked execution keeps the copy
  /// even before the complete pending list arrives.
  static DeliveredAskState askState({
    required DeliveredPushAsk delivered,
    required bool sessionKnown,
    required Iterable<String> pendingRequestIds,
    bool pendingStateKnown = true,
    bool awaitingAsk = false,
    bool deviceConnected = true,
  }) {
    if (!deviceConnected || !sessionKnown) return DeliveredAskState.unknown;
    if (awaitingAsk) return DeliveredAskState.pending;
    if (!pendingStateKnown) return DeliveredAskState.unknown;
    final pending = <String>{
      for (final id in pendingRequestIds)
        if (id.trim().isNotEmpty) id.trim(),
    };
    if (pending.isEmpty) return DeliveredAskState.answered;
    if (delivered.requestId.isEmpty) return DeliveredAskState.pending;
    return pending.contains(delivered.requestId) ? DeliveredAskState.pending : DeliveredAskState.answered;
  }

  final MobilePushTransport _transport;
  final NotificationService _notifications;
  final NotificationActionRouter _actionRouter;
  final NotificationPresence Function() _readPresence;
  final NotificationSeenOwner? _seenOwner;
  final bool Function() _isAppInForeground;
  final bool Function() _isAuthenticated;
  final bool Function() _isAuthPending;
  final String? Function()? _readSessionKey;
  final PushSessionOpener? _openPushSession;

  /// Waits for the authoritative state an interaction needs and returns the
  /// fresh inventory it resolved.
  ///
  /// The bridge delegates to `GatewayConnectionCubit` bootstrap readiness so
  /// this service does not own a competing poller or timeout.
  final PushInventoryReader? _awaitReady;

  final Duration? _readinessTimeout;
  final bool Function(DeliveredPushAsk ask)? _isAskResolvedByReplay;
  final DeliveredAskStateResolver? _resolveDeliveredAsk;
  final Duration _deliveredReadTimeout;
  final DateTime Function() _clock;

  static final Logger _logger = Logger('notifications.push.service');
  static const int _maxCompletedTapIds = 64;

  /// Tray result entries registered with the seen owner, by item identity,
  /// each bound to the account generation that read it from the tray.
  final Map<String, ({DeliveredPushAsk entry, String accountKey})> _deliveredResults = {};

  /// Tray results already reported seen and removed, so a tray listing that
  /// still shows the entry (removal raced the read) never reports twice.
  final Set<String> _completedDeliveredResults = <String>{};

  bool _reconcilingDelivered = false;
  bool _deliveredReconcileQueued = false;

  late final void Function(NotificationSeenItem item, bool seen) _seenListener = _handleItemSeen;

  final List<StreamSubscription<MobilePushMessage>> _subscriptions = [];
  final Set<String> _inFlightTapIds = <String>{};
  final Set<String> _completedTapIds = <String>{};
  final Set<String> _sentDecisionKeys = <String>{};

  /// The one serial lane every interaction enters, drained or live.
  Future<void> _interactionTail = Future<void>.value();
  bool _started = false;
  bool _disposed = false;

  /// Applies the foreground rule to the last arrival, for tests and diagnostics.
  MobileForegroundDecision? lastDecision;

  Future<void> start() async {
    if (_started || _disposed || !_transport.isSupported) return;
    _started = true;
    _subscriptions.add(
      _transport.displays.listen(
        (message) => unawaited(handleDisplay(message)),
        onError: (Object error) => _logger.warning('push display stream error', error),
      ),
    );
    // The pending snapshot reserves the lane before any live tap can enter it,
    // so a tap that arrives while the snapshot is still being read is handled
    // after the drained taps and acknowledgements follow the order the user
    // acted in.
    final pendingAccountKey = _readSessionKey?.call();
    final pendingArrivedAt = _clock();
    final pending = _transport.takePendingInteractions();
    final pendingBatch = _chainInteraction(() async {
      for (final message in await pending) {
        if (_disposed) break;
        await _handleArrival(
          _arrivalFor(message, accountKey: pendingAccountKey, arrivedAt: pendingArrivedAt),
        );
      }
    });
    _subscriptions.add(
      _transport.interactions.listen(
        (message) => unawaited(_enqueueInteraction(message)),
        onError: (Object error) => _logger.warning('push interaction stream error', error),
      ),
    );
    await pendingBatch;
  }

  /// Captures what a tap must stay bound to: the account generation, the
  /// registered origin device, and the ask it names, all as they were when the
  /// tap arrived.
  _InteractionArrival _arrivalFor(
    MobilePushMessage message, {
    String? accountKey,
    DateTime? arrivedAt,
  }) {
    final payload = message.payload;
    return _InteractionArrival(
      message: message,
      accountKey: accountKey,
      deviceId: payload?.deviceId,
      requestId: payload?.requestId,
      arrivedAt: arrivedAt ?? _clock(),
    );
  }

  /// Runs one interaction after every earlier one finished.
  ///
  /// Drained and live taps share this lane, so the next tap starts only when the
  /// previous one has been handled (and acknowledged), in the order the user
  /// acted. A failed interaction is logged and never breaks the lane.
  Future<void> _chainInteraction(Future<void> Function() task) {
    final next = _interactionTail.then((_) => task());
    final guarded = next.catchError((Object error, StackTrace stack) {
      _logger.warning('push interaction failed', error, stack);
    });
    _interactionTail = guarded;
    return guarded;
  }

  Future<void> _enqueueInteraction(MobilePushMessage message) {
    final arrival = _arrivalFor(message, accountKey: _readSessionKey?.call());
    return _chainInteraction(() => _handleArrival(arrival));
  }

  /// Handles one arrival while the process is alive.
  ///
  /// Returns the decision, or `null` when the message is not a notification this
  /// build understands or it outlived its own expiry.
  Future<MobileForegroundDecision?> handleDisplay(MobilePushMessage message) async {
    if (_disposed) return null;
    if (message.isWithdraw) {
      // The native bridge already removed the delivered notification; a
      // withdrawal must never be raised as a banner here.
      _logger.fine('ignored a withdrawal push in the display pipeline');
      return null;
    }
    final payload = message.payload;
    if (payload == null) {
      _logger.fine('dropped an unreadable push message');
      return null;
    }
    if (payload.isExpiredAt(_clock())) {
      // A late escalation must never wake a device for an ask that is over.
      _logger.info('dropped an expired push notification');
      return null;
    }

    _seenOwner?.registerItem(payload);
    final decision = MobileForegroundPolicy.decide(
      payload: payload,
      presence: _readPresence(),
      appInForeground: _isAppInForeground(),
      seenByUser: _seenOwner?.sees(payload),
    );
    lastDecision = decision;
    if (decision.isInAppOnly) {
      // The in-app prompt is the surface; push never mutates it.
      _logger.fine('push suppressed: the session is on screen');
      return decision;
    }

    // Reuses the one display path: preferences, permission, collapse, quiet
    // window, and `event_id` dedupe against the socket copy all apply here.
    await _notifications.handleEvent(message.canonicalEvent ?? const <String, dynamic>{});
    return decision;
  }

  /// Handles a tap or a button press on a presented notification.
  ///
  /// Approval, denial, and open all resolve through the existing router. A
  /// request that is already resolved, no longer known, or never replayed to
  /// this Client is dropped instead of being answered from the payload alone.
  Future<NotificationActionOutcome?> handleInteraction(MobilePushMessage message) =>
      _handleArrival(_arrivalFor(message, accountKey: _readSessionKey?.call()));

  /// True when the account generation changed since [arrival] was captured.
  ///
  /// A `null` capture is a pre-authentication cold start, not a different
  /// account, so it stays allowed and the authentication checks decide.
  bool _isStaleGeneration(_InteractionArrival arrival) {
    final captured = arrival.accountKey;
    if (captured == null) return false;
    return _readSessionKey?.call() != captured;
  }

  Future<NotificationActionOutcome?> _handleArrival(_InteractionArrival arrival) async {
    if (_disposed) return null;
    final message = arrival.message;
    final tapId = message.tapId;
    if (tapId != null && (_inFlightTapIds.contains(tapId) || _completedTapIds.contains(tapId))) {
      return null;
    }
    if (tapId != null) _inFlightTapIds.add(tapId);
    try {
      final payload = message.payload;
      if (payload == null) {
        _logger.fine('dropped an unreadable push interaction');
        return null;
      }
      if (!_isAuthenticated() && !_isAuthPending()) {
        _logger.info('dropped a push interaction while signed out');
        return NotificationActionOutcome.dropped;
      }
      if (_isStaleGeneration(arrival)) {
        _logger.info('dropped a push interaction from another account generation');
        return NotificationActionOutcome.dropped;
      }
      if (payload.isExpiredAt(_clock())) {
        _logger.info('dropped an interaction with an expired ask');
        return NotificationActionOutcome.stale;
      }

      final intent = NotificationAction.intentForWireId(message.actionId) ?? NotificationActionIntent.open;
      // A decision without a request id cannot name the ask it answers, so it
      // may only open the conversation.
      final requestId = arrival.requestId;
      final isDecision = intent != NotificationActionIntent.open && requestId != null && requestId.isNotEmpty;
      final NotificationActionOutcome outcome;
      if (isDecision) {
        final decisionKey = _decisionKey(payload.sessionId, requestId);
        if (_sentDecisionKeys.contains(decisionKey)) {
          _logger.fine('ignored a repeated decision for the same ask');
          await _ackIfActive(tapId);
          return NotificationActionOutcome.responded;
        }
        final actionOutcome = await _actionRouter.handle(
          payload,
          message.actionId,
          arrivedAt: arrival.arrivedAt,
          canRespond: () =>
              !_disposed &&
              (_isAuthenticated() || _isAuthPending()) &&
              !_isStaleGeneration(arrival),
        );
        if (_disposed) return null;
        if (actionOutcome == NotificationActionOutcome.responded) {
          _sentDecisionKeys.add(decisionKey);
        }
        outcome = actionOutcome;
      } else {
        final inventory = await _awaitAuthoritativeState();
        if (_disposed) return null;
        if (!_isAuthenticated()) {
          _logger.info('dropped a push interaction after sign-out');
          return NotificationActionOutcome.dropped;
        }
        if (_isStaleGeneration(arrival)) {
          _logger.info('dropped a push interaction after account switch');
          return NotificationActionOutcome.dropped;
        }
        if (payload.isExpiredAt(_clock())) {
          _logger.info('dropped an interaction with an expired ask');
          return NotificationActionOutcome.stale;
        }
        final readyAccountKey = _readSessionKey?.call();
        final openPushSession = _openPushSession;
        if (openPushSession != null) {
          bool isStillValid() =>
              !_disposed &&
              _isAuthenticated() &&
              (_readSessionKey == null || _readSessionKey() == readyAccountKey) &&
              !payload.isExpiredAt(_clock());
          final opened = await openPushSession(payload, inventory, isStillValid);
          if (_disposed) return null;
          outcome = opened
              ? NotificationActionOutcome.opened
              : (payload.isExpiredAt(_clock()) ? NotificationActionOutcome.stale : NotificationActionOutcome.dropped);
        } else {
          outcome = await _actionRouter.handle(payload, message.actionId);
          if (_disposed) return null;
        }
      }
      // The native queue keeps the press until it was answered or its
      // conversation was opened; a dropped or stale press is not acknowledged.
      if (outcome == NotificationActionOutcome.responded ||
          outcome == NotificationActionOutcome.opened) {
        await _ackIfActive(tapId);
      }
      _logger.info('push interaction handled: ${outcome.name}');
      return outcome;
    } finally {
      if (tapId != null) _inFlightTapIds.remove(tapId);
    }
  }

  /// Reconciles delivered notifications against authoritative state on open,
  /// resume, or conversation open.
  ///
  /// An ask is removed only when its own replay proved resolution (or terminal
  /// session end), or when its own connected device's loaded authoritative
  /// pending snapshot does not hold its request id. Opening a conversation
  /// alone, an offline device, a missing or stale snapshot, a still-open ask,
  /// a newer ask, tray read failure/timeout, or an account switch removes
  /// nothing. Finished-work entries are instead registered with the seen
  /// owner (see [_registerDeliveredResults]); they leave the tray only when
  /// their end is seen on screen.
  static String _decisionKey(String sessionId, String requestId) =>
      '$sessionId\u0000$requestId';

  /// A tray result the seen owner just reported becomes seen ended locally:
  /// its tray copy leaves on this device even when the Agent no longer knows
  /// the item. The Agent report itself stays the owner's normal path.
  void _handleItemSeen(NotificationSeenItem item, bool seen) {
    if (!seen || _disposed) return;
    final tracked = _deliveredResults.remove(item.identity);
    if (tracked == null) return;
    final key = _deliveredResultKey(tracked.accountKey, tracked.entry);
    if (!_completedDeliveredResults.add(key)) return;
    while (_completedDeliveredResults.length > 64) {
      _completedDeliveredResults.remove(_completedDeliveredResults.first);
    }
    unawaited(_removeSeenDeliveredResult(tracked));
  }

  Future<void> _removeSeenDeliveredResult(({DeliveredPushAsk entry, String accountKey}) tracked) async {
    if (_disposed || !_isAuthenticated()) return;
    if (_readSessionKey?.call() != tracked.accountKey) return;
    try {
      await _transport.removeDeliveredAsks(<DeliveredPushAsk>[tracked.entry]);
    } catch (error) {
      _logger.fine('could not remove a seen delivered result: $error');
    }
  }

  static String _deliveredResultKey(String accountKey, DeliveredPushAsk entry) =>
      '$accountKey\u0000${entry.sessionId}\u0000${entry.kind}\u0000'
      '${entry.requestId.isNotEmpty ? entry.requestId : entry.eventId}';

  /// Registers every finished-work tray entry with the seen owner.
  ///
  /// Registration does not evaluate: entries are wired for tray removal
  /// first, then one refresh reports the ones already on screen.
  void _registerDeliveredResults(List<DeliveredPushAsk> delivered, String accountKey) {
    final owner = _seenOwner;
    if (owner == null) return;
    var tracked = false;
    for (final entry in delivered) {
      final kind = NotificationKind.fromWire(entry.kind);
      if (kind == null || kind.isAsk) continue;
      if (entry.requestId.isEmpty && entry.eventId.isEmpty) continue;
      if (_completedDeliveredResults.contains(_deliveredResultKey(accountKey, entry))) continue;
      final item = owner.trackDeliveredItem(
        sessionId: entry.sessionId,
        kind: kind,
        requestId: entry.requestId.isEmpty ? null : entry.requestId,
        eventId: entry.eventId.isEmpty ? null : entry.eventId,
      );
      _deliveredResults[item.identity] = (entry: entry, accountKey: accountKey);
      tracked = true;
    }
    if (tracked) owner.refresh();
  }

  /// Coalesces overlapping reconciles (start, resume, attention, surface
  /// changes) into at most one queued rerun.
  Future<void> reconcileDeliveredAsks() async {
    if (_reconcilingDelivered) {
      _deliveredReconcileQueued = true;
      return;
    }
    _reconcilingDelivered = true;
    try {
      do {
        _deliveredReconcileQueued = false;
        await _reconcileDeliveredOnce();
      } while (_deliveredReconcileQueued && !_disposed);
    } finally {
      _reconcilingDelivered = false;
    }
  }

  Future<void> _reconcileDeliveredOnce() async {
    if (_disposed || !_transport.isSupported || !_isAuthenticated()) return;
    final capturedAccountKey = _readSessionKey?.call();
    if (capturedAccountKey == null) return;
    final inventory = await _awaitAuthoritativeState();
    if (inventory == null || _disposed || !_isAuthenticated()) return;
    if (_readSessionKey?.call() != capturedAccountKey) return;
    final List<DeliveredPushAsk> delivered;
    try {
      delivered = await _transport.deliveredAsks().timeout(_deliveredReadTimeout);
    } catch (error) {
      _logger.fine('delivered asks read failed during reconcile: $error');
      return;
    }
    if (_disposed || !_isAuthenticated()) return;
    if (_readSessionKey?.call() != capturedAccountKey) return;
    // Finished work painted while the app slept was never a live event:
    // register it so seeing its end reports through the owner, and leaves
    // the tray locally (see _handleItemSeen).
    _registerDeliveredResults(delivered, capturedAccountKey);
    if (_disposed || !_isAuthenticated()) return;
    if (_readSessionKey?.call() != capturedAccountKey) return;
    final resolved = _isAskResolvedByReplay;
    final resolveAsk = _resolveDeliveredAsk;
    final matching = <DeliveredPushAsk>[
      for (final ask in delivered)
        if ((NotificationKind.fromWire(ask.kind)?.isAsk ?? false) &&
            ((resolved?.call(ask) ?? false) || resolveAsk?.call(ask) == DeliveredAskState.answered))
          ask,
    ];
    if (matching.isEmpty) return;
    await _transport.removeDeliveredAsks(matching);
  }

  /// Removes delivered copies matching an explicit withdrawal or resolved
  /// event, including copies painted while the app was closed.
  ///
  /// A withdrawal naming a finished-work result removes that result's copy
  /// too; a terminal whole-session sweep still removes asks only. Identity
  /// falls back to the request id when the delivered entry carries no event
  /// id, as Android tray entries do.
  Future<void> removeMatchingDeliveredAsks({
    required String sessionId,
    String? kind,
    String? eventId,
    String? requestId,
    String? deviceId,
    bool allowWholeSession = false,
  }) async {
    if (_disposed || !_transport.isSupported) return;
    final List<DeliveredPushAsk> delivered;
    try {
      delivered = await _transport.deliveredAsks().timeout(_deliveredReadTimeout);
    } catch (error) {
      _logger.fine('delivered asks read failed during withdrawal: $error');
      return;
    }
    if (_disposed) return;
    final requestedKind = kind?.trim() ?? '';
    final hasExplicitIdentity = (eventId?.trim().isNotEmpty ?? false) || (requestId?.trim().isNotEmpty ?? false);
    final matching = <DeliveredPushAsk>[
      for (final entry in delivered)
        if (_matchesWithdrawalEntry(
          entry,
          sessionId: sessionId,
          requestedKind: requestedKind,
          eventId: eventId ?? '',
          requestId: requestId ?? '',
          deviceId: deviceId ?? '',
          hasExplicitIdentity: hasExplicitIdentity,
          allowWholeSession: allowWholeSession,
        ))
          entry,
    ];
    if (matching.isEmpty) return;
    await _transport.removeDeliveredAsks(matching);
  }

  bool _matchesWithdrawalEntry(
    DeliveredPushAsk entry, {
    required String sessionId,
    required String requestedKind,
    required String eventId,
    required String requestId,
    required String deviceId,
    required bool hasExplicitIdentity,
    required bool allowWholeSession,
  }) {
    final entryKind = NotificationKind.fromWire(entry.kind);
    if (entryKind == null || entry.sessionId != sessionId) return false;
    if (requestedKind.isNotEmpty) {
      if (entry.kind != requestedKind) return false;
    } else if (allowWholeSession && !entryKind.isAsk) {
      // A terminal session ends its pending asks; results end by being seen.
      return false;
    }
    if (hasExplicitIdentity) {
      return entry.matches(
        sessionId: sessionId,
        kind: entry.kind,
        eventId: eventId,
        requestId: requestId,
        deviceId: deviceId,
      );
    }
    if (!allowWholeSession) return false;
    return deviceId.isEmpty || entry.deviceId.isEmpty || entry.deviceId == deviceId;
  }

  Future<void> _ackIfActive(String? tapId) async {
    if (tapId == null || _disposed) return;
    _completedTapIds.add(tapId);
    while (_completedTapIds.length > _maxCompletedTapIds) {
      _completedTapIds.remove(_completedTapIds.first);
    }
    await _transport.ackInteraction(tapId);
  }

  Future<List<DeviceConfig>?> _awaitAuthoritativeState() async {
    final ready = _awaitReady;
    if (ready == null) return null;
    try {
      final timeout = _readinessTimeout;
      if (timeout == null) return await ready();
      return await ready().timeout(timeout);
    } on TimeoutException {
      // The router and strict opener still fail closed without authoritative state.
      _logger.info('push interaction proceeded without a replayed ask');
    } catch (error) {
      _logger.fine('push interaction readiness failed: $error');
    }
    return null;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _seenOwner?.removeSeenChangedListener(_seenListener);
    _deliveredResults.clear();
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
  }
}

/// What one tap was bound to when it arrived.
///
/// The binding is captured at arrival, not when the tap is handled: a queued tap
/// must not inherit an account switch, a different registered device, or a newer
/// ask that happened while it waited.
class _InteractionArrival {
  const _InteractionArrival({
    required this.message,
    required this.accountKey,
    required this.deviceId,
    required this.requestId,
    required this.arrivedAt,
  });

  final MobilePushMessage message;

  /// The account generation at arrival; `null` before authentication exists.
  final String? accountKey;

  /// The explicitly registered origin device identity the payload names.
  final String? deviceId;

  /// The ask the tap answers, when it names one.
  final String? requestId;

  /// The moment the app took the press; the bounded ask wait counts from here.
  final DateTime arrivedAt;
}
