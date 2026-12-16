import '../../core/di.dart';
import '../../core/models/message.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/precommitted_root_release.dart';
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

  /// Defense in depth for a normal turn or restart: clears stale
  /// `root_precommitted` markers whose owning work item is gone or terminal
  /// before any provider history is built.
  void releaseOrphanedPrecommittedRoots() {
    final hasFlagged = history.any(
      (message) =>
          message.role == MessageRole.user &&
          message.metadata?['root_precommitted'] == true,
    );
    if (!hasFlagged) return;
    if (!getIt.isRegistered<PersistedRuntimeStateRepository>()) return;
    final persisted = getIt<PersistedRuntimeStateRepository>();
    final changed = persisted.state.transaction(
      (transaction) => PrecommittedRootRelease.releaseInTransaction(
        transaction,
        sessionId,
        history
            .where(
              (message) =>
                  message.role == MessageRole.user &&
                  message.metadata?['root_precommitted'] == true,
            )
            .map((message) => message.metadata?['request_id']?.toString()),
      ),
    );
    if (changed) {
      final session = sessionManager.getSession(sessionId);
      if (session != null) history = session.messages.toList();
    }
  }
}
