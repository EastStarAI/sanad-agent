import 'package:logging/logging.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/db/runtime/terminal_commit_result.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/turn_executor_trace.dart';

/// Commits the canonical terminal assistant result once, applies the exact-base
/// cache delta, and publishes the synchronous idle response. A publication
/// failure after commit never triggers a second terminal persistence pass.
class TerminalTurnPublicationStage {
  static final Logger _logger = Logger('TerminalTurnPublicationStage');
  const TerminalTurnPublicationStage();

  Future<bool> commitAndPublish({
    required String sessionId,
    required String platformId,
    required String runId,
    required int generation,
    required String? workItemId,
    required String? turnId,
    required Message terminalMessage,
    required Map<String, dynamic>? contextUsage,
    required int? contextTokens,
    required PersistedRuntimeStateRepository? repo,
    required SessionManager sessionManager,
    required AgentRunner agentRunner,
    required void Function(GatewayResponse response) emitResponse,
  }) async {
    final trace = TurnStageTrace.current;
    final terminalWatch = trace?.begin();
    final terminalResult = repo != null && workItemId != null
        ? repo.commitTerminalResult(
            sessionId: sessionId,
            workItemId: workItemId,
            runId: runId,
            generation: generation,
            assistantResult: terminalMessage,
          )
        : const TerminalCommitResult(
            outcome: TerminalCommitOutcome.committed,
          );
    recordTerminalCommitTrace(trace, terminalWatch, terminalResult.outcome);
    if (terminalResult.outcome == TerminalCommitOutcome.persistenceFailed) {
      emitResponse(
        GatewayResponse(
          sessionId: sessionId,
          platformId: platformId,
          message: Message(
            role: MessageRole.assistant,
            content:
                'Error: The final response could not be saved safely. The request remains recoverable.',
          ),
          isComplete: true,
          runId: runId,
          turnId: turnId,
        ),
      );
      return false;
    }
    if (!terminalResult.isCommitted) {
      _logger.warning(
        'Terminal commit rejected for session $sessionId, '
        'work item $workItemId, run $runId: ${terminalResult.outcome}',
      );
      return false;
    }

    agentRunner.markProviderResponseTerminalCommitted();
    sessionManager.clearInFlightSnapshot(sessionId);
    final committedAssistant = terminalResult.committedAssistant;
    if (terminalResult.changed &&
        committedAssistant != null &&
        terminalResult.baseRevision != null &&
        terminalResult.committedRevision != null) {
      sessionManager.applyCommittedHistoryDelta(
        sessionId: sessionId,
        expectedBaseRevision: terminalResult.baseRevision!,
        committedRevision: terminalResult.committedRevision!,
        committedAssistant: committedAssistant,
        stampTargetMessageId: terminalResult.mode == TerminalCommitMode.stamped
            ? terminalResult.targetMessageId
            : null,
      );
    }
    final durableTerminal = committedAssistant ?? terminalMessage;
    final terminalEmitWatch = trace?.begin();
    recordDurableMessageLookupTrace(
      trace,
      terminalEmitWatch,
      'post_commit_lookup',
      committedAssistant == null ? const [] : [committedAssistant],
      committedAssistant != null,
    );
    try {
      emitResponse(
        GatewayResponse(
          sessionId: sessionId,
          platformId: platformId,
          message: durableTerminal,
          isComplete: true,
          runId: runId,
          turnId: turnId,
          modelStepId: agentRunner.currentModelStepId,
          usage: agentRunner.lastUsage,
          contextUsage: contextUsage,
          runtimeMs: agentRunner.runtimeMs,
          model: agentRunner.activeModel,
          modelDisplay: agentRunner.activeModelDisplay,
          provider: agentRunner.activeProvider,
          contextTokens: contextTokens,
        ),
      );
    } catch (_) {
      _logger.warning(
        'Terminal publication failed after durable commit for session '
        '$sessionId, run $runId',
      );
    }
    recordTerminalEmitTrace(
      trace,
      terminalEmitWatch,
      durable: committedAssistant != null,
      emitted: durableTerminal,
    );
    return true;
  }
}
