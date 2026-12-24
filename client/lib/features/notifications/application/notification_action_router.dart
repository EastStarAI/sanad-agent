import 'package:logging/logging.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_action.dart';
import 'package:sanad_client/features/notifications/domain/models/notification_payload.dart';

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

/// What a bounded wait for an ask's authoritative state established.
enum PendingAskResolution {
  /// The authoritative state holds the named ask.
  matching,

  /// The authoritative state proves the named ask is no longer pending.
  provenResolved,

  /// No authoritative state arrived within the bound, or the device could not
  /// be asked (offline, unknown).
  unknown,

  /// The account or origin device the decision was bound to changed while
  /// waiting.
  dropped,
}

/// Waits, bounded, for the origin device's authoritative view of one ask.
typedef PendingAskWaiter = Future<PendingAskResolution> Function(
  String sessionId, {
  String? deviceId,
  String? requestId,
});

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
    PendingAskWaiter? awaitPendingAsk,
    required Future<void> Function(NotificationPayload payload) openSession,
    required Future<void> Function(
      DeviceSuspendedRequest request,
      NotificationActionIntent intent,
      NotificationPayload payload,
    ) respondToAsk,
    DateTime Function()? clock,
  })  : _readPendingAsk = readPendingAsk,
        _awaitPendingAsk = awaitPendingAsk,
        _openSession = openSession,
        _respondToAsk = respondToAsk,
        _clock = clock ?? DateTime.now;

  final DeviceSuspendedRequest? Function(String sessionId, {String? deviceId}) _readPendingAsk;
  final PendingAskWaiter? _awaitPendingAsk;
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
    String? actionId,
  ) async {
    if (payload.isExpiredAt(_clock())) {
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

    final pending = _readPendingAsk(payload.sessionId, deviceId: payload.deviceId);
    if (pending != null && pending.requestId == requestId) {
      return _answer(pending, intent, payload);
    }

    final waiter = _awaitPendingAsk;
    if (waiter == null) {
      _logger.info(
        pending == null
            ? 'dropped a notification approval: the ask is no longer pending'
            : 'dropped a notification approval: the pending ask is a different request',
      );
      return NotificationActionOutcome.stale;
    }

    // A cold start has not replayed the ask yet. Wait bounded for the origin
    // device's authoritative state before giving up on the user's decision.
    final resolution = await waiter(
      payload.sessionId,
      deviceId: payload.deviceId,
      requestId: requestId,
    );
    if (resolution == PendingAskResolution.dropped) {
      _logger.info('dropped a notification approval: its account or device changed while waiting');
      return NotificationActionOutcome.dropped;
    }
    // The checks that admitted the tap are repeated after the wait.
    if (payload.isExpiredAt(_clock())) {
      _logger.info('dropped a notification approval: the ask expired while waiting');
      return NotificationActionOutcome.stale;
    }
    final replayed = _readPendingAsk(payload.sessionId, deviceId: payload.deviceId);
    if (replayed != null && replayed.requestId == requestId) {
      return _answer(replayed, intent, payload);
    }
    if (resolution == PendingAskResolution.provenResolved) {
      _logger.info('dropped a notification approval: the ask is resolved');
      return NotificationActionOutcome.stale;
    }
    // Still unknown at the bound, or the device is offline: never drop the tap
    // silently and never answer another request - show the conversation.
    _logger.info('opened the conversation: the ask state is not authoritative yet');
    await _openSession(payload);
    return NotificationActionOutcome.opened;
  }

  Future<NotificationActionOutcome> _answer(
    DeviceSuspendedRequest request,
    NotificationActionIntent intent,
    NotificationPayload payload,
  ) async {
    // The payload carries the identity of the agent that raised the ask, so the
    // responder addresses that agent rather than guessing from the active one.
    await _respondToAsk(request, intent, payload);
    return NotificationActionOutcome.responded;
  }
}
