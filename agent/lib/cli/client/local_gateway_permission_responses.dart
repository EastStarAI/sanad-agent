part of 'local_gateway_cli_client.dart';

/// Permission, clarification, and MCP elicitation responses for
/// [LocalGatewayCliClient].
///
/// Keeping the response family in one owner lets the main client stay inside
/// its size ratchet while the elicitation decision fields travel with the
/// payloads that carry them.
mixin LocalGatewayPermissionResponses {
  Future<Map<String, dynamic>> query({
    required String command,
    Map<String, dynamic>? payload,
    Duration? timeout,
  });

  Future<void> sendCommand({
    required String command,
    required Map<String, dynamic> payload,
    String? requestId,
  });

  /// Responds to an interactive tool permission or clarification request.
  Future<void> respondPermission({
    required String requestId,
    required bool allowed,
    String scope = 'once',
    String? decision,
    String? answer,
    String? comment,
    String? elicitationAction,
    Map<String, dynamic>? elicitationContent,
    String? sessionId,
  }) async {
    final payload = <String, dynamic>{
      'request_id': requestId,
      'allowed': allowed,
      'scope': scope,
      'decision': ?decision,
      'answer': ?answer,
      'comment': ?comment,
      ...elicitationDecisionFields(elicitationAction, elicitationContent),
      'session_id': ?sessionId,
    };

    await sendCommand(
      command: 'tool_permission_response',
      payload: payload,
      requestId: requestId,
    );
  }

  /// Submits an answer to a clarification question (`system_ask_user`) and awaits gateway confirmation.
  Future<Map<String, dynamic>> respondAnswer({
    required String sessionId,
    required String requestId,
    required String answer,
    Duration? timeout,
  }) async {
    final payload = <String, dynamic>{
      'session_id': sessionId,
      'request_id': requestId,
      'answer': answer,
      'allowed': true,
      'decision': 'allow',
    };

    final result = await query(
      command: 'tool_permission_response',
      payload: payload,
      timeout: timeout,
    );
    LocalGatewayCliClient._throwIfError(result);
    return result;
  }

  /// Submits a tool permission decision and awaits gateway confirmation.
  Future<Map<String, dynamic>> respondToolPermission({
    required String sessionId,
    required String requestId,
    required bool allowed,
    String scope = 'once',
    String? decision,
    String? comment,
    String? elicitationAction,
    Map<String, dynamic>? elicitationContent,
    Duration? timeout,
  }) async {
    final payload = <String, dynamic>{
      'session_id': sessionId,
      'request_id': requestId,
      'allowed': allowed,
      'scope': scope,
      'decision': decision ?? (allowed ? 'allow' : 'deny'),
      'comment': ?comment,
      ...elicitationDecisionFields(elicitationAction, elicitationContent),
    };

    final result = await query(
      command: 'tool_permission_response',
      payload: payload,
      timeout: timeout,
    );
    LocalGatewayCliClient._throwIfError(result);
    return result;
  }
}
