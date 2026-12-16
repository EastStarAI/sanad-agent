import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';

import 'session_input_classifier.dart';
import 'session_turn_request_helpers.dart';

/// Whether the daemon opted into bounded turn-stage diagnostics.
bool get turnStageTraceEnabled {
  if (!getIt.isRegistered<Config>()) return false;
  return getIt<Config>().turnStageTrace;
}

/// Starts one trace at send entry and emits its opening `intake` stage.
///
/// `stop` and `create_session` events are not turns and emit no trace. The
/// disabled path returns before request-id resolution or allocation.
TurnStageTrace? startTurnTrace(GatewayEvent event) {
  if (event.type == 'stop' || event.type == 'create_session') return null;
  if (!turnStageTraceEnabled) return null;
  final trace = TurnStageTrace.start(
    enabled: true,
    sessionId: event.sessionId,
    requestId: requestIdForEvent(event),
  );
  trace?.stage('intake');
  return trace;
}

/// Reuses the trace captured at queue admission or resolves a fresh trace
/// before claiming restored queued work that predates tracing.
TurnStageTrace? startQueuedRunTrace(GatewayEvent event, TurnStageTrace? existing) {
  if (existing != null) return existing;
  if (event.type == 'stop' || event.type == 'create_session') return null;
  if (!turnStageTraceEnabled) return null;
  return TurnStageTrace.start(
    enabled: true,
    sessionId: event.sessionId,
    requestId: requestIdForEvent(event),
  );
}

/// Records the durable SQLite FIFO claim duration on the claimed item's own
/// trace, distinguishing live-queued work from restored work.
void recordQueuedClaimTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch, {
  required bool restored,
}) {
  if (trace == null || watch == null) return;
  trace.stage(
    'queued_claim',
    watch: watch,
    fields: {'restored': restored},
  );
}

/// Times the session/classifier admission region before disposition handling.
void recordAdmissionTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  SessionInputDisposition disposition,
) {
  if (trace == null || watch == null) return;
  trace.stage('admission', watch: watch, fields: {'disposition': disposition});
}

/// Times one durable work-item enqueue operation.
void recordEnqueueTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  bool durable,
  bool queued,
) {
  if (trace == null || watch == null) return;
  trace.stage(
    'enqueue',
    watch: watch,
    fields: {'durable': durable, 'queued': queued},
  );
}
