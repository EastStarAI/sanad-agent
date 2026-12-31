import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/active_run.dart';

/// Captures the runner's context-usage snapshot into the session metadata
/// and the last assistant message, and returns it for the turn's own
/// completion metadata.
Future<Map<String, dynamic>?> captureContextUsage({
  required String sessionId,
  required AgentRunner agentRunner,
}) async {
  final snapshot = await agentRunner.getContextUsageSnapshot();
  if (snapshot == null) return null;
  final sessionManager = getIt<SessionManager>();
  sessionManager.saveSessionMetadata(sessionId, {
    ...?sessionManager.getSessionMetadata(sessionId),
    'context_usage': snapshot,
  });
  agentRunner.attachMetadataToLastAssistantMessage({
    'usage': agentRunner.lastUsage,
    'context_usage': snapshot,
    if (agentRunner.activeModel != null) 'model': agentRunner.activeModel,
    if (agentRunner.activeModelDisplay != null)
      'model_display': agentRunner.activeModelDisplay,
    if (agentRunner.activeProvider != null)
      'provider': agentRunner.activeProvider,
    if (agentRunner.activeProviderInstanceId != null)
      'provider_instance_id': agentRunner.activeProviderInstanceId,
    if (snapshot['context_window_tokens'] != null)
      'context_tokens': snapshot['context_window_tokens'],
  });
  return snapshot;
}

/// Persists the streamed partial answer of a failed run as an interrupted
/// assistant segment before the recovery notice owns the session.
///
/// The in-flight projection is memory-only and is released when the turn
/// parks, so without this the carrying turn would lose text the user already
/// saw. Only this run's own content projection is captured.
void persistPartialAnswer(String sessionId, ActiveRun activeRun) {
  final snapshot = getIt<SessionManager>().getInFlightSnapshot(sessionId);
  if (snapshot == null) return;
  // The user-visible answer surface shares the thought_stream projection;
  // pure reasoning is a separate stream and is never an answer.
  if (snapshot['type'] != CanonicalEventTypes.thoughtStream) return;
  if (snapshot['run_id']?.toString() != activeRun.runId) return;
  final content = snapshot['content'];
  if (content is! String || content.trim().isEmpty) return;
  getIt<SessionManager>().saveSessionHistory(sessionId, [
    ...getIt<SessionManager>().getMessages(sessionId),
    Message(
      role: MessageRole.assistant,
      content: content,
      metadata: {
        'interrupted': true,
        'completed_at': DateTime.now().toUtc().toIso8601String(),
        'run_id': activeRun.runId,
        if (activeRun.turnId != null) 'turn_id': activeRun.turnId,
      },
    ),
  ]);
}

/// Persists the streamed partial answer of a stopped run as one assistant
/// message carrying the typed stopped mark, and returns the stored message so
/// the stop acknowledgement names exactly that row.
///
/// The in-flight projection is memory-only and the stop releases it, so without
/// this the text the user already read would be gone from history, from every
/// device's conversation, and from the model's next request. Thinking text is
/// never an answer, an empty projection stores nothing, and a step that already
/// committed the same text is never stored twice.
Message? persistStoppedPartialAnswer(String sessionId, ActiveRun activeRun) {
  final sessionManager = getIt<SessionManager>();
  final snapshot = sessionManager.getInFlightSnapshot(sessionId);
  if (snapshot == null) return null;
  // Same surface as the failed-run partial: the user-visible answer is the
  // thought_stream projection, never the separate reasoning stream.
  if (snapshot['type'] != CanonicalEventTypes.thoughtStream) return null;
  if (snapshot['run_id']?.toString() != activeRun.runId) return null;
  final content = snapshot['content'];
  if (content is! String || content.trim().isEmpty) return null;
  final modelStepId = snapshot['model_step_id']?.toString();
  final history = sessionManager.getMessages(sessionId);
  if (_alreadyCommittedAnswer(
    history,
    runId: activeRun.runId,
    modelStepId: modelStepId,
    content: content,
  )) {
    return null;
  }
  // A stopped row never stands between a tool call and its result: while the
  // turn's last call is still waiting for its result the stop keeps today's
  // tool result handling and stores no stopped row.
  if (_hasPendingToolCall(history)) return null;
  sessionManager.saveSessionHistory(sessionId, [
    ...history,
    Message(
      role: MessageRole.assistant,
      content: content,
      metadata: {
        MessageHistoryIdentity.stoppedKey: true,
        'completed_at': DateTime.now().toUtc().toIso8601String(),
        'run_id': activeRun.runId,
        'turn_id': ?activeRun.turnId,
        'model_step_id': ?modelStepId,
      },
    ),
  ]);
  final persisted = sessionManager.getMessages(sessionId);
  return persisted.isEmpty ? null : persisted.last;
}

/// True when this turn already holds the assistant row of this run and model
/// step, so Stop stores nothing: the projection may still carry that step's
/// text (progress plus answer), and the committed row already owns it. Without
/// a model step id the content decides. The row is found anywhere in the turn,
/// not only at the end.
bool _alreadyCommittedAnswer(
  List<Message> history, {
  required String runId,
  required String? modelStepId,
  required String content,
}) {
  for (var index = history.length - 1; index >= 0; index--) {
    final message = history[index];
    if (message.role == MessageRole.user) break;
    if (message.role != MessageRole.assistant) continue;
    if (message.metadata?['run_id']?.toString() != runId) continue;
    if (modelStepId == null) {
      if (message.content == content) return true;
      continue;
    }
    if (message.metadata?['model_step_id']?.toString() == modelStepId) {
      return true;
    }
  }
  return false;
}

/// True when the turn's last assistant row still waits for a tool result.
bool _hasPendingToolCall(List<Message> history) {
  for (var index = history.length - 1; index >= 0; index--) {
    final message = history[index];
    if (message.role == MessageRole.user) break;
    if (message.role != MessageRole.assistant) continue;
    final calls = message.toolCalls;
    if (calls == null || calls.isEmpty) return false;
    final answered = history
        .skip(index + 1)
        .where((row) => row.role == MessageRole.tool)
        .map((row) => row.toolCallId)
        .toSet();
    return calls.any((call) => !answered.contains(call.id));
  }
  return false;
}
