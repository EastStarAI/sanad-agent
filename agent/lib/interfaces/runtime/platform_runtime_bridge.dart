import 'dart:async';

import 'package:logging/logging.dart';
import 'package:meta/meta.dart';
import 'package:sanad_agent/capabilities/secrets/secret_acquisition.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/interfaces/models/delivery/models.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/notification_ask.dart';
import 'package:sanad_agent/interfaces/notifications/notification_dispatcher.dart';
import 'package:sanad_agent/interfaces/notifications/notification_kind.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/platform_session_channel.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';

typedef PermissionRequestHandler =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> payload);
typedef PlatformToolExecutionHandler =
    Future<String> Function(Map<String, dynamic> payload);
typedef SessionResponseEmitter =
    Future<void> Function(GatewayResponse response);
typedef RuntimeResponseSink = void Function(GatewayResponse response);

class PendingPermissionEntry {
  final Completer<Map<String, dynamic>> completer;
  final String sessionId;
  final String requestId;
  final String toolName;
  final Map<String, dynamic> payload;

  const PendingPermissionEntry({
    required this.completer,
    required this.sessionId,
    required this.requestId,
    required this.toolName,
    required this.payload,
  });

  bool get isSecretRequest => toolName == SecretToolNames.request;

  bool get isUserQuestion =>
      !isSecretRequest &&
      (toolName == 'system_ask_user' ||
          (payload['questions'] is List &&
              (payload['questions'] as List).isNotEmpty));
}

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
       _backgroundTasks = backgroundTasks;

  final SecretAcquisition? _secretAcquisitionProvided;

  /// The daemon-wide owner of live background tool tasks.
  ///
  /// Optional so a bridge built without one (unit tests, an embedded runtime)
  /// still answers the two background commands as a no-op instead of failing.
  final ToolBackgroundRegistry? _backgroundTasks;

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
  RuntimeResponseSink? _responseSink;

  void attachResponseSink(RuntimeResponseSink sink) {
    _responseSink = sink;
  }

  void detachResponseSink() {
    _responseSink = null;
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
  }) async {
    final localHandler = _permissionHandlers[sessionId];
    if (localHandler != null && !_sessionChannels.containsKey(sessionId)) {
      return localHandler(payload);
    }

    final requestId =
        payload['request_id']?.toString() ?? _nextRequestId('permission');
    final completer = Completer<Map<String, dynamic>>();
    final pending = PendingPermissionEntry(
      completer: completer,
      sessionId: sessionId,
      requestId: requestId,
      toolName: payload['tool_name']?.toString() ?? '',
      payload: Map<String, dynamic>.from(payload),
    );
    _pendingPermissionRequests[requestId] = pending;

    final origin = _sessionOrigins[sessionId];
    final delivery = _deliveryForOrigin(origin, requestId: requestId);
    final eventId = NotificationAsk.eventIdFor(sessionId, requestId);
    await _emitRuntimeEvent(
      sessionId: sessionId,
      eventType: CanonicalEventTypes.toolPermissionRequest,
      payload: {...payload, 'request_id': requestId, 'session_id': sessionId},
      delivery: delivery,
      origin: origin,
      eventId: eventId,
    );
    _notifyAskCreated(pending: pending, eventId: eventId, origin: origin);

    try {
      final decision = await completer.future;
      // A cancelled card already published its own resolution.
      if (decision['cancelled'] != true) {
        await _emitPermissionResolution(
          sessionId: sessionId,
          requestId: requestId,
          outcome: 'resolved',
          delivery: delivery,
          origin: origin,
        );
      }
      return decision;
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

    await _sendProtocolEvent(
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
    switch (event.type) {
      case CanonicalEventTypes.toolBackgroundRequest:
        _handleToolBackgroundRequest(event);
        return true;
      case CanonicalEventTypes.toolCancelRequest:
        unawaited(_handleToolCancelRequest(event));
        return true;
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

  /// The session and call a background command names, or null when the
  /// payload is incomplete. A malformed request changes nothing.
  ({String sessionId, String toolCallId})? _backgroundTarget(
    CanonicalEvent event,
  ) {
    final sessionId =
        event.sessionId ?? event.payload['session_id']?.toString();
    final toolCallId = event.payload['tool_call_id']?.toString();
    if (sessionId == null ||
        sessionId.isEmpty ||
        toolCallId == null ||
        toolCallId.isEmpty) {
      return null;
    }
    return (sessionId: sessionId, toolCallId: toolCallId);
  }

  /// Moves one running call now; unknown or terminal ids change nothing.
  void _handleToolBackgroundRequest(CanonicalEvent event) {
    final target = _backgroundTarget(event);
    if (target == null) return;
    try {
      _backgroundTasks?.requestMove(target.sessionId, target.toolCallId);
    } catch (error) {
      _logger.warning(
        'Background move request failed: ${error.runtimeType}',
      );
    }
  }

  /// Cancels exactly one live call; unknown or terminal ids change nothing.
  Future<void> _handleToolCancelRequest(CanonicalEvent event) async {
    final target = _backgroundTarget(event);
    if (target == null) return;
    try {
      await _backgroundTasks?.cancelToolCall(
        target.sessionId,
        target.toolCallId,
      );
    } catch (error) {
      _logger.warning(
        'Background cancel request failed: ${error.runtimeType}',
      );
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

    final sink = _responseSink;
    final emitter =
        _sessionResponseEmitters[sessionId] ??
        (sink == null
            ? null
            : (GatewayResponse response) async => sink(response));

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
      await _emitRuntimeEvent(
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

  Future<void> _emitRuntimeEvent({
    required String sessionId,
    required String eventType,
    required Map<String, dynamic> payload,
    required DeliveryPolicy delivery,
    required OriginContext? origin,
    String? eventId,
  }) async {
    final resolvedEventId = eventId ?? EventId.generate();
    final response = GatewayResponse(
      sessionId: sessionId,
      platformId: origin?.platformId,
      eventId: resolvedEventId,
      origin: origin,
      delivery: delivery,
      message: Message(
        role: MessageRole.assistant,
        metadata: {
          'canonical_event_type': eventType,
          'canonical_payload': payload,
        },
      ),
    );
    final sink = _responseSink;
    if (sink != null) {
      sink(response);
      return;
    }
    final emitter = _sessionResponseEmitters[sessionId];
    if (emitter != null) {
      await emitter(response);
      return;
    }

    await _sendProtocolEvent(
      sessionId: sessionId,
      eventType: eventType,
      payload: {
        ...payload,
        'event_id': resolvedEventId,
        'delivery': delivery.toJson(),
      },
    );
  }

  Future<void> _sendProtocolEvent({
    required String sessionId,
    required String eventType,
    required Map<String, dynamic> payload,
  }) async {
    final channel = _sessionChannels[sessionId];
    if (channel == null) {
      throw StateError(
        'No local platform client is attached to session $sessionId.',
      );
    }

    await channel.sendProtocolEvent(eventType, {
      ...payload,
      if (_sessionDeviceIds[sessionId] != null)
        'device_id': _sessionDeviceIds[sessionId],
      'session_id': sessionId,
    });
  }

  String _nextRequestId(String prefix) {
    return '$prefix-${DateTime.now().microsecondsSinceEpoch}';
  }
}
