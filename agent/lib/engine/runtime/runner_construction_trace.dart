import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/engine/history_healer.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';

/// Emits the single bounded construction marker for one `AgentRunner`.
///
/// Cache hit/miss, history row count and retained characters, and heal query/
/// rewrite counts are carrier fields only; no history content is read here.
void recordRunnerCtorTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  SessionHistoryReadInfo? sessionRead,
  HistoryHealReport? heal,
) {
  if (trace == null) return;
  if (!trace.canRecord('ctor')) {
    trace.noteOmitted();
    return;
  }
  final workItemQueries = heal?.workItemQueries ?? 0;
  trace.stage(
    'ctor',
    watch: watch,
    fields: {
      'new_session': sessionRead == null,
      'cache': sessionRead == null
          ? TurnStageToken.none
          : (sessionRead.cacheHit
                ? TurnStageToken.hit
                : TurnStageToken.miss),
      'rows': sessionRead?.rows ?? 0,
      'chars': sessionRead?.chars ?? 0,
      'heal_ms': heal?.duration.inMilliseconds ?? 0,
      'heal_queries': heal == null ? 0 : workItemQueries + 1,
      'heal_work_queries': workItemQueries,
      'heal_rows': heal?.historyRows ?? 0,
      'heal_suspended': heal?.suspendedCheckpoints ?? 0,
      'heal_deferred': heal?.deferredToolCallIds ?? 0,
      'heal_active': heal?.activeToolCallIds ?? 0,
      'heal_inserted': heal?.insertedToolResults ?? 0,
      'heal_rewrote': heal?.rewroteHistory ?? false,
    },
  );
  trace.noteSummaryPart('root_commit', 'ctor', watch?.finish());
}

/// Emits the capability-resolution marker and adds its root-commit part.
void recordRootCapabilityTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
  bool resolved,
) {
  if (trace == null || watch == null) return;
  trace.stage('capability', watch: watch, fields: {'resolved': resolved});
  trace.noteSummaryPart('root_commit', 'capability', watch.finish());
}

/// Reads persisted history while attributing the `reload_history` stage.
///
/// The marker measures the session metadata/cache read inside `getSession` and
/// ends before the caller copies `session.messages.toList()`.
SessionState? loadSessionWithReloadTrace(
  SessionManager sessionManager,
  String sessionId,
) => sessionManager.getSession(sessionId, traceStage: 'reload_history');

/// Emits the bounded history-save marker for one `AgentRunner._saveHistory`.
///
/// Only row count is reported; no second full-history content scan runs.
void recordHistorySaveTrace(TurnStageWatch? watch, List<Message> history) {
  final trace = watch?.trace;
  if (trace == null || watch == null) return;
  if (!trace.canRecord('save_history')) {
    trace.noteOmitted();
    return;
  }
  final duration = watch.finish();
  trace.stage(
    'save_history',
    duration: duration,
    fields: {'rows': history.length},
  );
}

/// Emits the marker for either root-user persistence branch.
void recordAppendRootTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch, {
  required bool inserted,
  int attachments = 0,
}) {
  if (trace == null || watch == null) return;
  if (!trace.canRecord('append_root')) {
    trace.noteOmitted();
    return;
  }
  trace.stage(
    'append_root',
    watch: watch,
    fields: {
      'inserted': inserted,
      if (attachments > 0) 'attachments': attachments,
    },
  );
  trace.noteSummaryPart('root_commit', 'append', watch.finish());
}

/// Emits the slow-preparation summary at the durable root and opens the
/// commit-to-first-model-send phase on the same trace.
void recordRootCommitTrace(TurnStageTrace? trace) {
  if (trace == null) return;
  trace.finishPhase('root_commit');
  trace.markPhase('first_model_send');
}

/// Emits the marker around the awaited plugin message notification.
void recordNotifyMessageTrace(
  TurnStageTrace? trace,
  TurnStageWatch? watch,
) {
  if (trace == null || watch == null) return;
  if (!trace.canRecord('notify_message')) {
    trace.noteOmitted();
    return;
  }
  trace.stage('notify_message', watch: watch);
  trace.noteSummaryPart('first_model_send', 'notify_hooks', watch.finish());
}
