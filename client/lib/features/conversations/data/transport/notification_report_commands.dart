import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/notifications/application/notification_policy_constants.dart';

/// The additive notification policy reports a Client sends to its Agent.
///
/// Reports are fire-and-forget routing facts: no response is awaited, a
/// disconnected transport sends nothing, and no report is queued for replay.
class NotificationReportCommands {
  const NotificationReportCommands({required ConversationCommandGateway gateway}) : _gateway = gateway;

  final ConversationCommandGateway _gateway;

  /// Reports that this Client is the device on which the user last used Sanad.
  /// An [announceOnly] reconnect report carries the capability without
  /// claiming that the connection itself was use.
  void reportDeviceUsed({bool announceOnly = false}) {
    if (!_gateway.isConnected) return;
    _gateway.sendCommand(
      command: NotificationReportCommandsWire.deviceUsed,
      payload: <String, dynamic>{
        if (announceOnly) 'announce_only': true,
      },
    );
  }

  /// Answers a silent Agent visibility question about one item right now.
  void reportVisibilityAnswer({
    required String queryId,
    required String sessionId,
    String? requestId,
    required String kind,
    String? eventId,
    required bool seen,
  }) {
    if (!_gateway.isConnected) return;
    _gateway.sendCommand(
      command: NotificationReportCommandsWire.visibilityAnswer,
      payload: <String, dynamic>{
        'query_id': queryId,
        'session_id': sessionId,
        'request_id': requestId ?? '',
        'kind': kind,
        'event_id': eventId ?? '',
        'seen': seen,
      },
    );
  }

  /// Reports one notification item becoming seen or no longer seen.
  void reportItemSeen({
    required String sessionId,
    required String requestId,
    required String kind,
    required String eventId,
    required bool seen,
  }) {
    if (!_gateway.isConnected) return;
    _gateway.sendCommand(
      command: NotificationReportCommandsWire.itemSeen,
      payload: <String, dynamic>{
        'session_id': sessionId,
        'request_id': requestId,
        'kind': kind,
        'event_id': eventId,
        'seen': seen,
      },
    );
  }
}
