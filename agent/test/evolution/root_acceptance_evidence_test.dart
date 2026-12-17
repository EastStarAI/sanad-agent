import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_work_item_repository.dart';
import 'package:sanad_agent/evolution/db/root_acceptance_evidence.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/db/session_fork_copy.dart';
import 'package:test/test.dart';

void main() {
  const sessionId = 'accept-session';
  late AgentStateDatabase state;
  late SessionDB db;
  late AgentStateDatabase stateDb;
  late RootAcceptanceStore store;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    stateDb = state;
    db = SessionDB.fromState(state);
    store = const RootAcceptanceStore();
    state.db.execute(
      '''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES (?, ?, ?, ?)
      ''',
      [sessionId, 'model', '2026-09-14', '2026-09-14'],
    );
  });

  tearDown(() => state.dispose());

  Message root({
    String requestId = 'req-accept-1',
    String content = 'hello',
    String messageId = 'root-msg-1',
    String turnId = 'turn-root-1',
  }) => Message(
    role: MessageRole.user,
    content: content,
    metadata: {
      'request_id': requestId,
      'message_id': messageId,
      'turn_id': turnId,
      'input_kind': 'root_turn',
      'history_status': 'active',
    },
  );

  void insertWorkItem({
    required String workItemId,
    required String requestId,
    SessionWorkState state = SessionWorkState.queued,
    int attempt = 0,
  }) {
    SessionWorkItemRepository(stateDb).insertWorkItem(
      SessionWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        requestId: requestId,
        sequence: 1,
        attempt: attempt,
        state: state,
        createdAt: DateTime.utc(2026, 9, 14),
        updatedAt: DateTime.utc(2026, 9, 14),
      ),
    );
  }

  test('ordinary root writer persists immutable root_acceptance evidence', () {
    insertWorkItem(workItemId: 'work-1', requestId: 'req-accept-1');
    final commit = db.appendRootUserMessage(sessionId, root());
    expect(commit.inserted, isTrue);
    final evidence = RootAcceptanceEvidence.tryParse(
      commit.message.metadata?[RootAcceptanceEvidence.metadataKey],
    );
    expect(evidence, isNotNull);
    expect(evidence!.sessionId, sessionId);
    expect(evidence.requestId, 'req-accept-1');
    expect(evidence.messageId, MessageHistoryIdentity.read(commit.message).messageId);
    expect(evidence.turnId, 'turn-root-1');
    expect(evidence.source, RootAcceptanceSource.ordinary);
    expect(evidence.workItemId, 'work-1');
    expect(evidence.attempt, 0);
    expect(
      evidence.payloadDigest,
      RootAcceptanceEvidence.digestFor(
        content: 'hello',
        attachmentIds: const [],
      ),
    );
  });

  test('duplicate, conflict and expired dispositions are classified from evidence',
      () {
    insertWorkItem(workItemId: 'work-1', requestId: 'req-accept-1');
    final commit = db.appendRootUserMessage(sessionId, root());
    final evidence = RootAcceptanceEvidence.tryParse(
      commit.message.metadata?[RootAcceptanceEvidence.metadataKey],
    )!;

    final duplicate = store.classify(
      db: state.db,
      sessionId: sessionId,
      requestId: 'req-accept-1',
      incomingDigest: evidence.payloadDigest,
    );
    expect(duplicate.kind, RootAcceptanceClassificationKind.duplicateNoOp);
    expect(duplicate.code, 'duplicate_request');

    final conflict = store.classify(
      db: state.db,
      sessionId: sessionId,
      requestId: 'req-accept-1',
      incomingDigest: 'other-digest',
    );
    expect(conflict.kind, RootAcceptanceClassificationKind.conflict);
    expect(conflict.code, 'request_id_conflict');

    // Terminal work pruning deletes the work item, not root evidence.
    state.db.execute(
      "DELETE FROM session_work_items WHERE session_id = ?",
      [sessionId],
    );
    final afterPrune = store.classify(
      db: state.db,
      sessionId: sessionId,
      requestId: 'req-accept-1',
      incomingDigest: evidence.payloadDigest,
    );
    expect(afterPrune.kind, RootAcceptanceClassificationKind.duplicateNoOp);
  });

  test('corrupt or ambiguous evidence fails closed as expired', () {
    insertWorkItem(workItemId: 'work-1', requestId: 'req-corrupt');
    MessageHistoryIdentity.persist(
      state.db,
      sessionId,
      root(
        requestId: 'req-corrupt',
        content: 'corrupt',
        messageId: 'root-corrupt-1',
        turnId: 'turn-corrupt-1',
      ).copyWith(
        metadata: {
          ...root(
            requestId: 'req-corrupt',
            content: 'corrupt',
            messageId: 'root-corrupt-1',
            turnId: 'turn-corrupt-1',
          ).metadata!,
          RootAcceptanceEvidence.metadataKey: const {
            'version': 999,
            'source': 'ordinary',
          },
        },
      ),
    );
    final corrupt = store.classify(
      db: state.db,
      sessionId: sessionId,
      requestId: 'req-corrupt',
      incomingDigest: 'any-digest',
    );
    expect(corrupt.kind, RootAcceptanceClassificationKind.expired);
    expect(corrupt.code, 'acceptance_evidence_expired');

    insertWorkItem(workItemId: 'work-2', requestId: 'req-ambiguous');
    final first = db.appendRootUserMessage(
      sessionId,
      root(
        requestId: 'req-ambiguous',
        content: 'ambiguous',
        messageId: 'root-ambiguous-1',
        turnId: 'turn-ambiguous-1',
      ),
    );
    MessageHistoryIdentity.persist(
      state.db,
      sessionId,
      first.message.copyWith(
        metadata: {
          ...?first.message.metadata,
          'message_id': 'root-ambiguous-2',
          'turn_id': 'turn-ambiguous-2',
        },
      ),
    );
    final ambiguous = store.classify(
      db: state.db,
      sessionId: sessionId,
      requestId: 'req-ambiguous',
      incomingDigest: RootAcceptanceEvidence.tryParse(
        first.message.metadata?[RootAcceptanceEvidence.metadataKey],
      )!.payloadDigest,
    );
    expect(ambiguous.kind, RootAcceptanceClassificationKind.expired);
    expect(ambiguous.code, 'acceptance_evidence_expired');
  });

  test('legacy root without evidence is supported only while active work exists',
      () {
    insertWorkItem(workItemId: 'work-1', requestId: 'req-legacy');
    final commit = db.appendRootUserMessage(
      sessionId,
      Message(
        role: MessageRole.user,
        content: 'legacy',
        metadata: {
          'request_id': 'req-legacy',
          'message_id': 'legacy-msg-1',
          'turn_id': 'legacy-turn-1',
          'input_kind': 'root_turn',
          'history_status': 'active',
        },
      ),
    );
    // Strip evidence to simulate a pre-T6 row.
    final stripped = RootAcceptanceEvidence.strip(commit.message);
    db.replaceMessages(sessionId, [stripped]);

    final legacyDigest = RootAcceptanceEvidence.digestFor(
      content: 'legacy',
      attachmentIds: const [],
    );
    final supported = store.classify(
      db: state.db,
      sessionId: sessionId,
      requestId: 'req-legacy',
      incomingDigest: legacyDigest,
    );
    expect(supported.kind, RootAcceptanceClassificationKind.duplicateNoOp);

    state.db.execute(
      "DELETE FROM session_work_items WHERE session_id = ?",
      [sessionId],
    );
    final expired = store.classify(
      db: state.db,
      sessionId: sessionId,
      requestId: 'req-legacy',
      incomingDigest: legacyDigest,
    );
    expect(expired.kind, RootAcceptanceClassificationKind.expired);
    expect(expired.code, 'acceptance_evidence_expired');
  });

  test('fork copies strip acceptance evidence', () {
    final message = Message(
      role: MessageRole.user,
      content: 'hello',
      metadata: {
        'request_id': 'req-fork',
        'message_id': 'msg-fork',
        'turn_id': 'turn-fork',
        'input_kind': 'root_turn',
        'history_status': 'active',
        RootAcceptanceEvidence.metadataKey: RootAcceptanceEvidence(
          version: 1,
          sessionId: sessionId,
          messageId: 'msg-fork',
          turnId: 'turn-fork',
          requestId: 'req-fork',
          payloadDigest: 'digest',
          acceptanceId: 'acc-1',
          source: RootAcceptanceSource.ordinary,
        ).toMetadata(),
      },
    );
    final copied = SessionForkCopy.rewritePrefix([message]).single;
    expect(
      copied.metadata?.containsKey(RootAcceptanceEvidence.metadataKey),
      isFalse,
    );
  });

  test('replay replacement writes new acceptance evidence', () {
    insertWorkItem(workItemId: 'work-1', requestId: 'req-replay');
    final original = db.appendRootUserMessage(
      sessionId,
      root(
        requestId: 'req-replay',
        content: 'original',
        messageId: 'root-replay-1',
        turnId: 'turn-replay-1',
      ),
    );
    final revision = db.getSessionRecord(sessionId)!.historyRevision;
    final replay = db.commitSoftRewindAdmission(
      sessionId: sessionId,
      expectedHistoryRevision: revision,
      targetMessageId: 'root-replay-1',
      targetTurnId: 'turn-replay-1',
      targetRequestId: 'req-replay',
      replacement: Message(
        role: MessageRole.user,
        content: 'edited',
        metadata: {
          'request_id': 'req-replay-new',
          'message_id': 'root-replay-2',
          'turn_id': 'turn-replay-2',
          'input_kind': 'root_turn',
          'history_status': 'active',
        },
      ),
    );
    expect(replay, isNotNull);
    final persisted = db.getPersistedMessages(sessionId);
    final replacement = persisted.firstWhere(
      (entry) => MessageHistoryIdentity.read(entry.message).messageId == 'root-replay-2',
    );
    final evidence = RootAcceptanceEvidence.tryParse(
      replacement.message.metadata?[RootAcceptanceEvidence.metadataKey],
    );
    expect(evidence, isNotNull);
    expect(evidence!.messageId, 'root-replay-2');
    expect(evidence.acceptanceId, isNot(
      RootAcceptanceEvidence.tryParse(
        original.message.metadata?[RootAcceptanceEvidence.metadataKey],
      )!.acceptanceId,
    ));
  });

  test('recovery validation requires exact work-item and attempt binding', () {
    insertWorkItem(
      workItemId: 'work-1',
      requestId: 'req-recover',
      state: SessionWorkState.running,
      attempt: 0,
    );
    db.appendRootUserMessage(
      sessionId,
      root(
        requestId: 'req-recover',
        content: 'recover me',
        messageId: 'root-recover-1',
        turnId: 'turn-recover-1',
      ),
    );
    expect(
      RootAcceptanceStore.verifyForWorkItem(
        db: state.db,
        sessionId: sessionId,
        workItemId: 'work-1',
        requestId: 'req-recover',
        messageId: 'root-recover-1',
        turnId: 'turn-recover-1',
        attempt: 0,
      ),
      isTrue,
    );
    expect(
      RootAcceptanceStore.verifyForWorkItem(
        db: state.db,
        sessionId: sessionId,
        workItemId: 'work-other',
        requestId: 'req-recover',
        messageId: 'root-recover-1',
        turnId: 'turn-recover-1',
        attempt: 0,
      ),
      isFalse,
    );
    expect(
      RootAcceptanceStore.verifyForWorkItem(
        db: state.db,
        sessionId: sessionId,
        workItemId: 'work-1',
        requestId: 'req-recover',
        messageId: 'root-recover-1',
        turnId: 'turn-recover-1',
        attempt: 2,
      ),
      isFalse,
    );
  });
}
