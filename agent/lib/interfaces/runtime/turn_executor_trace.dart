import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';

/// Bounded stage markers for `SessionTurnExecutor` send/commit attribution.
///
/// Every helper only records ids, counts, characters, booleans, and monotonic
/// durations; message text and metadata values never enter a marker.

void recordTurnOwnershipTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  bool bound,
) {
  trace?.stage('ownership', watch: watch, fields: {'bound': bound});
}

void recordTurnMetadataTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  Map<String, dynamic> metadata,
) {
  trace?.stage(
    'metadata',
    watch: watch,
    fields: {
      'entries': metadata.length,
      'workspace': metadata.containsKey('workspace'),
      'execution_root': metadata['execution_root'] != null,
    },
  );
}

void recordTurnEchoTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  int chars,
) {
  trace?.stage('echo', watch: watch, fields: {'chars': chars});
}

void recordContextUsageTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  bool hasUsage,
) {
  trace?.stage(
    'capture_context_usage',
    watch: watch,
    fields: {'has_usage': hasUsage},
  );
}

void recordTerminalCommitTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  String outcome,
) {
  trace?.stage('terminal_commit', watch: watch, fields: {'outcome': outcome});
}

void recordTerminalEmitTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch, {
  required bool durable,
  required int chars,
}) {
  trace?.stage(
    'terminal_emit',
    watch: watch,
    fields: {'durable': durable, 'chars': chars},
  );
}

void recordDurableMessageLookupTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  String stage,
  List<Message> messages,
  bool found,
) {
  if (trace == null) return;
  var chars = 0;
  for (final message in messages) {
    chars += message.content?.length ?? 0;
  }
  trace.stage(
    stage,
    watch: watch,
    fields: {'rows': messages.length, 'chars': chars, 'found': found},
  );
}
