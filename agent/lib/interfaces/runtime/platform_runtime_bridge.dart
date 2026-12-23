import 'dart:async';

import 'package:logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_session_channel.dart';
import 'package:sanad_agent/interfaces/runtime/runtime_event_channel.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';

import 'pending_permission_entry.dart';
import 'tool_background_command_dispatcher.dart';

export 'pending_permission_entry.dart';

typedef PermissionRequestHandler =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> payload);
typedef PlatformToolExecutionHandler =
    Future<String> Function(Map<String, dynamic> payload);
typedef SessionResponseEmitter =
    Future<void> Function(GatewayResponse response);
typedef RuntimeResponseSink = void Function(GatewayResponse response);

class PermissionDecisionOutcome {
  final bool isSuccess;
  final String outcome;
  final String? errorCode;
  final String? errorMessage;

  const PermissionDecisionOutcome.success({this.outcome = 'resolved'})
    : isSuccess = true,
      errorCode = null,
      errorMessage = null;

  const PermissionDecisionOutcome.failure({
    required this.outcome,
    required this.errorCode,
    required this.errorMessage,
  }) : isSuccess = false;
}

class ResolvedPermissionRecord {
  final String sessionId;
  final Map<String, dynamic> decision;
  final DateTime resolvedAt;

  ResolvedPermissionRecord({
    required this.sessionId,
    required this.decision,
    DateTime? resolvedAt,
  }) : resolvedAt = resolvedAt ?? DateTime.now();
}

class PlatformRuntimeBridge {
  PlatformRuntimeBridge({
    SecretAcquisition? secretAcquisition,
    NotificationDispatcher? notifications,
    ToolBackgroundRegistry? backgroundTasks,
  }) : _secretAcquisitionProvided = secretAcquisition,
       _notifications = notifications,
       _backgroundDispatcher = ToolBackgroundCommandDispatcher(backgroundTasks);

  final SecretAcquisition? _secretAcquisitionProvided;

  /// Dispatches the two background tool commands into the daemon-wide
  /// registry.
  ///
  /// Built from an optional registry so a bridge without one (unit tests, an
  /// embedded runtime) still answers them as a no-op instead of failing.
  final ToolBackgroundCommandDispatcher _backgroundDispatcher;

  /// The Agent's notification owner.
  ///
  /// Optional so a host that runs the bridge without notifications (unit
  /// tests, an embedded runtime) keeps working: an absent dispatcher means the
  /// bridge decides nothing about notifying, exactly as before plan 174.
  final NotificationDispatcher? _notifications;
  late final SecretAcquisition _secretAcquisition =
      _secretAcquisitionProvided ?? SecretAcquisition();

  static final Logger _logger = Logger('PlatformRuntimeBridge');
  static const int _resolvedPermissionRetention = 256;
  final Map<String, PlatformSessionChannel> _sessionChannels = {};
  final Map<String, String> _sessionDeviceIds = {};
  final Map<String, PermissionRequestHandler> _permissionHandlers = {};
  final Map<String, PlatformToolExecutionHandler> _platformToolHandlers = {};
  final Map<String, SessionResponseEmitter> _sessionResponseEmitters = {};
  /// Channel that registered a session's response emitter, for the transports
  /// whose emitter closure writes to that socket. Released with the channel so
  /// a closed socket is never pinned by its own last command closure.
  final Map<String, PlatformSessionChannel> _emitterChannels = {};
  final Map<String, PendingPermissionEntry> _pendingPermissionRequests = {};
  final Map<String, ResolvedPermissionRecord> _resolvedPermissionRequests = {};
  final Map<String, Completer<Map<String, dynamic>>> _pendingToolCalls = {};
  final Map<String, OriginContext> _sessionOrigins = {};
  late final RuntimeEventChannel _events = RuntimeEventChannel(
    sessionEmitters: _sessionResponseEmitters,
    sessionChannels: _sessionChannels,
    sessionDeviceIds: _sessionDeviceIds,
  );

  void attachResponseSink(RuntimeResponseSink sink) {
    _events.responseSink = sink;
  }

  void detachResponseSink() {
    _events.responseSink = null;
  }

  void registerSessionOrigin(String sessionId, OriginContext origin) {
    _sessionOrigins[sessionId] = origin;
  }

  void registerSessionHandlers(
    String sessionId, {
    PermissionRequestHandler? permissionHandler,
    PlatformToolExecutionHandler? platformToolHandler,
    SessionResponseEmitter? responseEmitter,
    bool channelScopedEmitter = false,
  }) {
    if (permissionHandler != null) {
      _permissionHandlers[sessionId] = permissionHandler;
    }
    if (platformToolHandler != null) {
      _platformToolHandlers[sessionId] = platformToolHandler;
    }
    if (responseEmitter != null) {
      _sessionResponseEmitters[sessionId] = responseEmitter;
      final channel = channelScopedEmitter ? _sessionChannels[sessionId] : null;
      if (channel != null) {
        _emitterChannels[sessionId] = channel;
      } else {
        _emitterChannels.remove(sessionId);
      }
    }
  }

  void unregisterSession(String sessionId) {
    _sessionChannels.remove(sessionId);
    _sessionDeviceIds.remove(sessionId);
    _permissionHandlers.remove(sessionId);
    _platformToolHandlers.remove(sessionId);
    _sessionResponseEmitters.remove(sessionId);
    _emitterChannels.remove(sessionId);
    _sessionOrigins.remove(sessionId);
  }

  void registerSessionClient(
    String sessionId,
    PlatformSessionChannel channel, {
    String? deviceId,
  }) {
    _sessionChannels[sessionId] = channel;
    if (deviceId != null && deviceId.isNotEmpty) {
      _sessionDeviceIds[sessionId] = deviceId;
    }
  }

  void unregisterChannel(PlatformSessionChannel channel) {
    final sessionIds = _sessionChannels.entries
        .where((entry) => entry.value == channel)
        .map((entry) => entry.key)
        .toList(growable: false);
    for (final sessionId in sessionIds) {
      _sessionChannels.remove(sessionId);
      _sessionDeviceIds.remove(sessionId);
      // Only the emitter that this very channel registered is released, so a
      // session a reconnecting socket or an in-process CLI still owns keeps its
      // emitter.
      if (_emitterChannels[sessionId] == channel) {
        _emitterChannels.remove(sessionId);
        _sessionResponseEmitters.remove(sessionId);
      }
    }
  }

  /// Whether the session still has a response emitter.
  ///
  /// A local transport registers an emitter closure that writes to its socket;
  /// it must be released with that socket so a disconnected Client is never
  /// pinned by its own last command.
  @visibleForTesting
  bool hasSessionResponseEmitter(String sessionId) =>
      _sessionResponseEmitters.containsKey(sessionId);

  /// Asks the attached client to decide one permission, question or secret
  /// request. It waits until the user answers, closes the card or the call is
  /// cancelled; no built-in timeout ends a card.
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) => _requestPermission(
    sessionId: sessionId,
    payload: payload,
    timeout: timeout,
    requireElicitation: false,
    enforceTimeout: false,
  );

  /// Presents one server-initiated MCP elicitation to the client that owns
  /// [sessionId]. When a [timeout] is supplied it is enforced here and emits
  /// a resolution so a timed-out card is cleared; the caller declines the
  /// server request. With no timeout the request waits like ordinary approvals.
  Future<Map<String, dynamic>> requestElicitationPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration? timeout,
  }) => _requestPermission(
    sessionId: sessionId,
    payload: payload,
    timeout: timeout,
    requireElicitation: true,
    enforceTimeout: true,
  );

  /// The live pending permission or elicitation payload for [sessionId], if
  /// a waiter is still blocked in this process. Shaped like a durable
  /// checkpoint payload so history and session list can project live waits.
  Map<String, dynamic>? pendingPermissionRequestForSession(String sessionId) {
    for (final pending in _pendingPermissionRequests.values) {
      if (pending.sessionId == sessionId && !pending.cancelledByOwner) {
        return {
          ...pending.payload,
          'request_id': pending.requestId,
          'session_id': pending.sessionId,
        };
      }
    }
    return null;
  }

  /// All live pending permission, elicitation, secret, or clarification
  /// request ids for [sessionId], in registration order.
  List<String> pendingPermissionRequestIdsForSession(String sessionId) => [
    for (final pending in _pendingPermissionRequests.values)
      if (pending.sessionId == sessionId && !pending.cancelledByOwner)
        pending.requestId,
  ];

  /// Session ids with any live pending permission, elicitation, secret, or
  /// clarification wait in this process.
  Set<String> get pendingPermissionSessionIds => {
    for (final pending in _pendingPermissionRequests.values)
      if (!pending.cancelledByOwner) pending.sessionId,
  };

  /// Ends a cancelled MCP call's live elicitation card for [sessionId].
  Future<void> cancelPendingElicitationPermissions({
    required String sessionId,
  }) => _cancelPendingPermissions(sessionId: sessionId, elicitationsOnly: true);

  /// Ends the stopped turn's live waits for [sessionId]; a background card stays.
  Future<void> cancelPendingPermissionRequests({
    required String sessionId,
  }) async => _cancelPendingPermissions(
    sessionId: sessionId,
    elicitationsOnly: false,
  );

  Future<void> _cancelPendingPermissions({
    required String sessionId,
    required bool elicitationsOnly,
  }) async {
    final matches = _pendingPermissionRequests.values
        .where(
          (pending) =>
              pending.sessionId == sessionId &&
              !pending.cancelledByOwner &&
              !pending.isOwnedByBackgroundTask(_backgroundDispatcher.registry) &&
              (!elicitationsOnly || pending.isElicitationRequest),
        )
        .toList(growable: false);
    if (matches.isEmpty) return;
    for (final pending in matches) {
      if (!identical(_pendingPermissionRequests[pending.requestId], pending)) {
        continue;
      }
      _pendingPermissionRequests.remove(pending.requestId);
      if (pending.completer.isCompleted) continue;
      pending.cancelledByOwner = true;
      final decision = _cancelledDecisionFor(pending);
      _rememberPermissionResolution(
        pending.requestId,
        decision,
        sessionId: pending.sessionId,
      );
      pending.completer.complete(decision);
    }
    _logger.info(
      'Cancelled ${matches.length} pending interactive wait(s) for session '
      '$sessionId',
    );
  }

  Map<String, dynamic> _cancelledDecisionFor(PendingPermissionEntry pending) {
    if (pending.isElicitationRequest) {
      return {'elicitation_action': 'decline'};
    }
    if (pending.isSecretRequest) {
      return {'allowed': false, SecretAcquisition.outcomeKey: 'skipped'};
    }
    if (pending.isUserQuestion) {
      return {'answer': '', 'cancelled': true};
    }
    return {
      'allowed': false,
      'decision': 'deny',
      'scope': 'once',
      'cancelled': true,
    };
  }

  Future<Map<String, dynamic>> _requestPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    required Duration? timeout,
    required bool requireElicitation,
    required bool enforceTimeout,
  }) async {
    final elicitationRequest = requireElicitation
        ? McpElicitationRequest.fromPayload(payload)
        : null;
    if (requireElicitation && elicitationRequest == null) {
      throw StateError('Invalid MCP elicitation request payload.');
    }

    final localHandler = _permissionHandlers[sessionId];
    if (localHandler != null && !_sessionChannels.containsKey(sessionId)) {
      return localHandler(payload);
    }

    final requestId =
        payload['request_id']?.toString() ??
        _nextRequestId(requireElicitation ? 'elicitation' : 'permission');
    final completer = Completer<Map<String, dynamic>>();
    final pending = PendingPermissionEntry(
      completer: completer,
      sessionId: sessionId,
      requestId: requestId,
      toolName: payload['tool_name']?.toString() ?? '',
      payload: Map<String, dynamic>.from(payload),
      elicitationRequest: elicitationRequest,
    );
    _pendingPermissionRequests[requestId] = pending;

    final origin = _sessionOrigins[sessionId];
    final delivery = _deliveryForOrigin(origin, requestId: requestId);
    final clock = Stopwatch()..start();
    final eventId = NotificationAsk.eventIdFor(sessionId, requestId);
    await _events.emit(
      sessionId: sessionId,
      eventType: CanonicalEventTypes.toolPermissionRequest,
      payload: {...payload, 'request_id': requestId, 'session_id': sessionId},
      delivery: delivery,
      origin: origin,
      eventId: eventId,
    );
    _notifyAskCreated(pending: pending, eventId: eventId, origin: origin);

    try {
      final future = completer.future;
      final remaining = timeout == null ? null : timeout - clock.elapsed;
      final decision = enforceTimeout && remaining != null
          ? await future.timeout(
              remaining.isNegative ? Duration.zero : remaining,
            )
          : await future;
      // A card cancelled through cancelPermissionRequest already published
      // its own resolution; an owner-cancelled card publishes here.
      if (pending.cancelledByOwner) {
        await _emitPermissionResolution(
          sessionId: sessionId,
          requestId: requestId,
          outcome: 'cancelled',
          delivery: delivery,
          origin: origin,
        );
      } else if (decision['cancelled'] != true) {
        await _emitPermissionResolution(
          sessionId: sessionId,
          requestId: requestId,
          outcome: 'resolved',
          delivery: delivery,
          origin: origin,
        );
      }
      return decision;
    } on TimeoutException {
      _pendingPermissionRequests.remove(requestId);
      await _emitPermissionResolution(
        sessionId: sessionId,
        requestId: requestId,
        outcome: 'timed_out',
        delivery: delivery,
        origin: origin,
      );
      rethrow;
    } finally {
      _pendingPermissionRequests.remove(requestId);
    }
  }

  /// Ends one pending interactive request without an answer.
  ///
  /// The card is resolved as [outcome] and the waiting tool receives a
  /// cancellation decision, so a stopped call or an elapsed `timeout_ms` never
  /// leaves a card open forever. Returns false for an unknown request or one
  /// that belongs to another session.
  bool cancelPermissionRequest({
    required String requestId,
    String? sessionId,
    String outcome = 'cancelled',
  }) {
    final pending = _pendingPermissionRequests[requestId];
    if (pending == null) return false;
    if (sessionId != null &&
        sessionId.isNotEmpty &&
        pending.sessionId != sessionId) {
      return false;
    }
    _pendingPermissionRequests.remove(requestId);
    final origin = _sessionOrigins[pending.sessionId];
    unawaited(
      _emitPermissionResolution(
        sessionId: pending.sessionId,
        requestId: requestId,
        outcome: outcome,
        delivery: _deliveryForOrigin(origin, requestId: requestId),
        origin: origin,
      ),
    );
    pending.completer.complete({
      'cancelled': true,
      'allowed': false,
      'outcome': outcome,
    });
    return true;
  }

  Future<String> executePlatformTool({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final localHandler = _platformToolHandlers[sessionId];
    if (localHandler != null && !_sessionChannels.containsKey(sessionId)) {
      return localHandler(payload);
    }

    final requestId =
        payload['request_id']?.toString() ?? _nextRequestId('platform-tool');
    final completer = Completer<Map<String, dynamic>>();
    _pendingToolCalls[requestId] = completer;

    // Phase 27: platform tools target a single qualified hardware id with no
    // fallback to family broadcast.
    final targetHardwareId = payload['target_hardware_id']?.toString();
    final toolDelivery = targetHardwareId == null
        ? const DeliveryPolicy.platformFamily(PlatformFamily.sanadClient)
        : DeliveryPolicy.hardware(targetHardwareId: targetHardwareId);

    await _events.sendProtocolEvent(
      sessionId: sessionId,
      eventType: CanonicalEventTypes.platformToolCall,
      payload: {
        ...payload,
        'request_id': requestId,
        'session_id': sessionId,
        'event_id': EventId.generate(),
        'delivery': toolDelivery.toJson(),
      },
    );

    try {
      final response = await completer.future.timeout(timeout);
      final isError = response['is_error'] == true;
      final output = response['output']?.toString() ?? '';
      if (isError) {
        throw Exception(
          output.isEmpty ? 'Platform tool execution failed.' : output,
        );
      }
      return output;
    } finally {
      _pendingToolCalls.remove(requestId);
    }
  }

  bool handleProtocolEvent(CanonicalEvent event) {
    if (_backgroundDispatcher.handle(event)) return true;
    switch (event.type) {
      case CanonicalEventTypes.toolPermissionResponse:
        unawaited(handlePermissionResponse(event));
        return true;
      case CanonicalEventTypes.platformToolResult:
        final requestId = event.payload['request_id']?.toString();
        if (requestId == null) {
          return true;
        }
        _pendingToolCalls.remove(requestId)?.complete(event.payload);
        return true;
      default:
        return false;
    }
  }

  PermissionDecisionOutcome? _validateToolDecision(
    Map<String, dynamic> payload,
  ) {
    if (payload.containsKey('answer')) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'wrong_kind',
        errorCode: 'INVALID_INTERVENTION_KIND',
        errorMessage:
            'Cannot submit an answer to an ordinary tool permission request.',
      );
    }

    final hasAllowed = payload.containsKey('allowed');
    final hasDecision = payload.containsKey('decision');

    if (!hasAllowed && !hasDecision) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'wrong_kind',
        errorCode: 'INVALID_DECISION',
        errorMessage:
            'Request is a tool permission and requires an allow or deny decision.',
      );
    }

    bool? allowed;
    if (hasAllowed) {
      final rawAllowed = payload['allowed'];
      if (rawAllowed is! bool) {
        return const PermissionDecisionOutcome.failure(
          outcome: 'invalid_decision',
          errorCode: 'MALFORMED_DECISION',
          errorMessage: 'The "allowed" field must be a boolean.',
        );
      }
      allowed = rawAllowed;
    }

    String? decision;
    if (hasDecision) {
      final rawDecision = payload['decision']?.toString().toLowerCase().trim();
      if (rawDecision != 'allow' && rawDecision != 'deny') {
        return const PermissionDecisionOutcome.failure(
          outcome: 'invalid_decision',
          errorCode: 'MALFORMED_DECISION',
          errorMessage:
              'The "decision" field must be either "allow" or "deny".',
        );
      }
      decision = rawDecision;
    }

    if (allowed != null && decision != null) {
      final decisionAllowed = decision == 'allow';
      if (allowed != decisionAllowed) {
        return PermissionDecisionOutcome.failure(
          outcome: 'invalid_decision',
          errorCode: 'CONTRADICTORY_DECISION',
          errorMessage:
              'Contradictory decision: "allowed" is $allowed but "decision" is "$decision".',
        );
      }
    }

    return null;
  }

  PermissionDecisionOutcome? _validateClarificationDecision(
    Map<String, dynamic> payload,
  ) {
    if (!payload.containsKey('answer')) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'wrong_kind',
        errorCode: 'INVALID_ANSWER',
        errorMessage:
            'Request is a clarification question and requires a non-empty answer.',
      );
    }
    final rawAnswer = payload['answer'];
    if (rawAnswer == null) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'wrong_kind',
        errorCode: 'INVALID_ANSWER',
        errorMessage:
            'Request is a clarification question and requires a non-empty answer.',
      );
    }
    final answer = rawAnswer.toString().trim();
    if (answer.isEmpty) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'wrong_kind',
        errorCode: 'INVALID_ANSWER',
        errorMessage:
            'Request is a clarification question and requires a non-empty answer.',
      );
    }
    return null;
  }

  PermissionDecisionOutcome? _validateSecretDecision(
    Map<String, dynamic> permissionPayload,
    Map<String, dynamic> decision,
  ) {
    final failure = SecretAcquisition.validate(permissionPayload, decision);
    if (failure == null) return null;
    // Typed code only: the message never quotes a submitted value.
    _logger.warning('Secret response rejected: code=${failure.code}');
    return PermissionDecisionOutcome.failure(
      outcome: failure.code == 'PERMISSION_DENIED'
          ? 'permission_denied'
          : 'invalid_decision',
      errorCode: failure.code,
      errorMessage: failure.message,
    );
  }

  /// Resolves a live secret request: the values are written to the vault and
  /// the waiting tool receives only names and an outcome.
  Future<PermissionDecisionOutcome> _resolvePendingSecret(
    PendingPermissionEntry pending,
    Map<String, dynamic> payload,
  ) async {
    final failure = _validateSecretDecision(pending.payload, payload);
    if (failure != null) return failure;
    _pendingPermissionRequests.remove(pending.requestId);
    final prepared = _secretAcquisition.prepare({
      ...payload,
      'session_id': pending.sessionId,
    });
    // Claim the request id before the vault write so a duplicate response
    // during the write is already resolved rather than resumed again.
    _rememberPermissionResolution(
      pending.requestId,
      prepared.decision,
      sessionId: pending.sessionId,
    );
    await prepared.commit();
    _rememberPermissionResolution(
      pending.requestId,
      prepared.decision,
      sessionId: pending.sessionId,
    );
    pending.completer.complete(prepared.decision);
    return const PermissionDecisionOutcome.success();
  }

  /// Processes an incoming permission or clarification decision with strict
  /// identity and kind validation. Stale, duplicate, cross-session, or wrong-kind
  /// responses fail closed without consuming the pending request.
  Future<PermissionDecisionOutcome> handlePermissionResponse(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id']?.toString();
    if (requestId == null || requestId.isEmpty) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'invalid_request',
        errorCode: 'MISSING_REQUEST_ID',
        errorMessage: 'request_id is required.',
      );
    }
    final sessionId =
        event.sessionId ?? event.payload['session_id']?.toString();
    if (sessionId == null || sessionId.isEmpty) {
      return const PermissionDecisionOutcome.failure(
        outcome: 'invalid_request',
        errorCode: 'MISSING_SESSION_ID',
        errorMessage: 'session_id is required.',
      );
    }

    final pending = _pendingPermissionRequests[requestId];
    if (pending != null) {
      // 1. Cross-session validation
      if (pending.sessionId != sessionId) {
        _logger.warning(
          'Cross-session permission response rejected: request $requestId belongs to '
          '${pending.sessionId}, got $sessionId',
        );
        return PermissionDecisionOutcome.failure(
          outcome: 'cross_session_mismatch',
          errorCode: 'CROSS_SESSION_MISMATCH',
          errorMessage:
              'Request $requestId belongs to session ${pending.sessionId}, not $sessionId.',
        );
      }

      // 2. Kind and consistency validation
      if (pending.isElicitationRequest) {
        final request = pending.elicitationRequest;
        if (request == null) {
          return const PermissionDecisionOutcome.failure(
            outcome: 'invalid_request',
            errorCode: 'INVALID_ELICITATION_REQUEST',
            errorMessage: 'The elicitation request could not be validated.',
          );
        }
        final decision = McpElicitationDecision.validate(
          request,
          event.payload,
        );
        if (decision.failure != null) {
          _logger.warning(
            'Validation failed for request $requestId: '
            '${decision.failure!.code}',
          );
          return PermissionDecisionOutcome.failure(
            outcome: 'invalid_decision',
            errorCode: decision.failure!.code,
            errorMessage: decision.failure!.message,
          );
        }
        _pendingPermissionRequests.remove(requestId);
        _rememberPermissionResolution(
          requestId,
          {'elicitation_action': decision.action},
          sessionId: sessionId,
        );
        pending.completer.complete({
          'elicitation_action': decision.action,
          if (decision.content != null) 'elicitation_content': decision.content,
        });
        return const PermissionDecisionOutcome.success();
      }
      if (pending.isSecretRequest) {
        return _resolvePendingSecret(pending, event.payload);
      }
      final kindFailure = pending.isUserQuestion
          ? _validateClarificationDecision(event.payload)
          : _validateToolDecision(event.payload);
      if (kindFailure != null) {
        _logger.warning(
          'Validation failed for request $requestId: ${kindFailure.errorMessage}',
        );
        return kindFailure;
      }

      // Validation passed: consume the pending request and complete it
      _pendingPermissionRequests.remove(requestId);
      _rememberPermissionResolution(
        requestId,
        event.payload,
        sessionId: sessionId,
      );
      pending.completer.complete(event.payload);
      return const PermissionDecisionOutcome.success();
    }

    // 3. Stale / Already-resolved check (with cross-session preservation)
    final resolved = _resolvedPermissionRequests[requestId];
    if (resolved != null) {
      if (resolved.sessionId != sessionId) {
        _logger.warning(
          'Cross-session resolved permission response rejected: request $requestId was resolved for '
          '${resolved.sessionId}, got $sessionId',
        );
        return PermissionDecisionOutcome.failure(
          outcome: 'cross_session_mismatch',
          errorCode: 'CROSS_SESSION_MISMATCH',
          errorMessage:
              'Request $requestId belongs to session ${resolved.sessionId}, not $sessionId.',
        );
      }

      final origin = _sessionOrigins[sessionId];
      unawaited(
        _emitPermissionResolution(
          sessionId: sessionId,
          requestId: requestId,
          outcome: 'already_resolved',
          delivery: _deliveryForOrigin(origin, requestId: requestId),
          origin: origin,
        ),
      );
      return PermissionDecisionOutcome.failure(
        outcome: 'already_resolved',
        errorCode: 'ALREADY_RESOLVED',
        errorMessage: 'Request $requestId has already been resolved.',
      );
    }

    // 4. Suspended checkpoint in SuspendedResumeService
    final resumeService = getIt.isRegistered<SuspendedResumeService>()
        ? getIt<SuspendedResumeService>()
        : null;
    final checkpointStore = getIt.isRegistered<SuspendedCheckpointStore>()
        ? getIt<SuspendedCheckpointStore>()
        : null;

    // A secret response never travels on with its values: only the
    // value-free prepared decision may be claimed, persisted or retained.
    PreparedSecretDecision? prepared;
    if (checkpointStore != null) {
      final checkpoint = await checkpointStore.getByRequestId(requestId);
      if (checkpoint == null) {
        return PermissionDecisionOutcome.failure(
          outcome: 'not_found',
          errorCode: 'REQUEST_NOT_FOUND',
          errorMessage: 'No pending request found with id $requestId.',
        );
      }

      if (checkpoint.sessionId != sessionId) {
        _logger.warning(
          'Cross-session suspended permission response rejected: request $requestId belongs to '
          '${checkpoint.sessionId}, got $sessionId',
        );
        return PermissionDecisionOutcome.failure(
          outcome: 'cross_session_mismatch',
          errorCode: 'CROSS_SESSION_MISMATCH',
          errorMessage:
              'Request $requestId belongs to session ${checkpoint.sessionId}, not $sessionId.',
        );
      }

      if (checkpoint.status != 'awaiting_permission') {
        return PermissionDecisionOutcome.failure(
          outcome: 'already_resolved',
          errorCode: 'ALREADY_RESOLVED',
          errorMessage:
              'Request $requestId is in status ${checkpoint.status} and cannot be resolved.',
        );
      }

      if (checkpoint.toolName == SecretToolNames.request) {
        final failure = _validateSecretDecision(
          checkpoint.permissionPayload,
          event.payload,
        );
        if (failure != null) return failure;
        prepared = _secretAcquisition.prepare({
          ...event.payload,
          'session_id': sessionId,
        });
      } else {
        final isAskUser = checkpoint.toolName == 'system_ask_user';
        final kindFailure = isAskUser
            ? _validateClarificationDecision(event.payload)
            : _validateToolDecision(event.payload);
        if (kindFailure != null) {
          return kindFailure;
        }
      }
    }

    final emitter = _events.emitterFor(sessionId);

    if (resumeService != null && emitter != null) {
      final claimCompleter = Completer<PermissionDecisionOutcome>();
      unawaited(
        _resumePersistedPermission(
          resumeService: resumeService,
          emitter: emitter,
          sessionId: sessionId,
          requestId: requestId,
          decision: prepared?.decision ?? event.payload,
          beforeClaimAnnounced: prepared?.commit,
          onClaimSuccess: () {
            if (!claimCompleter.isCompleted) {
              claimCompleter.complete(
                const PermissionDecisionOutcome.success(),
              );
            }
          },
          onClaimFailure: (outcome) {
            if (!claimCompleter.isCompleted) {
              claimCompleter.complete(outcome);
            }
          },
        ),
      );
      return await claimCompleter.future;
    }

    return PermissionDecisionOutcome.failure(
      outcome: 'not_found',
      errorCode: 'REQUEST_NOT_FOUND',
      errorMessage: 'No pending request found with id $requestId.',
    );
  }

  Future<void> _resumePersistedPermission({
    required SuspendedResumeService resumeService,
    required SessionResponseEmitter emitter,
    required String sessionId,
    required String requestId,
    required Map<String, dynamic> decision,
    Future<void> Function()? beforeClaimAnnounced,
    required void Function() onClaimSuccess,
    required void Function(PermissionDecisionOutcome outcome) onClaimFailure,
  }) async {
    final origin = _sessionOrigins[sessionId];
    final delivery = _deliveryForOrigin(origin, requestId: requestId);
    try {
      final resumed = await resumeService.resumeFromDecision(
        requestId: requestId,
        decision: decision,
        emitResponse: emitter,
        onClaimed: () async {
          await beforeClaimAnnounced?.call();
          _rememberPermissionResolution(
            requestId,
            decision,
            sessionId: sessionId,
          );
          onClaimSuccess();
          await _emitPermissionResolution(
            sessionId: sessionId,
            requestId: requestId,
            outcome: 'resolved',
            delivery: delivery,
            origin: origin,
          );
        },
      );
      if (!resumed) {
        onClaimFailure(
          const PermissionDecisionOutcome.failure(
            outcome: 'already_resolved',
            errorCode: 'ALREADY_RESOLVED',
            errorMessage:
                'Request was already resolved or could not be claimed.',
          ),
        );
        await _emitPermissionResolution(
          sessionId: sessionId,
          requestId: requestId,
          outcome: 'already_resolved',
          delivery: delivery,
          origin: origin,
        );
      }
    } catch (e) {
      onClaimFailure(
        PermissionDecisionOutcome.failure(
          outcome: 'error',
          errorCode: 'RESUME_FAILED',
          errorMessage: 'Failed to resume decision for request $requestId: $e',
        ),
      );
    }
  }

  DeliveryPolicy _deliveryForOrigin(
    OriginContext? origin, {
    required String requestId,
  }) {
    if (origin == null || origin.platformFamily == PlatformFamily.sanadClient) {
      return const DeliveryPolicy.platformFamily(PlatformFamily.sanadClient);
    }
    return DeliveryPolicy.origin(requestId: requestId, routeId: origin.routeId);
  }

  Future<void> _emitPermissionResolution({
    required String sessionId,
    required String requestId,
    required String outcome,
    required DeliveryPolicy delivery,
    required OriginContext? origin,
  }) async {
    try {
      await _events.emit(
        sessionId: sessionId,
        eventType: CanonicalEventTypes.toolPermissionResolved,
        payload: {
          'session_id': sessionId,
          'request_id': requestId,
          'outcome': outcome,
        },
        delivery: delivery,
        origin: origin,
      );
    } finally {
      // Resolution is the only event that ends an ask for good, so the
      // notification is withdrawn here and nowhere else. A late or concurrent
      // response resolves to `already_resolved`; the dispatcher has already
      // retired the ask, so it withdraws nothing twice. Withdrawal must not
      // depend on the resolution event reaching its transport: a failed emit
      // must never leave the escalation timer armed after an answer.
      _notifications?.onAskResolved(
        sessionId: sessionId,
        requestId: requestId,
        reason: outcome == 'already_resolved'
            ? NotificationWithdrawReason.alreadyResolved
            : NotificationWithdrawReason.resolved,
      );
    }
  }

  /// Hands one live suspension to the notification owner.
  ///
  /// The ask is reduced to the excerpt a notification may carry; the full
  /// suspension payload never leaves this method.
  void _notifyAskCreated({
    required PendingPermissionEntry pending,
    required String eventId,
    required OriginContext? origin,
  }) {
    final notifications = _notifications;
    if (notifications == null) return;
    final isUserInput = pending.isUserQuestion || pending.isSecretRequest;
    notifications.onAskCreated(
      ask: NotificationAsk.fromSuspension(
        sessionId: pending.sessionId,
        requestId: pending.requestId,
        eventId: eventId,
        kind: isUserInput
            ? NotificationKind.userQuestion
            : NotificationKind.permissionRequest,
        payload: pending.payload,
      ),
      origin: origin,
    );
  }

  void _rememberPermissionResolution(
    String requestId,
    Map<String, dynamic> decision, {
    required String sessionId,
  }) {
    _resolvedPermissionRequests[requestId] = ResolvedPermissionRecord(
      sessionId: sessionId,
      decision: Map.unmodifiable(decision),
    );
    while (_resolvedPermissionRequests.length > _resolvedPermissionRetention) {
      _resolvedPermissionRequests.remove(
        _resolvedPermissionRequests.keys.first,
      );
    }
  }

  String _nextRequestId(String prefix) {
    return '$prefix-${DateTime.now().microsecondsSinceEpoch}';
  }
}
