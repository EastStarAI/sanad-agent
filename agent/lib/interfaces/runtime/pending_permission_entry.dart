import 'dart:async';

import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';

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
}
