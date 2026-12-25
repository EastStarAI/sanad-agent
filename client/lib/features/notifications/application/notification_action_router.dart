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
    required Future<bool> Function(NotificationPayload payload) openSession,
    Future<bool> Function(NotificationPayload payload)? openVerifiedSession,
    required Future<bool> Function(
      DeviceSuspendedRequest request,
      NotificationActionIntent intent,
      NotificationPayload payload,
    ) respondToAsk,
    NotificationAskRegistry? askRegistry,
    Duration waitTimeout = Duration.zero,
    DateTime Function()? clock,
    Future<void> Function(NotificationPayload payload)? prepareAskSession,
  })  : assert(
          waitTimeout == Duration.zero || openVerifiedSession != null,
          'a timed decision fallback requires a verified opener',
        ),
        _readPendingAsk = readPendingAsk,
        _askRegistry = askRegistry,
        _waitTimeout = waitTimeout,
        _openSession = openSession,
        _openVerifiedSession = openVerifiedSession,
        _respondToAsk = respondToAsk,
        _prepareAskSession = prepareAskSession,
        _clock = clock ?? DateTime.now;

  static const Duration retryInterval = Duration(milliseconds: 250);

  final DeviceSuspendedRequest? Function(String sessionId, {String? deviceId}) _readPendingAsk;
  final NotificationAskRegistry? _askRegistry;
  final Duration _waitTimeout;
  final Future<bool> Function(NotificationPayload payload) _openSession;
  final Future<bool> Function(NotificationPayload payload)? _openVerifiedSession;
  final Future<bool> Function(
    DeviceSuspendedRequest request,
    NotificationActionIntent intent,
    NotificationPayload payload,
  ) _respondToAsk;
  final Future<void> Function(NotificationPayload payload)? _prepareAskSession;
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
      return await _open(payload, verified: false)
          ? NotificationActionOutcome.opened
          : NotificationActionOutcome.dropped;
    }

    if (!payload.kind.supportsApprovalActions) {
      _logger.info('dropped an approval action for a non-approval kind');
      return NotificationActionOutcome.dropped;
    }

    // A decision answers one named ask. Without that identity the tap may only
    // open the conversation, where the user answers with full context.
    final requestId = payload.requestId;
    if (requestId == null || requestId.isEmpty) {
      return await _open(payload, verified: false)
          ? NotificationActionOutcome.opened
          : NotificationActionOutcome.dropped;
    }

    final startedAt = arrivedAt ?? now;
    final deadline = _deadlineFor(payload, startedAt);
    PendingAskMatch? match = _findMatch(payload.sessionId, requestId, payload.deviceId);
    if (match == null && _isResolved(payload.sessionId, requestId, payload.deviceId)) {
      _logger.info('dropped a notification approval: the ask is no longer pending');
      return NotificationActionOutcome.stale;
    }
    if (match == null && _waitTimeout > Duration.zero) {
      final remaining = deadline.difference(_clock());
      if (remaining > Duration.zero) {
        final prepare = _prepareAskSession;
        if (prepare != null) {
          unawaited(_prepareAskSessionFor(prepare, payload));
        }
        final registry = _askRegistry;
        if (registry != null) {
          final waited = await _waitForAsk(
            registry,
            payload.sessionId,
            requestId,
            payload.deviceId,
            remaining,
          );
          if (waited.match != null) {
            match = waited.match;
          } else if (waited.resolved) {
            _logger.info('dropped a notification approval: the ask resolved while waiting');
            return NotificationActionOutcome.stale;
          }
        } else {
          await Future<void>.delayed(remaining);
        }
      }
    }

    if (match != null) {
      return _sendDecision(match, intent, payload, canRespond, deadline);
    }
    if (payload.isExpiredAt(_clock())) {
      _logger.info('dropped a notification approval: the ask expired while waiting');
      return NotificationActionOutcome.stale;
    }
    if (canRespond != null && !canRespond()) {
      _logger.info('dropped a notification approval: the interaction is no longer valid');
      return NotificationActionOutcome.dropped;
    }
    // Desktop and browser presses keep their zero-wait behaviour: no pending
    // ask is stale, never a fallback open. Only a timed mobile press opens its
    // verified conversation instead of losing the decision.
    if (_waitTimeout <= Duration.zero) {
      _logger.info('dropped a notification approval: the ask is no longer pending');
      return NotificationActionOutcome.stale;
    }
    return await _open(payload, verified: true)
        ? NotificationActionOutcome.opened
        : NotificationActionOutcome.dropped;
  }

  Future<NotificationActionOutcome> _sendDecision(
    PendingAskMatch initial,
    NotificationActionIntent intent,
    NotificationPayload payload,
    bool Function()? canRespond,
    DateTime deadline,
  ) async {
    final requestId = payload.requestId!;
    final allowWait = _waitTimeout > Duration.zero;
    var attempts = 0;
    while (true) {
      final now = _clock();
      if (payload.isExpiredAt(now)) {
        _logger.info('dropped a notification approval: the ask expired');
        return NotificationActionOutcome.stale;
      }
      if (canRespond != null && !canRespond()) {
        _logger.info('dropped a notification approval: the interaction is no longer valid');
        return NotificationActionOutcome.dropped;
      }
      if (attempts > 0 && allowWait && !now.isBefore(deadline)) break;

      final match = _askRegistry == null
          ? initial
          : _findMatch(payload.sessionId, requestId, payload.deviceId);
      if (match == null) {
        _logger.info('dropped a notification approval: the ask is no longer pending');
        return NotificationActionOutcome.stale;
      }
      attempts++;
      bool sent;
      try {
        sent = await _respondToAsk(match.request, intent, payload);
      } catch (error) {
        _logger.fine('notification approval was not sent: $error');
        sent = false;
      }
      if (sent) return NotificationActionOutcome.responded;
      if (!allowWait) return NotificationActionOutcome.dropped;
      final after = _clock();
      if (!after.isBefore(deadline)) break;
      final remaining = deadline.difference(after);
      await Future<void>.delayed(remaining < retryInterval ? remaining : retryInterval);
    }

    final now = _clock();
    if (payload.isExpiredAt(now)) {
      _logger.info('dropped a notification approval: the ask expired');
      return NotificationActionOutcome.stale;
    }
    if (canRespond != null && !canRespond()) {
      _logger.info('dropped a notification approval: the interaction is no longer valid');
      return NotificationActionOutcome.dropped;
    }
    if (_askRegistry != null && _findMatch(payload.sessionId, requestId, payload.deviceId) == null) {
      _logger.info('dropped a notification approval: the ask is no longer pending');
      return NotificationActionOutcome.stale;
    }
    return await _open(payload, verified: true)
        ? NotificationActionOutcome.opened
        : NotificationActionOutcome.dropped;
  }

  Future<void> _prepareAskSessionFor(
    Future<void> Function(NotificationPayload payload) prepare,
    NotificationPayload payload,
  ) async {
    try {
      await prepare(payload);
    } catch (error) {
      _logger.fine('could not read the ask session before deciding: $error');
    }
  }

  Future<bool> _open(NotificationPayload payload, {required bool verified}) async {
    final opener = verified ? _openVerifiedSession : _openSession;
    if (opener == null) return false;
    try {
      return await opener(payload);
    } catch (error) {
      _logger.warning('could not open the notification conversation: $error');
      return false;
    }
  }

  DateTime _deadlineFor(NotificationPayload payload, DateTime startedAt) {
    final deadline = startedAt.add(_waitTimeout);
    final expiresAt = payload.expiresAt;
    return expiresAt != null && expiresAt.isBefore(deadline) ? expiresAt : deadline;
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
