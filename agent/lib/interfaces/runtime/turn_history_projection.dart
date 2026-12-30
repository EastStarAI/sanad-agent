import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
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
        'run_id': activeRun.runId,
        if (activeRun.turnId != null) 'turn_id': activeRun.turnId,
      },
    ),
  ]);
}
