import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/notifications/application/notification_action_router.dart';
import 'package:sanad_client/features/notifications/application/notification_service.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_message.dart';
import 'package:sanad_client/features/notifications/domain/models/mobile_push_transport.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_presence.dart';
import 'package:sanad_client/features/notifications/domain/services/mobile_foreground_policy.dart';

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
    Future<bool> Function(
      NotificationPayload payload,
      bool Function() isStillValid,
    )? openPushSession,
    Future<void> Function()? awaitReady,
    Duration? readinessTimeout,
    DateTime Function()? clock,
  })  : _transport = transport,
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
        _clock = clock ?? DateTime.now;

  static bool _notAuthenticated() => false;
  static bool _notPending() => false;

  /// Resolves and opens an Android push session strictly against the registered
  /// origin device, refreshing sessions on a cache miss and rechecking account
  /// generation and expiry right before navigation.
  static Future<bool> openVerifiedPushSession({
    required NotificationPayload payload,
    required List<DeviceConfig> Function() readDevices,
    required List<Session> Function(String deviceId) sessionsForDevice,
    required Future<List<Session>> Function(DeviceConfig device) refreshSessions,
    required bool Function() isStillValid,
    required Future<void> Function(ConversationDestination destination) openDestination,
  }) async {
    final origin = _matchOriginDevice(
      readDevices(),
      deviceId: payload.deviceId,
      hardwareId: payload.hardwareId,
    );
    if (origin == null) {
      _logger.info('dropped Android push tap: origin device is not registered');
      return false;
    }
    var exists = sessionsForDevice(origin.id).any((session) => session.id == payload.sessionId);
    if (!exists) {
      try {
        final refreshed = await refreshSessions(origin);
        exists = refreshed.any((session) => session.id == payload.sessionId);
      } catch (error) {
        _logger.fine('Android push session refresh failed: $error');
        return false;
      }
    }
    if (!exists) {
      _logger.info('dropped Android push tap: session is absent on origin device');
      return false;
    }
    if (!isStillValid()) {
      _logger.info('dropped Android push tap: session or expiry changed before navigation');
      return false;
    }
    await openDestination(
      ConversationDestination.session(deviceId: origin.id, sessionId: payload.sessionId),
    );
    return true;
  }

  static DeviceConfig? _matchOriginDevice(
    List<DeviceConfig> devices, {
    String? deviceId,
    String? hardwareId,
  }) {
    final hasDeviceId = deviceId != null && deviceId.isNotEmpty;
    final hasHardwareId = hardwareId != null && hardwareId.isNotEmpty;
    if (!hasDeviceId && !hasHardwareId) return null;
    for (final device in devices) {
      if (hasDeviceId && device.representsDeviceId(deviceId)) return device;
      if (hasHardwareId && device.representsDeviceId(hardwareId)) return device;
    }
    return null;
  }

  final MobilePushTransport _transport;
  final NotificationService _notifications;
  final NotificationActionRouter _actionRouter;
  final NotificationPresence Function() _readPresence;
  final bool Function() _isAppInForeground;
  final bool Function() _isAuthenticated;
  final bool Function() _isAuthPending;
  final String? Function()? _readSessionKey;
  final Future<bool> Function(
    NotificationPayload payload,
    bool Function() isStillValid,
  )? _openPushSession;

  /// Waits for the authoritative state an interaction needs.
  ///
  /// The bridge delegates to `GatewayConnectionCubit` bootstrap readiness so
  /// this service does not own a competing poller or timeout.
  final Future<void> Function()? _awaitReady;

  final Duration? _readinessTimeout;
  final DateTime Function() _clock;

  static final Logger _logger = Logger('notifications.push.service');
  static const int _maxCompletedTapIds = 64;

  final List<StreamSubscription<MobilePushMessage>> _subscriptions = [];
  final Set<String> _inFlightTapIds = <String>{};
  final Set<String> _completedTapIds = <String>{};
  bool _started = false;
  bool _disposed = false;

  /// Applies the foreground rule to the last arrival, for tests and diagnostics.
  MobileForegroundDecision? lastDecision;

  Future<void> start() async {
    if (_started || _disposed || !_transport.isSupported) return;
    _started = true;
    _subscriptions.add(_transport.displays.listen(
      (message) => unawaited(handleDisplay(message)),
      onError: (Object error) => _logger.warning('push display stream error', error),
    ));
    _subscriptions.add(_transport.interactions.listen(
      (message) => unawaited(handleInteraction(message)),
      onError: (Object error) => _logger.warning('push interaction stream error', error),
    ));
    final pending = await _transport.takePendingInteractions();
    for (final message in pending) {
      if (_disposed) break;
      await handleInteraction(message);
    }
  }

  /// Handles one arrival while the process is alive.
  ///
  /// Returns the decision, or `null` when the message is not a notification this
  /// build understands or it outlived its own expiry.
  Future<MobileForegroundDecision?> handleDisplay(MobilePushMessage message) async {
    if (_disposed) return null;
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
  Future<NotificationActionOutcome?> handleInteraction(MobilePushMessage message) async {
    if (_disposed) return null;
    final tapId = message.tapId;
    if (tapId != null &&
        (_inFlightTapIds.contains(tapId) || _completedTapIds.contains(tapId))) {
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
      final startSessionKey = _readSessionKey?.call();
      await _awaitAuthoritativeState();
      if (_disposed) return null;
      if (!_isAuthenticated()) {
        _logger.info('dropped a push interaction after sign-out');
        await _ackIfActive(tapId);
        return NotificationActionOutcome.dropped;
      }
      final readySessionKey = _readSessionKey?.call();
      if (startSessionKey != null && readySessionKey != startSessionKey) {
        _logger.info('dropped a push interaction after account switch');
        await _ackIfActive(tapId);
        return NotificationActionOutcome.dropped;
      }
      if (payload.isExpiredAt(_clock())) {
        _logger.info('dropped an interaction with an expired ask');
        await _ackIfActive(tapId);
        return NotificationActionOutcome.stale;
      }

      final intent =
          NotificationAction.intentForWireId(message.actionId) ?? NotificationActionIntent.open;
      final NotificationActionOutcome outcome;
      final openPushSession = _openPushSession;
      if (intent == NotificationActionIntent.open && openPushSession != null) {
        bool isStillValid() =>
            !_disposed &&
            _isAuthenticated() &&
            (_readSessionKey == null || _readSessionKey() == readySessionKey) &&
            !payload.isExpiredAt(_clock());
        final opened = await openPushSession(payload, isStillValid);
        if (_disposed) return null;
        outcome = opened
            ? NotificationActionOutcome.opened
            : (payload.isExpiredAt(_clock())
                ? NotificationActionOutcome.stale
                : NotificationActionOutcome.dropped);
      } else {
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

  Future<void> _ackIfActive(String? tapId) async {
    if (tapId == null || _disposed) return;
    _completedTapIds.add(tapId);
    while (_completedTapIds.length > _maxCompletedTapIds) {
      _completedTapIds.remove(_completedTapIds.first);
    }
    await _transport.ackInteraction(tapId);
  }

  Future<void> _awaitAuthoritativeState() async {
    final ready = _awaitReady;
    if (ready == null) return;
    try {
      final timeout = _readinessTimeout;
      if (timeout == null) {
        await ready();
      } else {
        await ready().timeout(timeout);
      }
    } on TimeoutException {
      // The router and strict opener still fail closed without authoritative state.
      _logger.info('push interaction proceeded without a replayed ask');
    } catch (error) {
      _logger.fine('push interaction readiness failed: $error');
    }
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
