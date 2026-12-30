import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/cron_scheduler.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';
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
  final requestId = turnRequest.requestId?.trim();
  final effectiveRequestId = (requestId == null || requestId.isEmpty)
      ? (event.runId?.trim().isNotEmpty == true
            ? event.runId!.trim()
            : 'turn:${DateTime.now().microsecondsSinceEpoch}')
      : requestId;
  final attribution = WorkNotificationAttribution.resolve(
    eventMetadata: event.metadata,
    requestMetadata: turnRequest.metadata,
    cronPlatform: event.platformId == 'cron',
    runId: event.runId ?? effectiveRequestId,
  );
  final origin =
      event.origin ??
      (getIt.isRegistered<PlatformRuntimeBridge>()
          ? getIt<PlatformRuntimeBridge>().sessionOrigin(event.sessionId)
          : null);
  if (getIt.isRegistered<WorkNotificationProducer>()) {
    getIt<WorkNotificationProducer>().onTurnEnded(
      sessionId: event.sessionId,
      requestId: effectiveRequestId,
      outcome: outcome,
      attribution: attribution,
      origin: origin,
    );
    return;
  }
  // No notification producer in this runtime: a scheduled run's row must
  // still terminalize at its turn end. Same gates as the producer's
  // decision, minus the notification.
  final runId = attribution.scheduleRunId;
  if (!attribution.isScheduled || runId == null || runId.isEmpty) return;
  if (!getIt.isRegistered<CronScheduler>() ||
      !getIt.isRegistered<PersistedRuntimeStateRepository>()) {
    return;
  }
  final persisted = getIt<PersistedRuntimeStateRepository>();
  final taskState = scheduledRunTaskStateFor(
    persisted.backgroundTasks,
    event.sessionId,
    runId,
  );
  if (taskState == ScheduledRunTaskState.active ||
      taskState == ScheduledRunTaskState.stopped) {
    return;
  }
  terminalizeScheduledRunRow(
    persisted: persisted,
    recorder: getIt<CronScheduler>().runRecorder,
    sessionId: event.sessionId,
    scheduleId: attribution.scheduleId ?? '',
    runId: runId,
    succeeded:
        outcome != WorkNotificationOutcome.failed &&
        taskState != ScheduledRunTaskState.failed,
  );
}
