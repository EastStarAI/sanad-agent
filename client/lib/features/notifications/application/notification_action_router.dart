import 'dart:async';

import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';
import 'package:sanad_client/features/notifications/domain/services/notification_ask_registry.dart';

/// What happened to a notification interaction.
enum NotificationActionOutcome {
  /// The session surface was opened (plain click, or an action this build
  /// cannot name).
  opened,

  /// The approval was sent to the Agent through the existing command path.
  responded,

  /// The request was already resolved (or is no longer known), so nothing was
  /// sent.
  stale,

  /// The interaction named something this Client must not act on.
  dropped,
}

/// Routes a notification interaction to the existing conversation surfaces.
///
/// Two laws hold here:
/// - An approval is sent only through the existing `tool_permission_response`
///   command, with the request the Client already holds; the notification never
///   constructs a decision from its own payload alone.
/// - Nothing is mutated optimistically. A response changes no Client state; the
///   in-app prompt clears from the Agent's resolved event, exactly as it does
///   when the user answers in the app.
class NotificationActionRouter {
  NotificationActionRouter({
    required DeviceSuspendedRequest? Function(String sessionId, {String? deviceId}) readPendingAsk,
    required Future<void> Function(NotificationPayload payload) openSession,
    required Future<void> Function(
      DeviceSuspendedRequest request,
      NotificationActionIntent intent,
      NotificationPayload payload,
    ) respondToAsk,
    NotificationAskRegistry? askRegistry,
    Duration waitTimeout = Duration.zero,
    DateTime Function()? clock,
  })  : _readPendingAsk = readPendingAsk,
        _askRegistry = askRegistry,
        _waitTimeout = waitTimeout,
        _openSession = openSession,
        _respondToAsk = respondToAsk,
        _clock = clock ?? DateTime.now;

  final DeviceSuspendedRequest? Function(String sessionId, {String? deviceId}) _readPendingAsk;
  final NotificationAskRegistry? _askRegistry;
  final Duration _waitTimeout;
  final Future<void> Function(NotificationPayload payload) _openSession;
  final Future<void> Function(
    DeviceSuspendedRequest request,
    NotificationActionIntent intent,
    NotificationPayload payload,
  ) _respondToAsk;
  final DateTime Function() _clock;

  static final Logger _logger = Logger('notifications.actions');

  Future<NotificationActionOutcome> handle(
    NotificationPayload payload,
    String? actionId, {
    DateTime? arrivedAt,
    bool Function()? canRespond,
  }) async {
    final now = _clock();
    if (payload.isExpiredAt(now)) {
      _logger.info('dropped a notification action for an expired ask');
      return NotificationActionOutcome.stale;
    }

    // A platform may report the payload itself instead of an action id. An
    // action this build cannot name is never forwarded as a decision; it opens
    // the session, where the user answers with full context.
    final intent = NotificationAction.intentForWireId(actionId) ??
        NotificationActionIntent.open;

    if (intent == NotificationActionIntent.open) {
      await _openSession(payload);
      return NotificationActionOutcome.opened;
    }

    if (!payload.kind.supportsApprovalActions) {
      _logger.info('dropped an approval action for a non-approval kind');
      return NotificationActionOutcome.dropped;
    }

    // A decision answers one named ask. Without that identity the tap may only
    // open the conversation, where the user answers with full context.
    final requestId = payload.requestId;
    if (requestId == null || requestId.isEmpty) {
      await _openSession(payload);
      return NotificationActionOutcome.opened;
    }

    final match = _findMatch(payload.sessionId, requestId, payload.deviceId);
    if (match != null) {
      return _answer(match.request, intent, payload, canRespond);
    }
    if (_isResolved(payload.sessionId, requestId, payload.deviceId)) {
      _logger.info('dropped a notification approval: the ask is no longer pending');
      return NotificationActionOutcome.stale;
    }

    // The wait counts from the press's real arrival, so queue and bootstrap time
    // are inside the bound, and expiry can only shorten it.
    final deadline = (arrivedAt ?? now).add(_waitTimeout);
    final expiresAt = payload.expiresAt;
    final waitDeadline = expiresAt != null && expiresAt.isBefore(deadline) ? expiresAt : deadline;
    final remaining = waitDeadline.difference(now);
    final registry = _askRegistry;
    if (remaining > Duration.zero && registry != null) {
      final waited = await _waitForAsk(
        registry,
        payload.sessionId,
        requestId,
        payload.deviceId,
        remaining,
      );
      if (waited.match != null) {
        return _answer(waited.match!.request, intent, payload, canRespond);
      }
      if (waited.resolved) {
        _logger.info('dropped a notification approval: the ask resolved while waiting');
        return NotificationActionOutcome.stale;
      }
    }

    if (payload.isExpiredAt(_clock())) {
      _logger.info('dropped a notification approval: the ask expired while waiting');
      return NotificationActionOutcome.stale;
    }
    if (canRespond != null && !canRespond()) {
      _logger.info('dropped a notification approval: the interaction is no longer valid');
      return NotificationActionOutcome.dropped;
    }
    // The wait ended without the ask: never a silent loss, the user answers in
    // the conversation the notification named.
    await _openSession(payload);
    return NotificationActionOutcome.opened;
  }

  PendingAskMatch? _findMatch(String sessionId, String requestId, String? deviceId) {
    final registry = _askRegistry;
    if (registry != null) {
      return registry.findPending(
        sessionId: sessionId,
        requestId: requestId,
        deviceId: deviceId,
      );
    }
    final pending = _readPendingAsk(sessionId, deviceId: deviceId);
    if (pending == null || pending.requestId != requestId) return null;
    return PendingAskMatch(request: pending, deviceId: '');
  }

  bool _isResolved(String sessionId, String requestId, String? deviceId) =>
      _askRegistry?.isProvenResolved(
        sessionId: sessionId,
        deviceId: deviceId,
        requestId: requestId,
      ) ??
      false;

  Future<NotificationActionOutcome> _answer(
    DeviceSuspendedRequest ask,
    NotificationActionIntent intent,
    NotificationPayload payload,
    bool Function()? canRespond,
  ) async {
    if (canRespond != null && !canRespond()) {
      _logger.info('dropped a notification approval: the interaction is no longer valid');
      return NotificationActionOutcome.dropped;
    }
    // The responder routes through the ask's own device identity, so the
    // answer reaches the Agent that raised this ask.
    await _respondToAsk(ask, intent, payload);
    return NotificationActionOutcome.responded;
  }

  Future<_AskWait> _waitForAsk(
    NotificationAskRegistry registry,
    String sessionId,
    String requestId,
    String? deviceId,
    Duration timeout,
  ) {
    final completer = Completer<_AskWait>();
    late final Timer timer;
    void evaluate() {
      if (completer.isCompleted) return;
      final match = registry.findPending(
        sessionId: sessionId,
        requestId: requestId,
        deviceId: deviceId,
      );
      if (match != null) {
        completer.complete(_AskWait(match: match));
        return;
      }
      if (registry.isProvenResolved(
        sessionId: sessionId,
        deviceId: deviceId,
        requestId: requestId,
      )) {
        completer.complete(const _AskWait(resolved: true));
      }
    }

    void listener() => evaluate();
    registry.addListener(listener);
    timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete(const _AskWait());
    });
    evaluate();
    return completer.future.whenComplete(() {
      registry.removeListener(listener);
      timer.cancel();
    });
  }
}

class _AskWait {
  const _AskWait({this.match, this.resolved = false});

  final PendingAskMatch? match;
  final bool resolved;
}
