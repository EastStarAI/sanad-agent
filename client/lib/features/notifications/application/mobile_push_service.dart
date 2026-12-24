import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_service.dart';
import 'package:sanad_client/features/notifications/data/pending_notification_decision_store.dart';
import 'package:sanad_client/features/notifications/domain/models/delivered_push_ask.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_message.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_transport.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_kind.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';
import 'package:sanad_client/features/notifications/domain/services/mobile_foreground_policy.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_ask_registry.dart';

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
    NotificationAskRegistry? askRegistry,
    PendingNotificationDecisionStore? pendingDecisionStore,
    String? Function()? readAccountId,
    DateTime Function()? clock,
  }) : _transport = transport,
       _notifications = notifications,
       _actionRouter = actionRouter,
       _readPresence = readPresence,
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
       _askRegistry = askRegistry,
       _pendingDecisionStore = pendingDecisionStore,
       _readAccountId = readAccountId,
       _clock = clock ?? DateTime.now;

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
    required Future<void> Function(ConversationDestination destination) openDestination,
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
    await openDestination(
      ConversationDestination.session(deviceId: origin.id, sessionId: payload.sessionId),
    );
    return true;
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
  final NotificationAskRegistry? _askRegistry;
  final PendingNotificationDecisionStore? _pendingDecisionStore;
  final String? Function()? _readAccountId;
  final DateTime Function() _clock;

  static final Logger _logger = Logger('notifications.push.service');
  static const int _maxCompletedTapIds = 64;

  final List<StreamSubscription<MobilePushMessage>> _subscriptions = [];
  final Set<String> _inFlightTapIds = <String>{};
  final Set<String> _completedTapIds = <String>{};
  final Set<String> _sentDecisionKeys = <String>{};
  Future<void>? _restorePending;
  bool _pruningDecisions = false;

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
    _askRegistry?.addListener(_onAskRegistryChanged);
    final pendingBatch = _chainInteraction(() async {
      for (final message in await pending) {
        if (_disposed) break;
        await _handleArrival(
          _arrivalFor(message, accountKey: pendingAccountKey, arrivedAt: pendingArrivedAt),
        );
      }
      await restorePendingDecisions();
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

    final decision = MobileForegroundPolicy.decide(
      payload: payload,
      presence: _readPresence(),
      appInForeground: _isAppInForeground(),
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
        await _ackIfActive(tapId);
        return null;
      }
      if (!_isAuthenticated() && !_isAuthPending()) {
        _logger.info('dropped a push interaction while signed out');
        await _ackIfActive(tapId);
        return NotificationActionOutcome.dropped;
      }
      if (_isStaleGeneration(arrival)) {
        _logger.info('dropped a push interaction from another account generation');
        await _ackIfActive(tapId);
        return NotificationActionOutcome.dropped;
      }
      if (payload.isExpiredAt(_clock())) {
        _logger.info('dropped an interaction with an expired ask');
        await _ackIfActive(tapId);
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
        await _recordPendingDecision(arrival, message.actionId!, payload);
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
        switch (actionOutcome) {
          case NotificationActionOutcome.responded:
            _sentDecisionKeys.add(decisionKey);
          case NotificationActionOutcome.stale:
            await _removePendingDecision(payload.sessionId, requestId);
          case NotificationActionOutcome.dropped:
            if ((!_isAuthenticated() && !_isAuthPending()) || _isStaleGeneration(arrival)) {
              await _removePendingDecision(payload.sessionId, requestId);
            }
          case NotificationActionOutcome.opened:
            break;
        }
        outcome = actionOutcome;
      } else {
        final inventory = await _awaitAuthoritativeState();
        if (_disposed) return null;
        if (!_isAuthenticated()) {
          _logger.info('dropped a push interaction after sign-out');
          await _ackIfActive(tapId);
          return NotificationActionOutcome.dropped;
        }
        if (_isStaleGeneration(arrival)) {
          _logger.info('dropped a push interaction after account switch');
          await _ackIfActive(tapId);
          return NotificationActionOutcome.dropped;
        }
        if (payload.isExpiredAt(_clock())) {
          _logger.info('dropped an interaction with an expired ask');
          await _ackIfActive(tapId);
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
      await _ackIfActive(tapId);
      _logger.info('push interaction handled: ${outcome.name}');
      return outcome;
    } finally {
      if (tapId != null) _inFlightTapIds.remove(tapId);
    }
  }

  /// Reconciles delivered ask notifications against authoritative state on open
  /// or resume.
  ///
  /// An ask is removed only when its own replay proved resolution (or terminal
  /// session end), or when its own connected device's loaded authoritative
  /// pending snapshot does not hold its request id. Opening a conversation
  /// alone, an offline device, a missing or stale snapshot, a still-open ask,
  /// a newer ask, tray read failure/timeout, or an account switch removes
  /// nothing.
  /// Delivers decisions that outlived the process that received them.
  ///
  /// Each exact pending ask is answered at most once per run; an ended ask,
  /// expiry, sign-out, or a different account drops the stored decision.
  Future<void> restorePendingDecisions() {
    final running = _restorePending;
    if (running != null) return running;
    final future = _restorePendingDecisions();
    _restorePending = future;
    return future.whenComplete(() {
      if (identical(_restorePending, future)) _restorePending = null;
    });
  }

  Future<void> _restorePendingDecisions() async {
    final store = _pendingDecisionStore;
    if (store == null || _disposed || !_transport.isSupported) return;
    if (!_isAuthenticated()) {
      if (!_isAuthPending()) await clearPendingDecisions();
      return;
    }
    final List<PendingNotificationDecision> decisions;
    try {
      decisions = await store.read();
    } catch (error) {
      _logger.fine('pending decision restore read failed: $error');
      return;
    }
    for (final decision in decisions) {
      if (_disposed) return;
      if (!_isAuthenticated()) {
        if (!_isAuthPending()) await clearPendingDecisions();
        return;
      }
      if (_decisionAccountDropped(decision) || _decisionEnded(decision)) {
        await _removePendingDecision(decision.sessionId, decision.requestId);
        continue;
      }
      final key = _decisionKey(decision.sessionId, decision.requestId);
      if (_sentDecisionKeys.contains(key)) continue;
      final payload = _decisionPayload(decision);
      if (payload == null) {
        await _removePendingDecision(decision.sessionId, decision.requestId);
        continue;
      }
      final outcome = await _actionRouter.handle(
        payload,
        decision.actionId,
        arrivedAt: _clock(),
        canRespond: () =>
            !_disposed && _isAuthenticated() && !_decisionAccountDropped(decision),
      );
      if (_disposed) return;
      if (outcome == NotificationActionOutcome.responded) {
        _sentDecisionKeys.add(key);
      } else if (outcome == NotificationActionOutcome.stale ||
          outcome == NotificationActionOutcome.dropped) {
        await _removePendingDecision(decision.sessionId, decision.requestId);
      }
    }
  }

  Future<void> clearPendingDecisions() async {
    _sentDecisionKeys.clear();
    try {
      await _pendingDecisionStore?.clear();
    } catch (error) {
      _logger.warning('could not clear pending notification decisions: $error');
    }
  }

  Future<void> _prunePendingDecisions() async {
    final store = _pendingDecisionStore;
    if (store == null || _disposed || _pruningDecisions) return;
    _pruningDecisions = true;
    try {
      final decisions = await store.read();
      for (final decision in decisions) {
        if (_disposed) return;
        if (_decisionAccountDropped(decision) || _decisionEnded(decision)) {
          await _removePendingDecision(decision.sessionId, decision.requestId);
        }
      }
    } catch (error) {
      _logger.fine('pending decision prune failed: $error');
    } finally {
      _pruningDecisions = false;
    }
  }

  void _onAskRegistryChanged() {
    unawaited(_prunePendingDecisions());
  }

  static String _decisionKey(String sessionId, String requestId) =>
      '$sessionId\u0000$requestId';

  NotificationPayload? _decisionPayload(PendingNotificationDecision decision) =>
      NotificationPayload.fromPresentationPayload(decision.payload);

  DeliveredPushAsk _decisionAsk(PendingNotificationDecision decision) {
    final payload = _decisionPayload(decision);
    return DeliveredPushAsk(
      handle: 'decision:${decision.sessionId}:${decision.requestId}',
      sessionId: decision.sessionId,
      kind: (payload?.kind ?? NotificationKind.permissionRequest).wire,
      requestId: decision.requestId,
      deviceId: decision.deviceId,
    );
  }

  bool _decisionAccountDropped(PendingNotificationDecision decision) {
    final account = _readAccountId?.call();
    if (account == null) return false;
    return decision.accountId != null && decision.accountId != account;
  }

  bool _decisionEnded(PendingNotificationDecision decision) {
    final ask = _decisionAsk(decision);
    if (_isAskResolvedByReplay?.call(ask) ?? false) return true;
    if (_resolveDeliveredAsk?.call(ask) == DeliveredAskState.answered) return true;
    final payload = _decisionPayload(decision);
    if (payload == null || payload.isExpiredAt(_clock())) return true;
    final registry = _askRegistry;
    if (registry == null) return false;
    if (registry.findPending(
          sessionId: decision.sessionId,
          requestId: decision.requestId,
          deviceId: decision.deviceId,
        ) !=
        null) {
      return false;
    }
    final current = registry.pendingFor(decision.sessionId, deviceId: decision.deviceId);
    return current != null && current.requestId != decision.requestId;
  }

  Future<void> _recordPendingDecision(
    _InteractionArrival arrival,
    String actionId,
    NotificationPayload payload,
  ) async {
    final store = _pendingDecisionStore;
    final requestId = arrival.requestId;
    if (store == null || requestId == null || requestId.isEmpty) return;
    try {
      await store.write(
        PendingNotificationDecision(
          sessionId: payload.sessionId,
          requestId: requestId,
          deviceId: payload.deviceId ?? '',
          actionId: actionId,
          accountId: _readAccountId?.call(),
          payload: payload.toPresentationPayload(),
        ),
      );
    } catch (error) {
      _logger.warning('could not record a pending notification decision: $error');
    }
  }

  Future<void> _removePendingDecision(String sessionId, String requestId) async {
    try {
      await _pendingDecisionStore?.remove(sessionId: sessionId, requestId: requestId);
    } catch (error) {
      _logger.warning('could not remove a pending notification decision: $error');
    }
  }

  Future<void> reconcileDeliveredAsks() async {
    if (_disposed || !_transport.isSupported || !_isAuthenticated()) return;
    final capturedAccountKey = _readSessionKey?.call();
    if (capturedAccountKey == null) return;
    await _prunePendingDecisions();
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
    final resolved = _isAskResolvedByReplay;
    final resolveAsk = _resolveDeliveredAsk;
    if (resolved == null && resolveAsk == null) return;
    final matching = <DeliveredPushAsk>[
      for (final ask in delivered)
        if ((NotificationKind.fromWire(ask.kind)?.isAsk ?? false) &&
            ((resolved?.call(ask) ?? false) || resolveAsk?.call(ask) == DeliveredAskState.answered))
          ask,
    ];
    if (matching.isEmpty) return;
    await _transport.removeDeliveredAsks(matching);
  }

  /// Removes delivered ask copies matching an explicit withdrawal or resolved
  /// event, including copies painted while the app was closed.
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
    final matching = <DeliveredPushAsk>[
      for (final ask in delivered)
        if (ask.sessionId == sessionId &&
            (NotificationKind.fromWire(ask.kind)?.isAsk ?? false) &&
            (kind == null || kind.isEmpty || ask.kind == kind) &&
            (deviceId == null || deviceId.isEmpty || ask.deviceId.isEmpty || ask.deviceId == deviceId) &&
            ((eventId != null && eventId.isNotEmpty)
                ? ask.eventId == eventId
                : (requestId != null && requestId.isNotEmpty ? ask.requestId == requestId : allowWholeSession)))
          ask,
    ];
    if (matching.isEmpty) return;
    await _transport.removeDeliveredAsks(matching);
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
    _askRegistry?.removeListener(_onAskRegistryChanged);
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

  /// The real arrival instant; the bounded ask wait counts from here.
  final DateTime arrivedAt;
}
