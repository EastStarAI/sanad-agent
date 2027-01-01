import 'package:sanad_client/utils/wire_instant.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';

/// The additive `tool_execution_started` live event, folded onto the call's
/// running row identity (`tool_<tool_call_id>`).
///
/// It carries only the positive execution evidence, never output or status:
/// the conversation store merges it into the running tool call so no second
/// row is ever painted.
CanonicalEvent? toolExecutionStartedEvent(
  Map<String, dynamic> payload, {
  String? sessionId,
  String? runId,
}) {
  final toolCallId = payload['tool_call_id']?.toString().trim();
  if (toolCallId == null || toolCallId.isEmpty) return null;
  return CanonicalEvent(
    id: 'tool_$toolCallId',
    kind: EventKind.toolCall,
    status: EventStatus.running,
    text: '',
    tool: {
      'name': payload['tool']?.toString() ?? 'Unknown Tool',
      'execution_started': true,
    },
    timestamp: WireInstant.tryParse(payload['timestamp']) ?? DateTime.now(),
    sessionId: sessionId ?? payload['session_id']?.toString(),
    runId: runId ?? payload['run_id']?.toString(),
    toolCallId: toolCallId,
  );
}
