import 'dart:async';

import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/root_acceptance_evidence.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/precommitted_root_dispatch.dart';
import 'package:sanad_agent/engine/runtime/prepared_root_handoff.dart';
import 'package:sanad_agent/engine/runtime/runner_construction_trace.dart';

class RootCommitPersistence {
  final Message message;
  final bool shouldNotify;

  const RootCommitPersistence({
    required this.message,
    required this.shouldNotify,
  });
}

/// Owns the synchronous root commit transaction, immutable acceptance
/// evidence, attachment claim, staged one-use handoff and the one-shot echo
/// marker for the current turn.
class RootMessageCommitOwner {
  final AgentRunner _runner;
  PreparedRootHandoff? _stagedRootHandoff;
  bool _rootEchoDeliveredForCurrentTurn = false;
  bool _attachmentsPreparedForTurn = false;
  List<UserAttachment> _pendingUserAttachments = const [];
  List<UserAttachment> _preparedTurnAttachments = const [];
  Message? _pendingAcceptedRootNotify;

  RootMessageCommitOwner(this._runner);

  bool get rootEchoAlreadyDeliveredForTurn =>
      _rootEchoDeliveredForCurrentTurn;
  bool get attachmentsPreparedForTurn => _attachmentsPreparedForTurn;
  List<UserAttachment> get preparedUserAttachments => _preparedTurnAttachments;

  void configureUserAttachments(List<UserAttachment> attachments) {
    _pendingUserAttachments = List<UserAttachment>.unmodifiable(attachments);
    _preparedTurnAttachments = List<UserAttachment>.unmodifiable(attachments);
  }

  void markAttachmentsPreparedForTurn() => _attachmentsPreparedForTurn = true;

  void clearClosedTurnMarkers() {
    _rootEchoDeliveredForCurrentTurn = false;
    _attachmentsPreparedForTurn = false;
    _stagedRootHandoff = null;
    _pendingAcceptedRootNotify = null;
  }

  Future<Message> commitUserMessage(
    String? userContent, {
    String? requestId,
    DateTime? receivedAt,
  }) async {
    final staged = _stagedRootHandoff;
    if (staged != null) {
      _stagedRootHandoff = null;
      final root = staged.consume();
      _reloadPersistedHistory();
      final rootId = MessageHistoryIdentity.read(root).messageId;
      final stagedIndex = _runner.history.indexWhere(
        (message) => MessageHistoryIdentity.read(message).messageId == rootId,
      );
      if (stagedIndex < 0) {
        throw StateError('Prepared root is missing from session history.');
      }
      _runner.currentTurnStartIndex = stagedIndex;
      return _runner.history[stagedIndex];
    }
    final persisted = _persistRootSynchronously(
      userContent,
      requestId: requestId,
      receivedAt: receivedAt,
    );
    if (persisted.shouldNotify) {
      final trace = TurnStageTrace.current;
      final notifyWatch = trace?.begin();
      await _runner.pluginManager.notifyMessage(persisted.message);
      recordNotifyMessageTrace(trace, notifyWatch);
    }
    return persisted.message;
  }

  Message commitRootForAcceptance({
    String? userContent,
    String? requestId,
    DateTime? receivedAt,
  }) {
    final persisted = _persistRootSynchronously(
      userContent,
      requestId: requestId,
      receivedAt: receivedAt,
    );
    _rootEchoDeliveredForCurrentTurn = true;
    if (persisted.shouldNotify) {
      _pendingAcceptedRootNotify = persisted.message;
    }
    return persisted.message;
  }

  void stagePreparedRoot(PreparedRootHandoff handoff) {
    _stagedRootHandoff = handoff;
  }

  Future<void> notifyAcceptedRootIfNeeded() async {
    final message = _pendingAcceptedRootNotify;
    if (message == null) return;
    _pendingAcceptedRootNotify = null;
    final trace = TurnStageTrace.current;
    final notifyWatch = trace?.begin();
    await _runner.pluginManager.notifyMessage(message);
    recordNotifyMessageTrace(trace, notifyWatch);
  }

  void preparePrecommittedRootForAcceptance(String? requestId) {
    _reloadPersistedHistory();
    _runner.releaseOrphanedPrecommittedRoots();
    var index = _persistedUserMessageIndex(requestId);
    if (index != -1) {
      index = _runner.preparePrecommittedRootForDispatch(index, requestId);
    }
    if (index < 0 || index >= _runner.history.length) {
      throw StateError('Precommitted root is missing from session history.');
    }
    _runner.currentTurnStartIndex = index;
  }

  RootCommitPersistence _persistRootSynchronously(
    String? userContent, {
    String? requestId,
    DateTime? receivedAt,
  }) {
    final trace = TurnStageTrace.current;
    final attachments = _pendingUserAttachments;
    _pendingUserAttachments = const [];
    _reloadPersistedHistory();
    _runner.releaseOrphanedPrecommittedRoots();
    var index = _persistedUserMessageIndex(requestId);
    if (index != -1) {
      index = _runner.preparePrecommittedRootForDispatch(index, requestId);
    }
    Message? notifyMessage;
    if (index == -1) {
      final candidate = Message(
        role: MessageRole.user,
        content: userContent ?? '',
        attachments: attachments,
        metadata: {
          if (requestId != null && requestId.isNotEmpty)
            'request_id': requestId,
          'received_at': (receivedAt ?? DateTime.now())
              .toUtc()
              .toIso8601String(),
        },
      );
      if (attachments.isNotEmpty) {
        if (requestId == null || requestId.isEmpty) {
          throw StateError('Attachment admission requires a request identity.');
        }
        final appendWatch = trace?.begin();
        index = _appendOrReuseUserMessage(candidate, requestId);
        final attachmentStore = getIt<AttachmentStore>();
        final history = _runner.history;
        final updated = attachmentStore.claimAdmissionAndPersist(
          sessionId: _runner.sessionId,
          admissionId: requestId,
          attachmentIds: attachments
              .map((attachment) => attachment.id)
              .toList(),
          persist: (transaction, admitted) {
            history[index] = RootAcceptanceEvidence.ensureAttached(
              transaction.db,
              _runner.sessionId,
              history[index].copyWith(attachments: admitted),
              source: RootAcceptanceSource.attachment,
            );
            return _runner.sessionManager.saveSessionHistoryInTransaction(
              _runner.sessionId,
              history,
              transaction,
            );
          },
        );
        _runner.history = updated;
        recordAppendRootTrace(
          trace,
          appendWatch,
          inserted: true,
          attachments: attachments.length,
        );
        _reloadPersistedHistory();
        index = _persistedUserMessageIndex(requestId);
        if (index >= 0 && index < _runner.history.length) {
          notifyMessage = _runner.history[index];
        }
      } else {
        final appendWatch = trace?.begin();
        final commit = _runner.sessionManager.appendRootUserMessage(
          _runner.sessionId,
          candidate,
        );
        recordAppendRootTrace(trace, appendWatch, inserted: commit.inserted);
        if (commit.inserted) {
          _runner.history.add(commit.message);
          index = _runner.history.length - 1;
          notifyMessage = commit.message;
        } else {
          _reloadPersistedHistory();
          index = _persistedUserMessageIndex(requestId);
        }
      }
    }
    if (index != -1 &&
        attachments.isNotEmpty &&
        _runner.history[index].attachments.isEmpty) {
      _runner.history[index] = _runner.history[index].copyWith(
        attachments: attachments,
      );
      _runner.sessionManager.saveSessionHistory(
        _runner.sessionId,
        _runner.history,
      );
    }
    if (index < 0 || index >= _runner.history.length) {
      throw StateError(
        'Committed user message is missing from session history.',
      );
    }
    _runner.currentTurnStartIndex = index;
    return RootCommitPersistence(
      message: _runner.history[index],
      shouldNotify: notifyMessage != null,
    );
  }

  void _reloadPersistedHistory() {
    final session = loadSessionWithReloadTrace(
      _runner.sessionManager,
      _runner.sessionId,
    );
    if (session != null) _runner.history = session.messages.toList();
  }

  int _appendOrReuseUserMessage(Message userMessage, String? requestId) {
    final existingIndex = _persistedUserMessageIndex(requestId);
    if (existingIndex != -1) return existingIndex;
    _runner.history.add(
      MessageHistoryIdentity.assignIdentities([userMessage]).single,
    );
    return _runner.history.length - 1;
  }

  int _persistedUserMessageIndex(String? requestId) {
    if (requestId == null || requestId.isEmpty || _runner.history.isEmpty) {
      return -1;
    }
    for (var index = _runner.history.length - 1; index >= 0; index--) {
      final message = _runner.history[index];
      if (message.role == MessageRole.user &&
          message.metadata?['request_id']?.toString() == requestId) {
        return index;
      }
    }
    return -1;
  }
}
