import '../../core/di.dart';
import '../../core/models/message.dart';
import '../../evolution/db/message_history_identity.dart';
import '../../evolution/db/persisted_runtime_state_repository.dart';
import '../../evolution/db/runtime/precommitted_root_release.dart';
import '../agent_runner.dart';

final Expando<Message> _admissionPrecommittedRoots = Expando<Message>();

/// True when [history] holds a conversation entry older than [durableRoot].
///
/// The current root is excluded by message or turn identity so an admission-
/// precommitted root never makes a first message look like a resumed session;
/// flagged promoted roots stay excluded until their batch dispatches.
bool hasPriorHistoryForRoot(List<Message> history, Message durableRoot) {
  final rootIdentity = MessageHistoryIdentity.read(durableRoot);
  return history.any((message) {
    if (message.metadata?['root_precommitted'] == true) return false;
    final identity = MessageHistoryIdentity.read(message);
    if (rootIdentity.messageId.isNotEmpty &&
        identity.messageId == rootIdentity.messageId) {
      return false;
    }
    if (rootIdentity.turnId.isNotEmpty &&
        identity.turnId == rootIdentity.turnId) {
      return false;
    }
    return true;
  });
}

/// Moves promoted roots that were pre-committed before dispatch behind the
/// already-dispatched history and clears the pending-dispatch markers on the
/// current batch.
///
/// Promotion persists every pending steer root of one send-now batch in one
/// atomic transaction with one shared batch `turn_id`; the first receipt-order
/// row (the anchor) owns the single promoted work item. Keeping future roots
/// marked `root_precommitted` lets the context projector omit them until their
/// batch dispatches, while this dispatch-time partition keeps the durable row
/// order stable as `already dispatched`, `current batch in receipt order`,
/// `other flagged roots` and clears only the current batch's markers, so the
/// batch's single provider prompt ends with every batch root in receipt order.
/// Legacy promoted roots without a batch turn id keep singleton behavior.
extension PrecommittedRootDispatch on AgentRunner {
  /// Remembers the root row an idle admission already stored for this turn.
  void configurePrecommittedRoot(Message root) {
    _admissionPrecommittedRoots[this] = root;
  }

  /// Takes the admission-stored root once, so later turns do not reuse it.
  Message? takePrecommittedRoot() {
    final root = _admissionPrecommittedRoots[this];
    _admissionPrecommittedRoots[this] = null;
    return root;
  }

  /// Finds the persisted root user row by its canonical identity.
  int precommittedRootIndex(Message root) {
    final rootIdentity = MessageHistoryIdentity.read(root);
    for (var index = history.length - 1; index >= 0; index--) {
      final message = history[index];
      if (message.role != MessageRole.user) continue;
      final identity = MessageHistoryIdentity.read(message);
      if (rootIdentity.messageId.isNotEmpty
          ? identity.messageId == rootIdentity.messageId
          : rootIdentity.requestId != null &&
                identity.requestId == rootIdentity.requestId) {
        return index;
      }
    }
    return -1;
  }

  /// Bounded lookup of the persisted root user row for [requestId].
  int persistedUserMessageIndex(String? requestId) {
    if (requestId == null || requestId.isEmpty || history.isEmpty) return -1;
    for (var index = history.length - 1; index >= 0; index--) {
      final message = history[index];
      if (message.role == MessageRole.user &&
          message.metadata?['request_id']?.toString() == requestId) {
        return index;
      }
    }
    return -1;
  }

  int preparePrecommittedRootForDispatch(int index, String? requestId) {
    if (index < 0 || index >= history.length) return index;
    final current = history[index];
    if (!PrecommittedRootRelease.isPrecommittedRoot(current)) {
      return index;
    }
    final currentMessageId = current.metadata?['message_id']?.toString();
    final currentRequestId =
        requestId ?? current.metadata?['request_id']?.toString();
    final currentBatchTurnId = PrecommittedRootRelease.batchTurnIdOf(current);
    final dispatched = <Message>[];
    final batch = <Message>[];
    final otherFlagged = <Message>[];
    var currentFound = false;
    for (final message in history) {
      if (!PrecommittedRootRelease.isPrecommittedRoot(message)) {
        dispatched.add(message);
        continue;
      }
      final belongsToCurrent = currentBatchTurnId != null
          ? PrecommittedRootRelease.batchTurnIdOf(message) ==
                currentBatchTurnId
          : !currentFound &&
                _matchesSingleton(
                  message: message,
                  current: current,
                  currentMessageId: currentMessageId,
                  currentRequestId: currentRequestId,
                );
      if (!belongsToCurrent) {
        otherFlagged.add(message);
        continue;
      }
      currentFound = true;
      batch.add(
        message.copyWith(
          metadata: {...?message.metadata, 'root_precommitted': false},
        ),
      );
    }
    if (!currentFound) return index;
    history = <Message>[...dispatched, ...batch, ...otherFlagged];
    sessionManager.saveSessionHistory(sessionId, history);
    return dispatched.length;
  }

  bool _matchesSingleton({
    required Message message,
    required Message current,
    required String? currentMessageId,
    required String? currentRequestId,
  }) {
    return identical(message, current) ||
        (currentMessageId != null &&
            currentMessageId.isNotEmpty &&
            message.metadata?['message_id']?.toString() == currentMessageId) ||
        (currentRequestId != null &&
            currentRequestId.isNotEmpty &&
            message.metadata?['request_id']?.toString() == currentRequestId);
  }

  /// Defense in depth for a normal turn or restart: clears stale
  /// `root_precommitted` markers whose owning work item is gone or terminal
  /// before any provider history is built.
  void releaseOrphanedPrecommittedRoots() {
    final hasFlagged = history.any(PrecommittedRootRelease.isPrecommittedRoot);
    if (!hasFlagged) return;
    if (!getIt.isRegistered<PersistedRuntimeStateRepository>()) return;
    final persisted = getIt<PersistedRuntimeStateRepository>();
    final changed = persisted.state.transaction(
      (transaction) => PrecommittedRootRelease.releaseInTransaction(
        transaction,
        sessionId,
        history
            .where(PrecommittedRootRelease.isPrecommittedRoot)
            .map((message) => message.metadata?['request_id']?.toString()),
      ),
    );
    if (changed) {
      final session = sessionManager.getSession(sessionId);
      if (session != null) history = session.messages.toList();
    }
  }
}
