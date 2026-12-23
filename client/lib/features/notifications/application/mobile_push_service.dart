import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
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

/// What the app already knows about a delivered notification's ask.
enum DeliveredAskState {
  /// The same request is still waiting for an answer.
  pending,

  /// The ask is over; the delivered notification is stale.
  answered,

  /// The session or its state is not loaded, so nothing is removed.
  unknown,
}

/// Decides [DeliveredAskState] for one delivered notification.
typedef DeliveredAskStateResolver =
    DeliveredAskState Function(
      DeliveredPushAsk delivered,
    );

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
    DeliveredAskStateResolver? resolveDeliveredAsk,
    Duration? readinessTimeout,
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
       _resolveDeliveredAsk = resolveDeliveredAsk,
       _readinessTimeout = readinessTimeout,
       _clock = clock ?? DateTime.now;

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

  /// Answers what the loaded app state knows about one delivered notification.
  final DeliveredAskStateResolver? _resolveDeliveredAsk;

  final Duration? _readinessTimeout;
  final DateTime Function() _clock;

  /// One resume pass at a time: a second resume joins nothing and starts nothing.
  Future<void>? _deliveredWithdraw;

  /// Pending state arrived while a pass was running; run exactly one more.
  bool _deliveredWithdrawRerun = false;

  static final Logger _logger = Logger('notifications.push.service');
  static const int _maxCompletedTapIds = 64;

  final List<StreamSubscription<MobilePushMessage>> _subscriptions = [];
  final Set<String> _inFlightTapIds = <String>{};
  final Set<String> _completedTapIds = <String>{};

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
    final pending = _transport.takePendingInteractions();
    final pendingBatch = _chainInteraction(() async {
      for (final message in await pending) {
        if (_disposed) break;
        await _handleArrival(_arrivalFor(message, accountKey: pendingAccountKey));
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
  _InteractionArrival _arrivalFor(MobilePushMessage message, {String? accountKey}) {
    final payload = message.payload;
    return _InteractionArrival(
      message: message,
      accountKey: accountKey,
      deviceId: payload?.deviceId,
      requestId: payload?.requestId,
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
      final intent = NotificationAction.intentForWireId(message.actionId) ?? NotificationActionIntent.open;
      // A decision without a request id cannot name the ask it answers, so it
      // may only open the conversation.
      final isDecision = intent != NotificationActionIntent.open && arrival.requestId != null;
      final NotificationActionOutcome outcome;
      final openPushSession = _openPushSession;
      if (!isDecision) {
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
      } else {
        // A decision names an origin device too: the one explicit registered
        // identity in the fresh snapshot, never a hardware identifier.
        final origin = _matchOriginDevice(
          inventory ?? const <DeviceConfig>[],
          deviceId: arrival.deviceId,
        );
        if (origin == null) {
          _logger.info('dropped a push decision: origin device is not registered');
          await _ackIfActive(tapId);
          return NotificationActionOutcome.dropped;
        }
        outcome = await _actionRouter.handle(payload, message.actionId);
        if (_disposed) return null;
      }
      await _ackIfActive(tapId);
      _logger.info('push interaction handled: ${outcome.name}');
      return outcome;
    } finally {
      if (tapId != null) _inFlightTapIds.remove(tapId);
    }
  }

  /// What a delivered notification's ask state is, from the pending requests
  /// the app already holds for that session.
  ///
  /// A session the app does not know is [DeliveredAskState.unknown] and is
  /// never removed. The same holds while pending state is not known: a session
  /// that is only listed has no loaded pending snapshot, so an empty list there
  /// proves nothing. A waiting or blocked snapshot may still be holding the ask
  /// even before its pending list arrives, so it keeps the notification.
  ///
  /// When the copy names a request, only that request keeps it: a different
  /// pending ask in the same session is a newer ask. When it names none, any
  /// pending request keeps it, because the copy cannot be told apart.
  static DeliveredAskState askState({
    required DeliveredPushAsk delivered,
    required bool sessionKnown,
    required Iterable<String> pendingRequestIds,
    bool pendingStateKnown = true,
    bool awaitingAsk = false,
  }) {
    if (!sessionKnown) return DeliveredAskState.unknown;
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

  /// Removes delivered ask notifications the app already knows are answered.
  ///
  /// Runs on open and on resume because Apple does not guarantee a silent push.
  /// It waits for the same authoritative bootstrap an interaction uses and
  /// removes nothing when that state is unavailable: an unknown ask is kept.
  Future<void> withdrawAnsweredDelivered() {
    if (_disposed || !_transport.isSupported) return Future<void>.value();
    if (!_isAuthenticated() && !_isAuthPending()) return Future<void>.value();
    final resolve = _resolveDeliveredAsk;
    if (resolve == null) return Future<void>.value();
    final inFlight = _deliveredWithdraw;
    if (inFlight != null) {
      // Pending state that arrives during a pass must still be applied; the
      // pass reruns once when it finishes instead of being dropped.
      _deliveredWithdrawRerun = true;
      return inFlight;
    }
    final pass = _withdrawAnsweredDelivered(resolve);
    _deliveredWithdraw = pass;
    return pass.whenComplete(() {
      if (!identical(_deliveredWithdraw, pass)) return;
      _deliveredWithdraw = null;
      if (!_deliveredWithdrawRerun) return;
      _deliveredWithdrawRerun = false;
      unawaited(withdrawAnsweredDelivered());
    });
  }

  Future<void> _withdrawAnsweredDelivered(DeliveredAskStateResolver resolve) async {
    final inventory = await _awaitAuthoritativeState();
    if (_disposed || inventory == null) return;
    if (!_isAuthenticated()) return;
    final delivered = await _transport.deliveredAsks();
    if (_disposed) return;
    final removable = <DeliveredPushAsk>[];
    for (final ask in delivered) {
      final kind = NotificationKind.fromWire(ask.kind);
      // Only asks are withdrawn: a result notification is not waiting for anyone.
      if (kind == null || !kind.isAsk) continue;
      if (resolve(ask) == DeliveredAskState.answered) removable.add(ask);
    }
    if (removable.isEmpty) return;
    await _transport.removeDeliveredAsks(removable);
    _logger.info('withdrew ${removable.length} answered delivered notification(s)');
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
  });

  final MobilePushMessage message;

  /// The account generation at arrival; `null` before authentication exists.
  final String? accountKey;

  /// The explicitly registered origin device identity the payload names.
  final String? deviceId;

  /// The ask the tap answers, when it names one.
  final String? requestId;
}
