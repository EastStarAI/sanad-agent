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
  final workItemQueries = heal?.workItemQueries ?? 0;
  trace.stage(
    'ctor',
    watch: watch,
    fields: {
      'new_session': sessionRead == null,
      'cache': sessionRead == null
          ? 'none'
          : (sessionRead.cacheHit ? 'hit' : 'miss'),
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
}

/// Reads persisted history while attributing the `reload_history` stage.
SessionState? loadSessionWithReloadTrace(
  SessionManager sessionManager,
  String sessionId,
) => sessionManager.getSession(sessionId, traceStage: 'reload_history');

/// Emits the bounded history-save marker for one `AgentRunner._saveHistory`.
void recordHistorySaveTrace(TurnStageWatch? watch, List<Message> history) {
  final trace = watch?.trace;
  if (trace == null || watch == null) return;
  var chars = 0;
  for (final message in history) {
    chars += message.content?.length ?? 0;
  }
  trace.stage(
    'save_history',
    watch: watch,
    fields: {'rows': history.length, 'chars': chars},
  );
}
