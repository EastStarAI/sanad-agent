import '../../core/models/message.dart';
import '../agent_runner.dart';

/// Moves promoted roots that were pre-committed before dispatch behind the
/// already-dispatched history and clears the pending-dispatch marker on the
/// current root.
///
/// Promotion persists every pending steer root in one atomic transaction. The
/// first promoted turn must not see later roots in its model-facing history,
/// and each later turn must run after the previous turn's assistant/tool rows.
/// Keeping future roots marked `root_precommitted` lets the context projector
/// omit them until their own turn claims them, while this dispatch-time
/// partition makes the durable row order chronological for each turn.
extension PrecommittedRootDispatch on AgentRunner {
  int preparePrecommittedRootForDispatch(int index, String? requestId) {
    if (index < 0 || index >= history.length) return index;
    final current = history[index];
    if (current.role != MessageRole.user ||
        current.metadata?['root_precommitted'] != true) {
      return index;
    }
    final currentMessageId = current.metadata?['message_id']?.toString();
    final currentRequestId =
        requestId ?? current.metadata?['request_id']?.toString();
    final rest = <Message>[];
    final roots = <Message>[];
    var currentOffset = 0;
    var currentFound = false;
    for (final message in history) {
      final isPrecommittedRoot =
          message.role == MessageRole.user &&
          message.metadata?['root_precommitted'] == true;
      if (!isPrecommittedRoot) {
        rest.add(message);
        continue;
      }
      final isCurrent =
          !currentFound &&
          (identical(message, current) ||
              (currentMessageId != null &&
                  currentMessageId.isNotEmpty &&
                  message.metadata?['message_id']?.toString() ==
                      currentMessageId) ||
              (currentRequestId != null &&
                  currentRequestId.isNotEmpty &&
                  message.metadata?['request_id']?.toString() ==
                      currentRequestId));
      if (isCurrent) {
        currentFound = true;
        currentOffset = roots.length;
        roots.add(
          message.copyWith(
            metadata: {...?message.metadata, 'root_precommitted': false},
          ),
        );
      } else {
        roots.add(message);
      }
    }
    if (!currentFound) return index;
    history = <Message>[...rest, ...roots];
    sessionManager.saveSessionHistory(sessionId, history);
    return rest.length + currentOffset;
  }
}
