import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/evolution/db/session_message_lookup.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/runtime/turn_executor_trace.dart';

String? findLatestDurableTurnId(String sessionId) {
  final sessionManager = getIt<SessionManager>();
  return SessionMessageLookup(sessionManager.db.state).findLatestDurableTurnId(
    sessionId,
  );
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
  final sessionManager = getIt<SessionManager>();
  final found = SessionMessageLookup(sessionManager.db.state).findDurableMessage(
    sessionId: sessionId,
    role: role,
    requestId: requestId,
    runId: runId,
  );
  recordDurableMessageLookupTrace(
    trace,
    watch,
    stage,
    found == null ? const [] : [found],
    found != null,
  );
  return found;
}
