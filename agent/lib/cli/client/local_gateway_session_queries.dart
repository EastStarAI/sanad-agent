part of 'local_gateway_cli_client.dart';

/// Shared upper bound for one CLI session probe, leaving supervisor overhead
/// below its 20s probe timeout.
const Duration _maxSessionProbeBudget = Duration(seconds: 19);

/// Cap on a silent status detection wait inside the shared probe budget.
const Duration _statusDetectionCap = Duration(seconds: 5);

/// Minimum positive status window while the outer probe budget is live.
///
/// Slow startup can consume the history allowance before status detection
/// starts; a current daemon must still get a chance to answer status instead
/// of being forced onto history solely because startup was slow.
const Duration _minStatusDetectionWindow = Duration(milliseconds: 250);

/// Process-entry clock for the CLI probe budget.
///
/// `bin/sanad_agent.dart` marks entry before bootstrapping; tests can inject a
/// synthetic elapsed startup duration.
abstract final class SessionProbeClock {
  static final Stopwatch _processStopwatch = Stopwatch();
  static bool _started = false;
  static Duration? _debugElapsed;

  static void markProcessEntry() {
    if (_started || _debugElapsed != null) return;
    _started = true;
    _processStopwatch.start();
  }

  static Duration get elapsed =>
      _debugElapsed ?? (_started ? _processStopwatch.elapsed : Duration.zero);

  static void debugSetElapsedForTesting(Duration? elapsed) {
    _debugElapsed = elapsed;
  }
}

/// Marks the process entry clock from the CLI executable entry point.
void markSessionProbeProcessEntry() => SessionProbeClock.markProcessEntry();

/// Process-wide version-skew memory for bounded status probes.
///
/// An old daemon either answers `get_session_status` with an unknown/unsupported
/// command error or ignores it on a live socket until the bounded probe timeout.
/// Once observed, later status reads in this process go straight to history
/// instead of paying the unsupported round trip on every CLI invocation.
bool _sessionStatusUnsupportedForProcess = false;

/// Gateway error codes that mean the daemon does not implement a command.
///
/// Shared by the bounded status probe and the CLI provider-usage command so a
/// version-skew outcome is recognized identically on both surfaces.
const Set<String> gatewayUnsupportedCommandCodes = <String>{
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

/// Response headroom the CLI keeps above the daemon's bounded usage deadline.
///
/// The daemon ends a usage attempt at [providerUsageCliDeadline]; the gateway
/// request must wait long enough for that attempt plus projection and transport
/// latency, so a successful result is never cut off as a client timeout.
const Duration providerUsageGatewayHeadroom = Duration(seconds: 2);

/// Minimum time the CLI waits for one usage-enriched gateway request.
Duration get providerUsageGatewayMinimumWait =>
    providerUsageCliDeadline + providerUsageGatewayHeadroom;

/// One page of sessions exactly as the daemon reported it.
///
/// [nextCursor] is null on the terminal page, and [hasMore] is the daemon's own
/// page flag rather than a guess derived from the item count.
class SessionListPage {
  final List<Map<String, dynamic>> sessions;
  final String? nextCursor;
  final bool hasMore;

  const SessionListPage({
    required this.sessions,
    this.nextCursor,
    this.hasMore = false,
  });
}

/// Session query family extracted from [LocalGatewayCliClient].
///
/// Keeping the session reads in one owner lets the main client stay inside its
/// size ratchet while the bounded status query owns its compatibility fallback.
mixin LocalGatewaySessionQueries {
  final Stopwatch _sessionProbeStopwatch = Stopwatch()..start();

  Duration get requestTimeout;

  Duration get _probeConnectTimeout =>
      (this as LocalGatewayCliClient).connectTimeout;

  Future<Map<String, dynamic>> query({
    required String command,
    Map<String, dynamic>? payload,
    Duration? timeout,
  });

  /// Runs one `session.compact` and settles an early admission on its terminal.
  ///
  /// A new Agent answers an accepted compaction with the additive
  /// `phase: admitted` marker before the summary work ends, so the reply alone
  /// is not the outcome. This subscribes first, matches the
  /// `context_compaction.*` terminal of the same session and compaction id
  /// (retaining one that arrives before the acknowledgement), keeps one
  /// deadline for the whole call, and never resends. A reply without the
  /// marker is final legacy output, even when it carries a compaction id.
  ///
  /// An expired deadline raises [CliClientException] with code
  /// `query_timeout`, the same unconfirmed notice the callers already render.
  Future<Map<String, dynamic>> compactSessionAndSettle({
    required String sessionId,
    Duration? timeout,
  }) async {
    final client = this as LocalGatewayCliClient;
    final bound = timeout ?? ModelAwareCompactionPolicy.defaultPassTimeout;
    final deadline = DateTime.now().add(bound);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      return left.isNegative ? Duration.zero : left;
    }

    final terminals = <String, Map<String, dynamic>>{};
    final settled = Completer<Map<String, dynamic>>();
    String? admittedId;
    final subscription = client.eventStream.listen((event) {
      final terminal = _compactTerminalFor(event, sessionId);
      if (terminal == null) return;
      final id = terminal['compaction_id'] as String;
      if (id == admittedId) {
        if (!settled.isCompleted) settled.complete(terminal);
      } else {
        // The terminal can precede the acknowledgement: retain it by id.
        terminals[id] = terminal;
      }
    });
    try {
      final reply = await client.compactSession(
        sessionId: sessionId,
        timeout: bound,
        resendOnTimeout: false,
      );
      if (reply['phase'] != 'admitted') return reply;
      admittedId = reply['compaction_id']?.toString();
      if (admittedId == null) return reply;
      final terminal =
          terminals[admittedId] ??
          await settled.future.timeout(
            remaining(),
            onTimeout: () => throw CliClientException(
              'Compaction $admittedId was admitted but its outcome did not '
              'arrive within ${bound.inSeconds}s; it may still be running.',
              code: 'query_timeout',
            ),
          );
      return {...reply, ...terminal};
    } finally {
      await subscription.cancel();
    }
  }

  /// The lifecycle terminal of one manual compaction, or null for any other
  /// event.
  ///
  /// Only a terminal frame of [sessionId] with a compaction id qualifies. The
  /// caller matches that id, so a promoted request id or another session's
  /// compaction can never settle this command.
  Map<String, dynamic>? _compactTerminalFor(CliEvent event, String sessionId) {
    if (event.type != 'context_compaction.completed' &&
        event.type != 'context_compaction.failed') {
      return null;
    }
    final raw = event.raw['payload'];
    final payload = raw is Map
        ? Map<String, dynamic>.from(raw)
        : const <String, dynamic>{};
    final id = payload['compaction_id']?.toString();
    if (id == null ||
        id.isEmpty ||
        payload['session_id']?.toString() != sessionId) {
      return null;
    }
    // A cancelled operation is a failed frame with the additive operation
    // status (Plan 619 B4): a distinct outcome, never success.
    final status =
        payload['operation_status']?.toString() ??
        payload['status']?.toString() ??
        'failed';
    return {
      'compaction_id': id,
      'outcome': switch (status) {
        'completed' => 'completed',
        'cancelled' => 'cancelled',
        _ => 'failed',
      },
      if (payload['failure_reason'] != null)
        'failure_reason': payload['failure_reason'],
    };
  }

  /// Queries all registered sessions from the gateway.
  ///
  /// Keeps the historical unpaged listing: no `limit`/`cursor` is sent, so the
  /// daemon applies its own default page, and only the session items are
  /// returned. Callers that need the page fields use [getSessionsPage].
  Future<List<Map<String, dynamic>>> getSessions({Duration? timeout}) async {
    return (await getSessionsPage(timeout: timeout)).sessions;
  }

  /// Queries one page of registered sessions with the daemon's page fields.
  ///
  /// [limit] and [cursor] are forwarded verbatim to the daemon's
  /// `get_sessions` query (the daemon owns validation and clamping), and the
  /// response's `sessions`, `next_cursor`, and `has_more` are returned as the
  /// page. Omitting both keeps the request identical to [getSessions].
  Future<SessionListPage> getSessionsPage({
    int? limit,
    String? cursor,
    Duration? timeout,
  }) async {
    final pageCursor = cursor != null && cursor.isNotEmpty ? cursor : null;
    final result = await query(
      command: 'get_sessions',
      payload: {'limit': ?limit, 'cursor': ?pageCursor},
      timeout: timeout,
    );
    if (pageCursor != null) {
      // An explicit cursor is user input: a rejected or expired cursor must
      // exit non-zero instead of masquerading as the terminal page. The
      // default unpaged listing keeps its historical empty-page behaviour.
      LocalGatewayCliClient._throwIfError(result);
    }
    final rawPayload = result['payload'];
    final payload = rawPayload is Map
        ? Map<String, dynamic>.from(rawPayload)
        : result;
    final sessions = payload['sessions'];
    final nextCursor = payload['next_cursor'];
    return SessionListPage(
      sessions: sessions is List
          ? sessions
                .whereType<Map>()
                .map((s) => Map<String, dynamic>.from(s))
                .toList()
          : const [],
      nextCursor: nextCursor is String && nextCursor.isNotEmpty
          ? nextCursor
          : null,
      hasMore: payload['has_more'] == true,
    );
  }

  /// Queries message history for a specific session.
  ///
  /// A typed `error` envelope is thrown as [CliClientException] carrying the
  /// gateway's own code: an unreadable session projection is never returned as
  /// if it were session state. An explicitly usage-enriched history request
  /// always waits above the daemon's usage deadline with response headroom.
  Future<Map<String, dynamic>> getSessionHistory({
    required String sessionId,
    Duration? timeout,
    bool includeUsage = false,
    bool includePersistedContext = false,
  }) async {
    final result = await query(
      command: 'get_session_history',
      payload: {
        'session_id': sessionId,
        if (includeUsage) 'include_usage': true,
        if (includePersistedContext) 'include_persisted_context': true,
      },
      timeout: _effectiveSessionQueryTimeout(timeout, includeUsage: includeUsage),
    );
    LocalGatewayCliClient._throwIfError(result);
    return result;
  }

  /// Reads the daemon's allowlisted CLI provider-usage projection.
  ///
  /// `provider.usage.read` is the dedicated CLI usage surface (Task 662 O6);
  /// the daemon performs the bounded live read, cache fallback, and allowlist.
  /// The CLI waits above that deadline with response headroom, and the gateway
  /// response is returned as the projection map verbatim.
  Future<Map<String, dynamic>> readProviderUsage({
    required String instanceId,
    Duration? timeout,
  }) async {
    final result = await query(
      command: 'provider.usage.read',
      payload: {'provider_instance_id': instanceId},
      timeout: timeout ?? providerUsageGatewayMinimumWait,
    );
    LocalGatewayCliClient._throwIfError(result);
    final payload = result['payload'];
    if (payload is Map) {
      final projection = Map<String, dynamic>.from(payload);
      // `request_id` is transport correlation, never part of the allowlisted
      // usage projection shared with `session show`.
      projection.remove('request_id');
      return projection;
    }
    return result;
  }

  /// Queries the bounded whole-session status projection.
  ///
  /// On a current daemon this sends only `get_session_status`. On an older
  /// daemon that rejects the command as unsupported or leaves a live socket
  /// without a response until the bounded probe timeout, the query falls back
  /// to `get_session_history` once for the rest of the process. Real transport
  /// failures (connection loss, send errors, disconnected sockets) are never
  /// masked by a fallback read. A live outer budget always gives an unknown
  /// daemon a positive status window; a spent budget returns a timeout instead
  /// of forcing history.
  Future<Map<String, dynamic>> getSessionStatus({
    required String sessionId,
    Duration? timeout,
    bool includeUsage = false,
    bool includePersistedContext = false,
  }) async {
    if (timeout != null) {
      return _getSessionStatusWithTimeout(
        sessionId,
        timeout,
        includeUsage: includeUsage,
        includePersistedContext: includePersistedContext,
      );
    }
    final usageEnriched = includeUsage;
    if (!_sessionStatusUnsupportedForProcess) {
      final statusTimeout = _statusDetectionTimeout(
        usageEnriched: usageEnriched,
      );
      if (statusTimeout <= Duration.zero) {
        throw const CliClientException(
          'Gateway session probe timed out before a status request could start.',
          code: 'query_timeout',
        );
      }
      try {
        return await _querySessionStatus(
          sessionId: sessionId,
          timeout: statusTimeout,
          includeUsage: includeUsage,
          includePersistedContext: includePersistedContext,
        );
      } on CliClientException catch (error) {
        if (_isSessionStatusFallbackFailure(error)) {
          _sessionStatusUnsupportedForProcess = true;
        } else {
          rethrow;
        }
      }
    }
    final historyTimeout = _historyFallbackTimeout(
      usageEnriched: usageEnriched,
    );
    if (historyTimeout == null) {
      throw const CliClientException(
        'Gateway session probe timed out before history fallback could start.',
        code: 'query_timeout',
      );
    }
    return getSessionHistory(
      sessionId: sessionId,
      timeout: historyTimeout,
      includeUsage: includeUsage,
      includePersistedContext: includePersistedContext,
    );
  }

  Duration? _effectiveSessionQueryTimeout(
    Duration? timeout, {
    required bool includeUsage,
  }) {
    if (timeout != null || !includeUsage) return timeout;
    return requestTimeout < providerUsageGatewayMinimumWait
        ? providerUsageGatewayMinimumWait
        : requestTimeout;
  }

  Future<Map<String, dynamic>> _getSessionStatusWithTimeout(
    String sessionId,
    Duration timeout, {
    bool includeUsage = false,
    bool includePersistedContext = false,
  }) async {
    if (!_sessionStatusUnsupportedForProcess) {
      try {
        return await _querySessionStatus(
          sessionId: sessionId,
          timeout: timeout,
          includeUsage: includeUsage,
          includePersistedContext: includePersistedContext,
        );
      } on CliClientException catch (error) {
        if (_isSessionStatusFallbackFailure(error)) {
          _sessionStatusUnsupportedForProcess = true;
        } else {
          rethrow;
        }
      }
    }
    return getSessionHistory(
      sessionId: sessionId,
      timeout: timeout,
      includeUsage: includeUsage,
      includePersistedContext: includePersistedContext,
    );
  }

  Future<Map<String, dynamic>> _querySessionStatus({
    required String sessionId,
    required Duration timeout,
    bool includeUsage = false,
    bool includePersistedContext = false,
  }) async {
    final result = await query(
      command: 'get_session_status',
      payload: {
        'session_id': sessionId,
        if (includeUsage) 'include_usage': true,
        if (includePersistedContext) 'include_persisted_context': true,
      },
      timeout: timeout,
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
  }

  Duration get _probeElapsed {
    final processElapsed = SessionProbeClock.elapsed;
    final clientElapsed = _sessionProbeStopwatch.elapsed;
    return processElapsed > clientElapsed ? processElapsed : clientElapsed;
  }

  Duration get _probeBudget {
    final combined = _probeConnectTimeout + requestTimeout;
    return combined < _maxSessionProbeBudget
        ? combined
        : _maxSessionProbeBudget;
  }

  /// Probe budget for one status probe.
  ///
  /// A usage-enriched probe must cover the daemon's bounded live usage read on
  /// both the status request and a possible history fallback, so it never
  /// drops below two usage waits (one per attempt).
  Duration _probeBudgetFor({required bool usageEnriched}) {
    final base = _probeBudget;
    if (!usageEnriched) return base;
    final minimum = providerUsageGatewayMinimumWait * 2;
    return base < minimum ? minimum : base;
  }

  /// Status detection may consume only what remains after reserving the legacy
  /// history allowance inside the shared probe budget. When startup consumed
  /// that allowance but the outer budget is still live, keep a small positive
  /// status window so a current daemon can still answer status.
  ///
  /// A usage-enriched probe keeps at least the usage deadline plus response
  /// headroom on both the status attempt and the history fallback, so a daemon
  /// that spends its bounded usage deadline is never cut off early.
  Duration _statusDetectionTimeout({required bool usageEnriched}) {
    final budget = _probeBudgetFor(usageEnriched: usageEnriched);
    final remaining = budget - _probeElapsed;
    if (remaining <= Duration.zero) return Duration.zero;
    if (usageEnriched) {
      final minimum = providerUsageGatewayMinimumWait;
      if (remaining < minimum) return Duration.zero;
      final reserve = requestTimeout < minimum ? minimum : requestTimeout;
      var allowance = remaining - reserve;
      if (allowance < minimum) allowance = minimum;
      final cap = _statusDetectionCap < minimum
          ? minimum
          : _statusDetectionCap;
      final timeout = allowance < cap ? allowance : cap;
      return timeout > remaining ? remaining : timeout;
    }
    final detectionAllowance = remaining - requestTimeout;
    if (detectionAllowance > Duration.zero) {
      return detectionAllowance < _statusDetectionCap
          ? detectionAllowance
          : _statusDetectionCap;
    }
    return remaining < _minStatusDetectionWindow
        ? remaining
        : _minStatusDetectionWindow;
  }

  /// Legacy history read keeps its request allowance when the budget still
  /// covers it, otherwise it gets the remaining probe budget. Returns null when
  /// the outer budget is already spent; the caller returns a timeout instead of
  /// forcing history.
  ///
  /// An enriched fallback is only started when the remaining budget still
  /// covers the usage deadline with the same response headroom.
  Duration? _historyFallbackTimeout({required bool usageEnriched}) {
    final budget = _probeBudgetFor(usageEnriched: usageEnriched);
    final remaining = budget - _probeElapsed;
    if (remaining <= Duration.zero) return null;
    final timeout = remaining < requestTimeout ? remaining : requestTimeout;
    if (usageEnriched && timeout < providerUsageGatewayMinimumWait) {
      return null;
    }
    return timeout;
  }

  /// Reads the daemon's authoritative runtime projection for [sessionId].
  Future<_CliSessionRuntimeState> _readSessionRuntimeState(
    String sessionId,
  ) async {
    final history = await getSessionHistory(
      sessionId: sessionId,
      timeout: requestTimeout,
    );
    LocalGatewayCliClient._throwIfError(history);
    final payload = history['payload'] is Map
        ? Map<String, dynamic>.from(history['payload'] as Map)
        : history;
    final inFlight = payload['in_flight'] is Map
        ? Map<String, dynamic>.from(payload['in_flight'] as Map)
        : null;
    return _CliSessionRuntimeState(
      isIdle: inFlight == null && payload['pending_permission_request'] == null,
    );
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
        gatewayUnsupportedCommandCodes.contains(error.code);
  }
}

/// The daemon's authoritative runtime projection for one session.
class _CliSessionRuntimeState {
  const _CliSessionRuntimeState({required this.isIdle});

  /// True when the session has no in-flight execution and no pending
  /// intervention request.
  final bool isIdle;
}
