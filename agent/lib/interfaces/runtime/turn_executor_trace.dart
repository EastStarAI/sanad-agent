import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';

/// Bounded stage markers for `SessionTurnExecutor` send/commit attribution.
///
/// Every helper only records ids, counts, characters, booleans, closed tokens,
/// and monotonic durations; message text and metadata values never enter a
/// marker. Disabled or exhausted traces return before computing fields.

void recordTurnOwnershipTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  bool bound,
) {
  if (trace == null || watch == null) return;
  if (!trace.canRecord('ownership')) {
    trace.noteOmitted();
    return;
  }
  trace.stage('ownership', watch: watch, fields: {'bound': bound});
}

void recordTurnMetadataTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  Map<String, dynamic> metadata,
) {
  if (trace == null || watch == null) return;
  if (!trace.canRecord('metadata')) {
    trace.noteOmitted();
    return;
  }
  trace.stage(
    'metadata',
    watch: watch,
    fields: {
      'entries': metadata.length,
      'workspace': metadata.containsKey('workspace'),
      'execution_root': metadata['execution_root'] != null,
    },
  );
  trace.noteSummaryPart('root_commit', 'metadata', watch.finish());
}

void recordTurnEchoTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  Message message,
) {
  if (trace == null || watch == null) return;
  if (!trace.canRecord('echo')) {
    trace.noteOmitted();
    return;
  }
  trace.stage(
    'echo',
    watch: watch,
    fields: {'chars': message.content?.length ?? 0},
  );
}

void recordContextUsageTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  bool hasUsage,
) {
  if (trace == null || watch == null) return;
  if (!trace.canRecord('capture_context_usage')) {
    trace.noteOmitted();
    return;
  }
  trace.stage(
    'capture_context_usage',
    watch: watch,
    fields: {'has_usage': hasUsage},
  );
}

void recordTerminalCommitTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  TerminalCommitOutcome outcome,
) {
  if (trace == null || watch == null) return;
  if (!trace.canRecord('terminal_commit')) {
    trace.noteOmitted();
    return;
  }
  trace.stage('terminal_commit', watch: watch, fields: {'outcome': outcome});
}

void recordTerminalEmitTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch, {
  required bool durable,
  required Message emitted,
}) {
  if (trace == null || watch == null) return;
  if (!trace.canRecord('terminal_emit')) {
    trace.noteOmitted();
    return;
  }
  trace.stage(
    'terminal_emit',
    watch: watch,
    fields: {'durable': durable, 'chars': emitted.content?.length ?? 0},
  );
}

void recordDurableMessageLookupTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  String stage,
  int rows,
  bool found,
) {
  if (trace == null || watch == null) return;
  if (!trace.canRecord(stage)) {
    trace.noteOmitted();
    return;
  }
  trace.stage(
    stage,
    watch: watch,
    fields: {'rows': rows, 'found': found},
  );
}
