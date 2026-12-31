import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../../core/models/message.dart';
import '../../core/models/persisted_tool_media.dart';
import '../../core/models/tool_execution_result.dart';
import '../../core/models/user_attachment.dart';
import '../../interfaces/notifications/session_notification_switch.dart';
import '../attachments/attachment_store.dart';
import '../media/tool_result_media_store.dart';
import '../models/session_state.dart';
import 'agent_state_database.dart';
import 'compaction_boundary_repository.dart';
import 'compaction_rewind_supersession_repository.dart';
import 'message_history_identity.dart';
import 'session_fork_copy.dart';
import 'session_history_revision_repository.dart';
import 'session_message_repository.dart';
import 'session_repository.dart';
import 'sqlite_transaction.dart';

/// Result of an atomic soft-rewind plus replacement-user commit.
class SoftRewindAdmissionCommit {
  final int historyRevision;
  final String replacementMessageId;
  final String replacementTurnId;

  const SoftRewindAdmissionCommit({
    required this.historyRevision,
    required this.replacementMessageId,
    required this.replacementTurnId,
  });
}

/// Result of atomically accepting one canonical root-user message.
class RootUserMessageCommit {
  final Message message;
  final int historyRevision;
  final bool inserted;

  const RootUserMessageCommit({
    required this.message,
    required this.historyRevision,
    required this.inserted,
  });
}

enum SessionForkOutcome {
  accepted,
  alreadyExists,
  targetNotFound,
  targetNotForkable,
  sessionNotFound,
  invalidRequest,
  mediaUnavailable,
  failed,
}

/// A fork that cannot give the child its own verified bytes must never publish a
/// child whose copied media or attachments claim another conversation's files.
final class _ForkMediaUnavailable implements Exception {
  const _ForkMediaUnavailable();
}

class SessionForkCommit {
  final SessionForkOutcome outcome;
  final SessionState? child;

  const SessionForkCommit({required this.outcome, this.child});
}

/// Persistent storage for fork, soft-rewind, and root-user commit records.
class SessionForkCommitRepository {
  final AgentStateDatabase _state;
  final SessionRepository _sessions;
  final SessionMessageRepository _messages;
  final CompactionBoundaryRepository _compactionBoundaries;
  final CompactionRewindSupersessionRepository _compactionSupersession;
  final AttachmentStore? Function()? _attachmentStore;
  final ToolResultMediaStore? Function()? _toolResultMediaStore;

  SessionForkCommitRepository({
    required AgentStateDatabase state,
    required SessionRepository sessions,
    required SessionMessageRepository messages,
    CompactionBoundaryRepository? compactionBoundaries,
    CompactionRewindSupersessionRepository? compactionSupersession,
    AttachmentStore? Function()? attachmentStore,
    ToolResultMediaStore? Function()? toolResultMediaStore,
  }) : _state = state,
       _sessions = sessions,
       _messages = messages,
       _attachmentStore = attachmentStore,
       _toolResultMediaStore = toolResultMediaStore,
       _compactionBoundaries =
           compactionBoundaries ??
           CompactionBoundaryRepository(
             state,
             SessionHistoryRevisionRepository(state),
           ),
       _compactionSupersession =
           compactionSupersession ??
           CompactionRewindSupersessionRepository(state);

  Database get _db => _state.db;

  /// Appends one root-user message without reading or rewriting prior rows.
  /// A repeated non-empty request id returns the existing active row.
  RootUserMessageCommit appendRootUserMessage(
    String sessionId,
    Message message,
  ) {
    if (!MessageHistoryIdentity.isRootUser(message)) {
      throw ArgumentError.value(
        message.role,
        'message',
        'Must be root user input',
      );
    }
    return _state.transaction((transaction) {
      final db = transaction.db;
      final sessionRows = db.select(
        'SELECT history_revision FROM sessions WHERE session_id = ? LIMIT 1',
        [sessionId],
      );
      if (sessionRows.isEmpty) {
        throw StateError('Session does not exist: $sessionId');
      }
      final requestId = MessageHistoryIdentity.requestIdOf(message);
      if (requestId != null) {
        final existing = db.select(
          '''
          SELECT * FROM messages
          WHERE session_id = ? AND request_id = ?
            AND input_kind = ?
            AND (history_status = ? OR history_status IS NULL)
          ORDER BY id DESC LIMIT 1
          ''',
          [
            sessionId,
            requestId,
            MessageHistoryIdentity.rootTurn,
            MessageHistoryIdentity.active,
          ],
        );
        if (existing.isNotEmpty) {
          return RootUserMessageCommit(
            message: _messages.persistedMessageFromRow(existing.first).message,
            historyRevision:
                (sessionRows.first['history_revision'] as num?)?.toInt() ?? 0,
            inserted: false,
          );
        }
      }

      final committed = MessageHistoryIdentity.persist(db, sessionId, message);
      final receivedAt = _normalizeTimestampString(
        committed.metadata?['received_at']?.toString(),
      );
      final now = _normalizeDateTime(DateTime.now());
      db.execute(
        '''
        UPDATE sessions
        SET last_user_message_at = ?, updated_at = ?
        WHERE session_id = ?
        ''',
        [receivedAt ?? now, now, sessionId],
      );
      SessionHistoryRevisionRepository.bumpDatabase(db, sessionId);
      final revision = db.select(
        'SELECT history_revision FROM sessions WHERE session_id = ? LIMIT 1',
        [sessionId],
      );
      return RootUserMessageCommit(
        message: committed,
        historyRevision:
            (revision.first['history_revision'] as num?)?.toInt() ?? 0,
        inserted: true,
      );
    });
  }

  /// Compare-and-swaps [expectedHistoryRevision], revalidates the target as
  /// the exact active replay-eligible root turn, soft-rewinds that tail, drops
  /// terminal compaction operations at or after the target row, and inserts
  /// [replacement] in one transaction. Returns `null` when the session is
  /// missing, the revision does not match, or the target is no longer active.
  SoftRewindAdmissionCommit? commitSoftRewindAdmission({
    required String sessionId,
    required int expectedHistoryRevision,
    required String targetMessageId,
    required String targetTurnId,
    required String targetRequestId,
    required Message replacement,
  }) {
    return SqliteTransaction.run<SoftRewindAdmissionCommit?>(_db, () {
      final row = _db.select(
        'SELECT history_revision FROM sessions WHERE session_id = ? LIMIT 1',
        [sessionId],
      );
      if (row.isEmpty) {
        SqliteTransaction.abort(null);
      }
      final current = (row.first['history_revision'] as num?)?.toInt() ?? 0;
      if (current != expectedHistoryRevision) {
        SqliteTransaction.abort(null);
      }
      final persisted = _messages.getPersistedMessages(sessionId);
      final active = persisted
          .map((entry) => entry.message)
          .toList(growable: false);
      final targetIndex = _replayTargetIndex(
        active,
        targetMessageId: targetMessageId,
        targetTurnId: targetTurnId,
        targetRequestId: targetRequestId,
      );
      if (targetIndex < 0) {
        SqliteTransaction.abort(null);
      }
      final targetRowId = persisted[targetIndex].rowId;
      final assignedReplacement = MessageHistoryIdentity.assignIdentities([
        replacement,
      ]).single;
      final replacementIdentity = MessageHistoryIdentity.read(
        assignedReplacement,
      );
      final superseded = [
        for (final message in active.skip(targetIndex))
          MessageHistoryIdentity.markSuperseded(
            message,
            byTurnId: replacementIdentity.turnId,
          ),
      ];
      _messages.upsertMessageList(sessionId, [
        ...active.take(targetIndex),
        assignedReplacement,
        ...superseded,
      ]);
      _compactionSupersession.markTerminalSupersededAtOrAfterMessageRow(
        sessionId: sessionId,
        targetRowId: targetRowId,
        supersededByTurnId: replacementIdentity.turnId,
      );
      for (final attachment in assignedReplacement.attachments) {
        _db.execute(
          '''
          UPDATE user_attachments
          SET message_id = ?, status = 'attached'
          WHERE attachment_id = ? AND session_id = ?
            AND (status = 'staged' OR message_id = ?)
          ''',
          [
            replacementIdentity.messageId,
            attachment.id,
            sessionId,
            targetMessageId,
          ],
        );
        if (_db.updatedRows != 1) {
          SqliteTransaction.abort(null);
        }
      }
      final next = current + 1;
      _db.execute(
        'UPDATE sessions SET history_revision = ?, updated_at = ? WHERE session_id = ?',
        [next, _normalizeDateTime(DateTime.now()), sessionId],
      );
      return SoftRewindAdmissionCommit(
        historyRevision: next,
        replacementMessageId: replacementIdentity.messageId,
        replacementTurnId: replacementIdentity.turnId,
      );
    }, immediate: true);
  }

  static int _replayTargetIndex(
    List<Message> messages, {
    required String targetMessageId,
    required String targetTurnId,
    required String targetRequestId,
  }) {
    for (var index = messages.length - 1; index >= 0; index--) {
      final message = messages[index];
      if (!MessageHistoryIdentity.isRootUser(message)) continue;
      final identity = MessageHistoryIdentity.read(message);
      if (!identity.replayEligible ||
          identity.messageId != targetMessageId ||
          identity.turnId != targetTurnId ||
          identity.requestId != targetRequestId) {
        continue;
      }
      return index;
    }
    return -1;
  }

  /// Creates a child session and copies the active prefix through [targetTurnId]
  /// in one write transaction. Runtime work is not copied.
  SessionForkCommit commitFork({
    required String sourceSessionId,
    required String requestId,
    required String targetMessageId,
    required String targetTurnId,
  }) {
    if (sourceSessionId.isEmpty ||
        requestId.isEmpty ||
        targetMessageId.isEmpty ||
        targetTurnId.isEmpty) {
      return const SessionForkCommit(
        outcome: SessionForkOutcome.invalidRequest,
      );
    }

    const maxAttempts = 8;
    Object? lastError;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        return SqliteTransaction.run(_db, () {
          final existing = _db.select(
            '''
            SELECT session_id, parent_session_id,
                   forked_from_message_id, forked_from_turn_id
            FROM sessions
            WHERE fork_request_id = ?
            LIMIT 1
            ''',
            [requestId],
          );
          if (existing.isNotEmpty) {
            final row = existing.first;
            final matchesCommand =
                row['parent_session_id'] == sourceSessionId &&
                row['forked_from_message_id'] == targetMessageId &&
                row['forked_from_turn_id'] == targetTurnId;
            if (!matchesCommand) {
              SqliteTransaction.abort(
                const SessionForkCommit(
                  outcome: SessionForkOutcome.invalidRequest,
                ),
              );
            }
            final childId = row['session_id'] as String;
            return SessionForkCommit(
              outcome: SessionForkOutcome.alreadyExists,
              child: _sessions.getSession(childId),
            );
          }

          final parent = _sessions.getSession(sourceSessionId);
          if (parent == null) {
            SqliteTransaction.abort(
              const SessionForkCommit(
                outcome: SessionForkOutcome.sessionNotFound,
              ),
            );
          }

          final activePersisted = _messages.getPersistedMessages(
            sourceSessionId,
          );
          final active = activePersisted
              .map((entry) => entry.message)
              .toList(growable: false);
          final target = _findActive(
            active,
            messageId: targetMessageId,
            turnId: targetTurnId,
          );
          if (target == null) {
            final stored = _messages.getMessages(
              sourceSessionId,
              includeSuperseded: true,
            );
            final found = _findActive(
              stored,
              messageId: targetMessageId,
              turnId: targetTurnId,
              ignoreStatus: true,
            );
            SqliteTransaction.abort(
              SessionForkCommit(
                outcome: found == null
                    ? SessionForkOutcome.targetNotFound
                    : SessionForkOutcome.targetNotForkable,
              ),
            );
          }
          if (!SessionForkCopy.isForkableFinalAnswer(target)) {
            SqliteTransaction.abort(
              const SessionForkCommit(
                outcome: SessionForkOutcome.targetNotForkable,
              ),
            );
          }

          final prefix = SessionForkCopy.activePrefixThroughTurn(
            activeMessages: active,
            targetMessageId: targetMessageId,
            targetTurnId: targetTurnId,
          );
          if (prefix.isEmpty) {
            SqliteTransaction.abort(
              const SessionForkCommit(
                outcome: SessionForkOutcome.targetNotFound,
              ),
            );
          }
          final sourcePrefix = activePersisted
              .take(prefix.length)
              .toList(growable: false);

          final lineageId = parent.lineageId;
          final sequence = _nextForkSequence(lineageId);
          final baseTitle = SessionForkCopy.baseTitleOf(
            parent.lineageBaseTitle,
            parent.title,
          );
          final now = DateTime.now().toUtc();
          final child = SessionState(
            sessionId: const Uuid().v4(),
            model: parent.model,
            providerId: parent.providerId,
            thinkingMode: parent.thinkingMode,
            title: SessionForkCopy.forkTitle(sequence, baseTitle),
            titleStatus: SessionTitleStatus.finalized,
            workspaceId: parent.workspaceId,
            createdAt: now,
            updatedAt: now,
            // Fork creation is new sidebar activity even though the
            // materialized user rows preserve their historical timestamps.
            lastUserMessageAt: now,
            routeRevision: parent.routeRevision,
            routeUpdatedAt: parent.routeUpdatedAt,
            historyRevision: 0,
            lineageId: lineageId,
            parentSessionId: parent.sessionId,
            forkedFromMessageId: targetMessageId,
            forkedFromTurnId: targetTurnId,
            forkSequence: sequence,
            lineageBaseTitle: baseTitle,
            forkRequestId: requestId,
          );
          _sessions.saveSession(child);
          // A child takes its conversation's notification switch. An absent
          // parent value stays absent, which means on.
          final parentNotifications =
              _sessions.getSessionMetadata(parent.sessionId)?[
                notificationsEnabledMetadataKey
              ];
          if (parentNotifications != null) {
            _sessions.saveSessionMetadata(child.sessionId, {
              notificationsEnabledMetadataKey: parentNotifications,
            });
          }
          if (parent.lineageBaseTitle == null ||
              parent.lineageBaseTitle!.trim().isEmpty) {
            _db.execute(
              '''
              UPDATE sessions
              SET lineage_base_title = ?
              WHERE session_id = ?
                AND (lineage_base_title IS NULL OR TRIM(lineage_base_title) = '')
              ''',
              [baseTitle, parent.sessionId],
            );
          }
          final rewrittenPrefix = SessionForkCopy.rewritePrefix(prefix);
          final promotedAttachments = <String>[];
          try {
            _copyDurableMediaForFork(
              sourceSessionId: sourceSessionId,
              childSessionId: child.sessionId,
              copied: rewrittenPrefix,
            );
            final childRowIdBySourceRowId = <int, int>{};
            for (var index = 0; index < rewrittenPrefix.length; index++) {
              final copied = MessageHistoryIdentity.persist(
                _db,
                child.sessionId,
                _adoptForkAttachments(
                  childSessionId: child.sessionId,
                  message: _adoptForkPictureLinks(
                    sourceSessionId: sourceSessionId,
                    childSessionId: child.sessionId,
                    message: rewrittenPrefix[index],
                  ),
                  promotedAttachmentIds: promotedAttachments,
                ),
              );
              // persist also writes search-projection rows, so the
              // connection's last insert id is not this message row.
              childRowIdBySourceRowId[sourcePrefix[index].rowId] =
                  _db.select(
                        'SELECT id FROM messages WHERE session_id = ? AND message_id = ?',
                        [
                          child.sessionId,
                          MessageHistoryIdentity.read(copied).messageId,
                        ],
                      ).single['id']
                      as int;
            }
            _compactionBoundaries.cloneTerminalOperationsForFork(
              sourceSessionId: sourceSessionId,
              childSessionId: child.sessionId,
              childRowIdBySourceRowId: childRowIdBySourceRowId,
              sourcePrefixEndRowId: sourcePrefix.last.rowId,
              childHistoryRevision: child.historyRevision,
            );
            return SessionForkCommit(
              outcome: SessionForkOutcome.accepted,
              child: _sessions.getSession(child.sessionId),
            );
          } on Object {
            // Rows roll back with the transaction, but promoted bytes do not:
            // release only what this attempt created for the child.
            _discardChildForkBytes(
              childSessionId: child.sessionId,
              promotedAttachmentIds: promotedAttachments,
            );
            rethrow;
          }
        }, immediate: true);
      } on _ForkMediaUnavailable {
        return const SessionForkCommit(
          outcome: SessionForkOutcome.mediaUnavailable,
        );
      } on SqliteException catch (error) {
        lastError = error;
        if (_isLineageSequenceConflict(error)) {
          continue;
        }
        return const SessionForkCommit(outcome: SessionForkOutcome.failed);
      } catch (error) {
        lastError = error;
        return const SessionForkCommit(outcome: SessionForkOutcome.failed);
      }
    }
    if (lastError != null) {
      return const SessionForkCommit(outcome: SessionForkOutcome.failed);
    }
    return const SessionForkCommit(outcome: SessionForkOutcome.failed);
  }

  /// Gives the child its own copy of every durable tool image the prefix
  /// references, or fails the fork.
  ///
  /// A reference whose bytes still verify must be adopted by the child. A
  /// reference that no longer verifies is honestly unavailable legacy media and is
  /// copied as-is. Without a store nothing can be verified or adopted, so a
  /// reference-bearing prefix is refused instead of publishing a broken child.
  void _copyDurableMediaForFork({
    required String sourceSessionId,
    required String childSessionId,
    required List<Message> copied,
  }) {
    final store = _toolResultMediaStore?.call();
    for (final message in copied) {
      final media = PersistedToolImageMedia.readFromMetadata(message.metadata);
      if (media.isEmpty) continue;
      if (store == null) throw const _ForkMediaUnavailable();
      for (final ref in media) {
        if (store.readVerifiedSync(sessionId: sourceSessionId, media: ref) ==
            null) {
          continue;
        }
        final adopted = store.copyForForkSync(
          sourceSessionId: sourceSessionId,
          targetSessionId: childSessionId,
          media: ref,
        );
        if (!adopted) throw const _ForkMediaUnavailable();
      }
    }
  }

  /// Points a copied tool result's generated-picture link at a child-owned
  /// copy, as copied attachments get child-owned links.
  Message _adoptForkPictureLinks({
    required String sourceSessionId,
    required String childSessionId,
    required Message message,
  }) {
    final store = _toolResultMediaStore?.call();
    final result = message.toolResult;
    if (store == null || result == null) return message;
    var changed = false;
    String adopt(String text) {
      final adopted = store.adoptGeneratedLinksSync(
        sourceSessionId: sourceSessionId,
        targetSessionId: childSessionId,
        text: text,
      );
      if (adopted == null) throw const _ForkMediaUnavailable();
      changed = changed || adopted != text;
      return adopted;
    }

    final blocks = [
      for (final block in result.blocks)
        block is ToolTextBlock
            ? ToolTextBlock(text: adopt(block.text))
            : block,
    ];
    if (!changed) return message;
    final content = message.content;
    return message.copyWith(
      content: content == null ? null : adopt(content),
      toolResult: ToolExecutionResult(
        schemaVersion: result.schemaVersion,
        blocks: blocks,
        isError: result.isError,
        errorCode: result.errorCode,
      ),
    );
  }

  /// Rewrites copied user attachments to child-owned payloads.
  ///
  /// An attachment still marked available must be adopted by the child or the
  /// fork fails; one already recorded unavailable stays unavailable and promises
  /// no restoration.
  Message _adoptForkAttachments({
    required String childSessionId,
    required Message message,
    required List<String> promotedAttachmentIds,
  }) {
    if (message.attachments.isEmpty) return message;
    final store = _attachmentStore?.call();
    final messageId = MessageHistoryIdentity.read(message).messageId;
    final adopted = <UserAttachment>[];
    for (final attachment in message.attachments) {
      if (attachment.status == UserAttachmentStatus.unavailable) {
        adopted.add(attachment);
        continue;
      }
      if (store == null || messageId.isEmpty) {
        throw const _ForkMediaUnavailable();
      }
      final copy = store.adoptForForkSync(
        sessionId: childSessionId,
        messageId: messageId,
        attachment: attachment,
      );
      if (copy == null) throw const _ForkMediaUnavailable();
      promotedAttachmentIds.add(copy.id);
      adopted.add(copy);
    }
    return message.copyWith(attachments: adopted);
  }

  /// Releases only the files this attempt promoted for the child; database rows
  /// were already rolled back with the transaction.
  void _discardChildForkBytes({
    required String childSessionId,
    required List<String> promotedAttachmentIds,
  }) {
    try {
      _toolResultMediaStore?.call()?.deleteSessionSync(childSessionId);
    } on Object {
      // A refused cleanup leaves unreferenced bytes; nothing is published.
    }
    final store = _attachmentStore?.call();
    if (store == null) return;
    for (final id in promotedAttachmentIds) {
      try {
        store.discardPromotedForForkSync(id);
      } on Object {
        // Same: a later orphan sweep removes an undelivered payload.
      }
    }
  }

  int _nextForkSequence(String lineageId) {
    final row = _db.select(
      'SELECT MAX(fork_sequence) AS max_seq FROM sessions WHERE lineage_id = ?',
      [lineageId],
    );
    final current = (row.first['max_seq'] as num?)?.toInt() ?? 0;
    return current + 1;
  }

  static Message? _findActive(
    List<Message> messages, {
    required String messageId,
    required String turnId,
    bool ignoreStatus = false,
  }) {
    for (final message in messages) {
      final identity = MessageHistoryIdentity.read(message);
      if (identity.messageId != messageId || identity.turnId != turnId) {
        continue;
      }
      if (!ignoreStatus &&
          identity.historyStatus != MessageHistoryIdentity.active) {
        continue;
      }
      return message;
    }
    return null;
  }

  static bool _isLineageSequenceConflict(SqliteException error) {
    final text = error.message;
    return text.contains('idx_sessions_lineage_sequence') ||
        text.contains('UNIQUE constraint failed');
  }

  static String _normalizeDateTime(DateTime value) =>
      value.toUtc().toIso8601String();

  static String? _normalizeTimestampString(String? value) {
    if (value == null) {
      return null;
    }
    final parsed = DateTime.tryParse(value);
    if (parsed == null) {
      return null;
    }
    return _normalizeDateTime(parsed);
  }
}
