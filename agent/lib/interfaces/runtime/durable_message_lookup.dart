import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/runtime/turn_executor_trace.dart';

String? findLatestDurableTurnId(String sessionId) {
  final messages = getIt<SessionManager>().getMessages(sessionId);
  for (final message in messages.reversed) {
    final turnId = MessageHistoryIdentity.read(message).turnId;
    if (turnId.isNotEmpty) return turnId;
  }
  return null;
}

Message? findDurableMessage({
  required String sessionId,
  required MessageRole role,
  String? requestId,
  String? runId,
  String stage = 'find_durable_message',
}) {
  final trace = TurnStageTrace.current;
  final watch = trace?.begin();
  final messages = getIt<SessionManager>().getMessages(sessionId);
  Message? found;
  for (final message in messages.reversed) {
    if (message.role != role) continue;
    final metadata = message.metadata;
    if (requestId != null && metadata?['request_id'] == requestId) {
      found = message;
      break;
    }
    if (runId != null && metadata?['run_id'] == runId) {
      found = message;
      break;
    }
  }
  recordDurableMessageLookupTrace(trace, watch, stage, messages, found != null);
  return found;
}
