part of 'local_gateway_cli_client.dart';

/// Process-wide version-skew memory for bounded status probes.
///
/// An old daemon either answers `get_session_status` with an unknown/unsupported
/// command error or ignores it on a live socket until the bounded probe timeout.
/// Once observed, later status reads in this process go straight to history
/// instead of paying the unsupported round trip on every CLI invocation.
bool _sessionStatusUnsupportedForProcess = false;

const Set<String> _sessionStatusUnsupportedCodes = <String>{
  'unknown_command',
  'unsupported_command',
  'unsupported',
  'unhandled_command',
  'command_not_found',
  'command_not_supported',
  'method_not_found',
  'not_implemented',
  'not_supported',
};

/// Session query family extracted from [LocalGatewayCliClient].
///
/// Keeping the session reads in one owner lets the main client stay inside its
/// size ratchet while the bounded status query owns its compatibility fallback.
mixin LocalGatewaySessionQueries {
  Duration get requestTimeout;

  Future<Map<String, dynamic>> query({
    required String command,
    Map<String, dynamic>? payload,
    Duration? timeout,
  });

  /// Queries all registered sessions from the gateway.
  Future<List<Map<String, dynamic>>> getSessions({Duration? timeout}) async {
    final result = await query(
      command: 'get_sessions',
      payload: const {},
      timeout: timeout,
    );
    final sessions = result['sessions'] ?? result['payload']?['sessions'];
    if (sessions is List) {
      return sessions
          .whereType<Map>()
          .map((s) => Map<String, dynamic>.from(s))
          .toList();
    }
    return const [];
  }

  /// Queries message history for a specific session.
  ///
  /// A typed `error` envelope is thrown as [CliClientException] carrying the
  /// gateway's own code: an unreadable session projection is never returned as
  /// if it were session state.
  Future<Map<String, dynamic>> getSessionHistory({
    required String sessionId,
    Duration? timeout,
  }) async {
    final result = await query(
      command: 'get_session_history',
      payload: {'session_id': sessionId},
      timeout: timeout,
    );
    LocalGatewayCliClient._throwIfError(result);
    return result;
  }

  /// Queries the bounded whole-session status projection.
  ///
  /// On a current daemon this sends only `get_session_status`. On an older
  /// daemon that rejects the command as unsupported or leaves a live socket
  /// without a response until the bounded probe timeout, the query falls back
  /// to `get_session_history` once for the rest of the process. Real transport
  /// failures (connection loss, send errors, disconnected sockets) are never
  /// masked by a fallback read.
  Future<Map<String, dynamic>> getSessionStatus({
    required String sessionId,
    Duration? timeout,
  }) async {
    if (!_sessionStatusUnsupportedForProcess) {
      try {
        final result = await query(
          command: 'get_session_status',
          payload: {'session_id': sessionId},
          timeout: timeout ?? _boundedStatusTimeout(),
        );
        LocalGatewayCliClient._throwIfError(result);
        _throwIfStatusPayloadError(result);
        final event = result['event'];
        if (event is String &&
            event.isNotEmpty &&
            event != 'session_status' &&
            event != 'session_status_result') {
          throw const CliClientException(
            'Gateway answered get_session_status with an unsupported event.',
            code: 'unsupported_command',
          );
        }
        return result;
      } on CliClientException catch (error) {
        if (_isSessionStatusFallbackFailure(error)) {
          _sessionStatusUnsupportedForProcess = true;
        } else {
          rethrow;
        }
      }
    }
    return getSessionHistory(sessionId: sessionId, timeout: timeout);
  }

  Duration _boundedStatusTimeout() {
    const cap = Duration(seconds: 5);
    return requestTimeout > cap ? cap : requestTimeout;
  }

  static void _throwIfStatusPayloadError(Map<String, dynamic> result) {
    final payload = result['payload'];
    if (payload is! Map) return;
    final error = payload['error'];
    if (error is! Map) return;
    final code = error['code']?.toString();
    if (code == null || code.isEmpty) return;
    final message =
        error['message']?.toString() ?? 'Gateway request failed with error.';
    throw CliClientException(message, code: code);
  }

  static bool _isSessionStatusFallbackFailure(CliClientException error) {
    return error.code == 'query_timeout' ||
        _sessionStatusUnsupportedCodes.contains(error.code);
  }
}
