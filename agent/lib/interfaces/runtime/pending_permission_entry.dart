import 'dart:async';

import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';

class PendingPermissionEntry {
  PendingPermissionEntry({
    required this.completer,
    required this.sessionId,
    required this.requestId,
    required this.toolName,
    required this.payload,
    this.elicitationRequest,
  });

  final Completer<Map<String, dynamic>> completer;
  final String sessionId;
  final String requestId;
  final String toolName;
  final Map<String, dynamic> payload;
  final McpElicitationRequest? elicitationRequest;

  /// Set when the owning run or session ends the wait before a client answer.
  bool cancelledByOwner = false;

  bool get isSecretRequest => toolName == SecretToolNames.request;

  bool get isElicitationRequest =>
      toolName == McpElicitation.toolName || payload['elicitation'] is Map;

  bool get isUserQuestion =>
      !isSecretRequest &&
      !isElicitationRequest &&
      (toolName == 'system_ask_user' ||
          (payload['questions'] is List &&
              (payload['questions'] as List).isNotEmpty));

  /// Whether this card belongs to a tool call that already moved to the
  /// background. Stop leaves such a card pending; only the task's own control,
  /// the user's answer, or its deadline ends it.
  bool isOwnedByBackgroundTask(ToolBackgroundRegistry? registry) {
    final toolCallId = payload['tool_call_id']?.toString();
    if (toolCallId == null || toolCallId.isEmpty) return false;
    final task = registry?.taskForToolCall(sessionId, toolCallId);
    return task != null && task.isMoved;
  }
}
