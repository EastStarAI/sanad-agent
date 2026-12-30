import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/cron_scheduler.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/engine/runtime/work_notification_attribution.dart';
import 'package:sanad_agent/interfaces/notifications/work_notification_producer.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';

/// Records a starting turn's carried run id with the producer, so a
/// background result delivered inside this turn can defer its scheduled
/// run's close to this turn's end. No-op without a producer.
void notifyWorkTurnStarted({
  required String sessionId,
  required WorkNotificationAttribution attribution,
}) {
  if (!getIt.isRegistered<WorkNotificationProducer>()) return;
  getIt<WorkNotificationProducer>().onTurnStarted(
    sessionId: sessionId,
    attribution: attribution,
  );
}

/// Reports one finished turn to the shared notification producer.
///
/// The turn executor calls this once from its single end-of-work point for a
/// real completion, a terminal failure, or a user Stop. It reads the CLI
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
  // still close at its turn end, through the same table, minus the
  // notification. The durable terminalize refusal is the already-closed
  // guard.
  final runId = attribution.scheduleRunId;
  if (!attribution.isScheduled || runId == null || runId.isEmpty) return;
  if (!getIt.isRegistered<CronScheduler>() ||
      !getIt.isRegistered<PersistedRuntimeStateRepository>()) {
    return;
  }
  final persisted = getIt<PersistedRuntimeStateRepository>();
  decideScheduledRunClose(
    sessionId: event.sessionId,
    scheduleId: attribution.scheduleId ?? '',
    runId: runId,
    reason: switch (outcome) {
      WorkNotificationOutcome.completed =>
        ScheduledRunCloseReason.turnAnswered,
      WorkNotificationOutcome.failed => ScheduledRunCloseReason.turnFailed,
      WorkNotificationOutcome.stopped =>
        ScheduledRunCloseReason.turnStopped,
    },
    activeTurnRunId: runId,
    hasOpenRunWork: (sessionId, runId) =>
        hasOpenRunWorkFor(persisted.backgroundTasks, sessionId, runId),
    terminalize:
        ({
          required String sessionId,
          required String scheduleId,
          required String runId,
          required bool succeeded,
        }) => terminalizeScheduledRunRow(
          persisted: persisted,
          recorder: getIt<CronScheduler>().runRecorder,
          sessionId: sessionId,
          scheduleId: scheduleId,
          runId: runId,
          succeeded: succeeded,
        ),
  );
}
