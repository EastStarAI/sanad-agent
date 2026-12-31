import 'dart:async';
import 'package:logging/logging.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'sanad_protocol_bridge.dart';
import 'delivery_presence_controller.dart';
import 'handlers/read_aloud_command_handler.dart';
import 'handlers/read_aloud_voice_command_handler.dart';
import 'protocol/authenticated_command_origin.dart';
import 'protocol/canonical_events.dart';
import '../../notifications/notification_policy_constants.dart';

/// A mixin that provides shared behavior for Sanad Gateway platforms
/// (both local daemon server and cloud gateway).
mixin SanadGatewayBehavior {
  /// Read-only probe commands that poll durable state without mutating the
  /// session. Their command/response logs stay at FINE so anonymous local
  /// status probes do not fill the daemon log with INFO lifecycle noise.
  static const Set<String> readOnlyProbeCommands = <String>{
    CanonicalEventTypes.getSessionStatus,
    CanonicalEventTypes.getSessionHistory,
    CanonicalEventTypes.sessionStreamState,
    CanonicalEventTypes.getSessions,
    CanonicalEventTypes.getBackgroundTasks,
    CanonicalEventTypes.getBackgroundTaskOutput,
  };

  static bool isReadOnlyProbeCommand(String commandName) =>
      readOnlyProbeCommands.contains(commandName);

  /// The two background tool requests the runtime bridge owns: a move and a
  /// per-call cancel. They are routed before the general protocol bridge, so
  /// [CanonicalCommandTranslator] does not admit them.
  static const Set<String> backgroundToolCommands = <String>{
    CanonicalEventTypes.toolBackgroundRequest,
    CanonicalEventTypes.toolCancelRequest,
  };

  /// The daemon's one read-aloud entry, shared by both transports.
  ReadAloudCommandHandler? get readAloud =>
      getIt.isRegistered<ReadAloudCommandHandler>()
      ? getIt<ReadAloudCommandHandler>()
      : null;

  /// The daemon's read-aloud voice list, choice, sample and package entry.
  ReadAloudVoiceCommandHandler? get readAloudVoice =>
      getIt.isRegistered<ReadAloudVoiceCommandHandler>()
      ? getIt<ReadAloudVoiceCommandHandler>()
      : null;

  Logger get logger;
  SanadProtocolBridge get protocolBridge;

  /// The transport name used in logs (e.g. 'ws' or 'socket').
  String get transportName;

  /// Authority of commands received on this transport. Fails closed: only an
  /// authenticated client transport overrides this with [CommandAuthority.owner].
  CommandAuthority get ingressAuthority => CommandAuthority.unverified;

  /// Overwrites the reserved authority field of an inbound payload.
  Map<String, dynamic> stampAuthority(Map<String, dynamic> payload) =>
      CommandAuthority.stampIngress(payload, ingressAuthority);

  /// Common logic to process an incoming protocol event.
  Future<void> handleIncomingProtocolEvent({
    required CanonicalEvent event,
    required PlatformRuntimeBridge runtimeBridge,
    required Future<void> Function(Map<String, dynamic>) onResponse,
    Map<String, dynamic>? envelope,
    AuthenticatedCommandOrigin? authenticatedOrigin,
  }) async {
    event = CanonicalEvent(
      type: event.type,
      payload: stampAuthority(event.payload),
      sessionId: event.sessionId,
      runId: event.runId,
      eventId: event.eventId,
      delivery: event.delivery,
    );
    final origin =
        authenticatedOrigin ??
        (envelope != null
            ? AuthenticatedCommandOrigin.fromEnvelope(envelope)
            : null);
    final tag = origin?.displayTag ?? transportName;
    logger.info('⬇️ [$tag] Received protocol_event: ${event.type}');
    if (envelope != null) {
      logFinePayload('⬇️ [$tag] Protocol event payload:', envelope);
    }
    if (runtimeBridge.handleProtocolEvent(event)) {
      return;
    }
    await protocolBridge.handleProtocolEvent(event, onResponse);
  }

  /// Common logic to process an incoming command.
  /// Returns `true` if the command was handled internally by the protocol bridge.
  ///
  /// [localClient] is the socket of a local Client; without it the sender is
  /// the hosted Client named by the envelope's Gateway-authored origin.
  Future<bool> handleIncomingCommand({
    required Map<String, dynamic> envelope,
    required PlatformRuntimeBridge runtimeBridge,
    required Future<void> Function(Map<String, dynamic>) onResponse,
    AuthenticatedCommandOrigin? authenticatedOrigin,
    Object? localClient,
  }) async {
    final commandName = envelope['command']?.toString() ?? 'unknown';
    final origin =
        authenticatedOrigin ??
        AuthenticatedCommandOrigin.fromEnvelope(envelope);
    final tag = origin.displayTag;
    final readOnlyProbe = SanadGatewayBehavior.isReadOnlyProbeCommand(
      commandName,
    );
    if (readOnlyProbe) {
      logger.fine('⬇️ [$tag] Received execute_command: $commandName');
    } else {
      logger.info('⬇️ [$tag] Received execute_command: $commandName');
    }
    logFinePayload('⬇️ [$tag] Command payload:', envelope);

    final rawPayload = envelope['payload'];
    // Stamp in place: transports translate the same envelope into a turn
    // after this returns, so the turn inherits the daemon-derived authority.
    final payload = stampAuthority(
      rawPayload is Map
          ? Map<String, dynamic>.from(rawPayload)
          : <String, dynamic>{},
    );
    envelope['payload'] = payload;
    if (commandName == CanonicalEventTypes.getSessionHistory &&
        payload['conversation_opened'] == true) {
      // The legacy marker's peer identity is routing evidence only: keep the
      // authenticated origin and discard any client-supplied value so a
      // policy-capable peer is recognized by the daemon, not by itself.
      payload.remove('client_instance_id');
      final clientInstanceId = origin.clientInstanceId;
      if (clientInstanceId != null &&
          isValidClientInstanceId(clientInstanceId)) {
        payload['client_instance_id'] = clientInstanceId.toLowerCase();
      }
    }
    if (NotificationReport.isReportCommand(commandName)) {
      // The authenticated origin is the only trusted source of the reporting
      // instance; a client-supplied id is discarded before the dispatcher sees
      // the report. Unknown peers receive no error: the command is fire-and-
      // forget and an older Agent simply never advertises or accepts it.
      final reportPayload = Map<String, dynamic>.from(payload)
        ..remove('client_instance_id');
      final clientInstanceId = origin.clientInstanceId;
      if (clientInstanceId != null &&
          isValidClientInstanceId(clientInstanceId)) {
        reportPayload['client_instance_id'] =
            clientInstanceId.toLowerCase();
      }
      return runtimeBridge.handleProtocolEvent(
        CanonicalEvent(
          type: commandName,
          sessionId: reportPayload['session_id'] as String?,
          payload: reportPayload,
        ),
      );
    }
    if (commandName == CanonicalEventTypes.toolPermissionResponse) {
      final result = await runtimeBridge.handlePermissionResponse(
        CanonicalEvent(
          type: commandName,
          sessionId: payload['session_id']?.toString(),
          payload: payload,
        ),
      );
      final rpcRequestId = envelope['request_id']?.toString();
      if (rpcRequestId != null && rpcRequestId.isNotEmpty) {
        if (result.isSuccess) {
          await onResponse({
            'type': 'event',
            'event': CanonicalEventTypes.toolPermissionResolved,
            'request_id': rpcRequestId,
            'payload': {
              'request_id': rpcRequestId,
              'session_id': payload['session_id'],
              'permission_request_id': payload['request_id'],
              'success': true,
              'outcome': result.outcome,
            },
          });
        } else {
          await onResponse({
            'type': 'error',
            'request_id': rpcRequestId,
            'payload': {
              'request_id': rpcRequestId,
              'code': result.errorCode,
              'message': result.errorMessage,
              'outcome': result.outcome,
            },
          });
        }
      }
      return true;
    }
    if (commandName == CanonicalEventTypes.platformToolResult) {
      return runtimeBridge.handleProtocolEvent(
        CanonicalEvent(
          type: commandName,
          sessionId: payload['session_id']?.toString(),
          payload: payload,
        ),
      );
    }
    // Plan 252: the two background tool requests are session commands the
    // runtime bridge owns, so they never reach the general protocol bridge.
    if (backgroundToolCommands.contains(commandName)) {
      return runtimeBridge.handleProtocolEvent(
        CanonicalEvent(
          type: commandName,
          sessionId: payload['session_id']?.toString(),
          payload: payload,
        ),
      );
    }
    // Read aloud needs the identity of the sending connection, which the
    // general protocol bridge does not receive.
    final readAloud = this.readAloud;
    if (readAloud != null &&
        ReadAloudCommandHandler.commands.contains(commandName)) {
      readAloud.handle(
        command: commandName,
        payload: payload,
        client:
            localClient ??
            (instanceId: origin.clientInstanceId?.toLowerCase()),
        emitEnvelope: onResponse,
      );
      return true;
    }
    final readAloudVoice = this.readAloudVoice;
    if (readAloudVoice != null &&
        ReadAloudVoiceCommandHandler.commands.contains(commandName)) {
      readAloudVoice.handle(
        command: commandName,
        payload: payload,
        client:
            localClient ??
            (instanceId: origin.clientInstanceId?.toLowerCase()),
        emitEnvelope: onResponse,
      );
      return true;
    }
    return protocolBridge.handleCommand(envelope, onResponse);
  }

  /// Logs only bounded structural metadata;payload values never enter logs.
  void logFinePayload(String label, Object? payload) {
    final fieldCount = payload is Map ? payload.length : 0;
    logger.fine('$label field_count=$fieldCount');
  }

  /// Safely converts dynamic map-like data into a structured `Map<String, dynamic>`.
  Map<String, dynamic> toMap(dynamic data) {
    if (data is Map<String, dynamic>) {
      return data;
    }
    if (data is Map) {
      return Map<String, dynamic>.from(data);
    }
    return <String, dynamic>{};
  }
}
