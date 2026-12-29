import 'package:sanad_client/features/conversations/data/transport/conversation_command_gateway.dart';
import 'package:sanad_client/features/conversations/data/transport/conversation_request_id.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';

/// The Agent's own background task source (Task 927): the session's list, one
/// finished page at a time, and the output of one task.
///
/// Only an Agent that advertises `background_tools_v1.task_source` is asked;
/// every answer is read defensively, so a missing or malformed reply resolves
/// to `null` and never throws into the panel.
class BackgroundTaskCommands {
  final ConversationCommandGateway _gateway;

  BackgroundTaskCommands({required ConversationCommandGateway gateway}) : _gateway = gateway;

  /// Page size the Agent defaults to and the panel asks for: the ten newest.
  static const int defaultPageLimit = 10;

  Future<AgentBackgroundTaskList?> readList({
    required String sessionId,
    int limit = defaultPageLimit,
    String? cursor,
  }) async {
    if (!_gateway.isConnected) return null;
    final requestId = generateConversationRequestId();
    final Map<String, dynamic>? result;
    try {
      result = await _gateway.request(
        command: 'get_background_tasks',
        payload: {
          'request_id': requestId,
          'session_id': sessionId,
          'limit': limit,
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        },
        requestId: requestId,
      );
    } catch (_) {
      return null;
    }
    if (result == null) return null;
    final payload = Map<String, dynamic>.from(result['payload'] as Map? ?? const <String, dynamic>{});
    return agentBackgroundTaskListFromJson(payload);
  }

  Future<AgentBackgroundTaskOutput?> readOutput({
    required String sessionId,
    required String taskId,
  }) async {
    if (!_gateway.isConnected) return null;
    final requestId = generateConversationRequestId();
    final Map<String, dynamic>? result;
    try {
      result = await _gateway.request(
        command: 'get_background_task_output',
        payload: {'request_id': requestId, 'session_id': sessionId, 'task_id': taskId},
        requestId: requestId,
      );
    } catch (_) {
      return null;
    }
    if (result == null) return null;
    final payload = Map<String, dynamic>.from(result['payload'] as Map? ?? const <String, dynamic>{});
    return agentBackgroundTaskOutputFromJson(payload);
  }
}
