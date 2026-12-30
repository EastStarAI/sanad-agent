import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'package:sanad_agent/interfaces/notifications/work_notification_producer.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';

/// Reports one finished turn to the shared notification producer.
///
/// The turn executor calls this once from its single end-of-work point for a
/// real completion or a terminal failure, never for Stop. It reads the CLI
/// marker, cron platform, and captured origin here so the executor stays the
/// only place that decides whether work ended.
void notifyWorkTurnEnded({
  required GatewayEvent event,
  required AgentTurnRequest turnRequest,
  required WorkNotificationOutcome outcome,
}) {
  if (!getIt.isRegistered<WorkNotificationProducer>()) return;
  final requestId = turnRequest.requestId?.trim();
  final effectiveRequestId = (requestId == null || requestId.isEmpty)
      ? (event.runId?.trim().isNotEmpty == true
            ? event.runId!.trim()
            : 'turn:${DateTime.now().microsecondsSinceEpoch}')
      : requestId;
  final runCommand =
      turnRequest.metadata[runCommandTurnMetadataKey] == true ||
      runCommandMarkerInEventMetadata(event.metadata) ||
      runCommandMarkerInEventMetadata(turnRequest.metadata);
  final origin =
      event.origin ??
      (getIt.isRegistered<PlatformRuntimeBridge>()
          ? getIt<PlatformRuntimeBridge>().sessionOrigin(event.sessionId)
          : null);
  getIt<WorkNotificationProducer>().onTurnEnded(
    sessionId: event.sessionId,
    requestId: effectiveRequestId,
    outcome: outcome,
    isScheduled: event.platformId == 'cron',
    runCommand: runCommand,
    origin: origin,
  );
}
