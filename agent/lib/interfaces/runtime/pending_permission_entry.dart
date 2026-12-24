import 'dart:async';

import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';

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

  /// The notification kind a durable request raised by [toolName] notified as.
  ///
  /// A restored request keeps only its tool name, so a withdrawal after a
  /// restart must name the same kind the live ask dispatched with.
  static NotificationKind notificationKindForToolName(String toolName) =>
      toolName == 'system_ask_user' || toolName == SecretToolNames.request
      ? NotificationKind.userQuestion
      : NotificationKind.permissionRequest;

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
