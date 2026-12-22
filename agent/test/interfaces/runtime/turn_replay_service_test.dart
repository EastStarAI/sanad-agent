import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/runtime/turn_replay_service.dart';
import 'package:test/test.dart';

void main() {
  late AgentStateDatabase state;
  late SessionManager sessions;
  late PersistedRuntimeStateRepository runtime;
  late String sessionId;

  setUp(() async {
    await getIt.reset();
    SessionManager.resetForTesting();
    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    sessions = SessionManager();
    runtime = PersistedRuntimeStateRepository.fromState(state);
    sessionId = sessions.createSession('model').sessionId;
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
  });

  Message user(String requestId, String text) => Message(
    role: MessageRole.user,
    content: text,
    metadata: {'request_id': requestId},
  );

  test(
    'safe latest turn is resolved and soft-rewound at its user boundary',
    () {
      sessions.saveSessionHistory(sessionId, [
        user('request-1', 'first'),
        Message(role: MessageRole.assistant, content: 'first answer'),
        user('request-2', 'second'),
        Message(role: MessageRole.assistant, content: 'second answer'),
      ]);
      final service = TurnReplayService(
        sessionManager: sessions,
        persistedState: runtime,
      );

      final inspection = service.inspect(
        sessionId: sessionId,
        targetRequestId: 'request-2',
      );

      expect(inspection.canReplay, isTrue);
      expect(inspection.safety, TurnReplaySafety.safe);
      expect(inspection.requiresConfirmation, isFalse);
      final admission = service.admitReplacement(
        inspection: inspection,
        replacementRequestId: 'request-3',
        replacementText: 'second',
        action: 'retry',
      );
      expect(admission, isNotNull);
      expect(
        sessions.getMessages(sessionId).map((message) => message.content),
        ['first', 'first answer', 'second'],
      );
      expect(
        sessions
            .getMessages(sessionId, includeSuperseded: true)
            .map((message) => message.content),
        ['first', 'first answer', 'second', 'second answer', 'second'],
      );
    },
  );

  test(
    'pre-compaction target inside the retained tail replays and drops the compaction',
    () {
      sessions.saveSessionHistory(sessionId, [
        user('request-1', 'first'),
        Message(role: MessageRole.assistant, content: 'first answer'),
        user('request-2', 'second'),
        Message(role: MessageRole.assistant, content: 'second answer'),
        user('request-3', 'third'),
        Message(role: MessageRole.assistant, content: 'third answer'),
      ]);
      final rows = state.db.select(
        'SELECT id FROM messages WHERE session_id = ? ORDER BY id ASC',
        [sessionId],
      );
      _insertCompletedCompaction(
        state,
        sessionId: sessionId,
        sourceStartRowId: rows[0]['id'] as int,
        sourceEndRowId: rows[1]['id'] as int,
        tailStartRowId: rows[2]['id'] as int,
        tailEndRowId: rows[5]['id'] as int,
      );
      final boundaries = CompactionBoundaryRepository(
        state,
        SessionHistoryRevisionRepository(state),
      );
      final builder = ModelProjectionBuilder(
        sessions: sessions.db,
        boundaries: boundaries,
      );
      final stored = sessions.getMessages(sessionId);
      final target = stored[4];
      final service = TurnReplayService(
        sessionManager: sessions,
        persistedState: runtime,
      );

      final inspection = service.inspect(
        sessionId: sessionId,
        targetRequestId: 'request-3',
        targetMessageId: target.metadata?['message_id']?.toString(),
        targetTurnId: target.metadata?['turn_id']?.toString(),
        expectedHistoryRevision: 1,
      );
      expect(inspection.canReplay, isTrue);
      expect(inspection.targetMessageIndex, 4);

      final admission = service.admitReplacement(
        inspection: inspection,
        replacementRequestId: 'request-replace',
        replacementText: 'third edited',
        action: 'edit',
      );

      expect(admission, isNotNull);
      expect(admission!.historyRevision, 2);
      expect(
        sessions.getMessages(sessionId).map((message) => message.content),
        ['first', 'first answer', 'second', 'second answer', 'third edited'],
      );
      expect(
        sessions
            .getMessages(sessionId, includeSuperseded: true)
            .where(
              (message) => message.metadata?['history_status'] == 'superseded',
            )
            .map((message) => message.content),
        containsAll(['third', 'third answer']),
      );
      final retained = boundaries.findById('compaction-replay-guard');
      expect(retained, isNotNull);
      expect(retained!.status, CompactionStatus.completed);
      expect(retained.supersededByTurnId, isNotNull);
      expect(retained.internalSummary?.currentGoal, 'guard replay');
      expect(boundaries.listLifecycleForSession(sessionId), isEmpty);
      expect(boundaries.listCompletedForSession(sessionId), isEmpty);
      final projection = builder.buildForSession(sessionId);
      expect(projection.usesCompactionBoundary, isFalse);
      expect(
        projection.conversationMessages.map((message) => message.content),
        ['first', 'first answer', 'second', 'second answer', 'third edited'],
      );
    },
  );

  test(
    'pre-compaction target restores original summarized rows and drops the compaction',
    () {
      sessions.saveSessionHistory(sessionId, [
        user('request-1', 'first'),
        Message(role: MessageRole.assistant, content: 'first answer'),
        user('request-2', 'second'),
        Message(role: MessageRole.assistant, content: 'second answer'),
      ]);
      final rows = state.db.select(
        'SELECT id FROM messages WHERE session_id = ? ORDER BY id ASC',
        [sessionId],
      );
      _insertCompletedCompaction(
        state,
        sessionId: sessionId,
        sourceStartRowId: rows[0]['id'] as int,
        sourceEndRowId: rows[1]['id'] as int,
        tailStartRowId: rows[2]['id'] as int,
        tailEndRowId: rows[3]['id'] as int,
      );
      final boundaries = CompactionBoundaryRepository(
        state,
        SessionHistoryRevisionRepository(state),
      );
      final builder = ModelProjectionBuilder(
        sessions: sessions.db,
        boundaries: boundaries,
      );
      final stored = sessions.getMessages(sessionId);
      final target = stored[2];
      final service = TurnReplayService(
        sessionManager: sessions,
        persistedState: runtime,
      );

      final inspection = service.inspect(
        sessionId: sessionId,
        targetRequestId: 'request-2',
        targetMessageId: target.metadata?['message_id']?.toString(),
        targetTurnId: target.metadata?['turn_id']?.toString(),
        expectedHistoryRevision: 1,
      );
      expect(inspection.canReplay, isTrue);
      final admission = service.admitReplacement(
        inspection: inspection,
        replacementRequestId: 'request-replace',
        replacementText: 'second edited',
        action: 'edit',
      );

      expect(admission, isNotNull);
      expect(
        sessions.getMessages(sessionId).map((message) => message.content),
        ['first', 'first answer', 'second edited'],
      );
      final retained = boundaries.findById('compaction-replay-guard');
      expect(retained, isNotNull);
      expect(retained!.status, CompactionStatus.completed);
      expect(retained.supersededByTurnId, isNotNull);
      expect(retained.internalSummary?.currentGoal, 'guard replay');
      expect(boundaries.listLifecycleForSession(sessionId), isEmpty);
      expect(boundaries.listCompletedForSession(sessionId), isEmpty);
      final projection = builder.buildForSession(sessionId);
      expect(projection.usesCompactionBoundary, isFalse);
      expect(
        projection.conversationMessages.map((message) => message.content),
        ['first', 'first answer', 'second edited'],
      );
    },
  );

  test('compaction preceding the replay target stays applied', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-1', 'first'),
      Message(role: MessageRole.assistant, content: 'first answer'),
      user('request-2', 'second'),
      Message(role: MessageRole.assistant, content: 'second answer'),
      user('request-3', 'third'),
      Message(role: MessageRole.assistant, content: 'third answer'),
    ]);
    final rows = state.db.select(
      'SELECT id FROM messages WHERE session_id = ? ORDER BY id ASC',
      [sessionId],
    );
    _insertCompletedCompaction(
      state,
      sessionId: sessionId,
      sourceStartRowId: rows[0]['id'] as int,
      sourceEndRowId: rows[1]['id'] as int,
      tailStartRowId: rows[2]['id'] as int,
      tailEndRowId: rows[3]['id'] as int,
    );
    final boundaries = CompactionBoundaryRepository(
      state,
      SessionHistoryRevisionRepository(state),
    );
    final builder = ModelProjectionBuilder(
      sessions: sessions.db,
      boundaries: boundaries,
    );
    final stored = sessions.getMessages(sessionId);
    final target = stored[4];
    final service = TurnReplayService(
      sessionManager: sessions,
      persistedState: runtime,
    );

    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-3',
      targetMessageId: target.metadata?['message_id']?.toString(),
      targetTurnId: target.metadata?['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );
    expect(inspection.canReplay, isTrue);
    final admission = service.admitReplacement(
      inspection: inspection,
      replacementRequestId: 'request-replace',
      replacementText: 'third edited',
      action: 'edit',
    );

    expect(admission, isNotNull);
    expect(
      state.db.select(
        'SELECT compaction_id FROM session_compaction_operations WHERE session_id = ?',
        [sessionId],
      ),
      hasLength(1),
    );
    final projection = builder.buildForSession(sessionId);
    expect(projection.usesCompactionBoundary, isTrue);
    expect(
      projection.conversationMessages
          .skip(1)
          .map((message) => message.content),
      ['second', 'second answer', 'third edited'],
    );
  });

  test('older root turn replays and supersedes every later active row', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-1', 'first'),
      Message(role: MessageRole.assistant, content: 'first answer'),
      user('request-2', 'second'),
    ]);
    final stored = sessions.getMessages(sessionId);
    final service = TurnReplayService(
      sessionManager: sessions,
      persistedState: runtime,
    );

    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-1',
      targetMessageId: stored.first.metadata?['message_id']?.toString(),
      targetTurnId: stored.first.metadata?['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );

    expect(inspection.canReplay, isTrue);
    expect(inspection.targetMessageIndex, 0);
    expect(inspection.requiresConfirmation, isFalse);
    final admission = service.admitReplacement(
      inspection: inspection,
      replacementRequestId: 'request-3',
      replacementText: 'first edited',
      action: 'edit',
    );
    expect(admission, isNotNull);
    expect(admission!.historyRevision, 2);
    final active = sessions.getMessages(sessionId);
    expect(active.map((message) => message.content), ['first edited']);
    expect(active.single.metadata?['request_id'], 'request-3');
    final all = sessions.getMessages(sessionId, includeSuperseded: true);
    expect(all, hasLength(4));
    expect(
      all
          .where((message) => message.metadata?['history_status'] == 'superseded')
          .map((message) => message.content),
      containsAll(['first', 'first answer', 'second']),
    );
  });

  test('replaying an earlier root in a shared batch turn keeps its earlier sibling', () {
    Message root(String requestId, String messageId, String content) => Message(
      role: MessageRole.user,
      content: content,
      metadata: {
        'request_id': requestId,
        'message_id': messageId,
        'turn_id': 'turn-shared',
      },
    );
    sessions.saveSessionHistory(sessionId, [
      root('request-1', 'msg-1', 'first'),
      root('request-2', 'msg-2', 'second'),
      Message(role: MessageRole.assistant, content: 'batch answer'),
    ]);
    final service = TurnReplayService(
      sessionManager: sessions,
      persistedState: runtime,
    );

    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-2',
      targetMessageId: 'msg-2',
      targetTurnId: 'turn-shared',
      expectedHistoryRevision: 1,
    );
    expect(inspection.canReplay, isTrue);
    expect(inspection.targetMessageIndex, 1);
    final admission = service.admitReplacement(
      inspection: inspection,
      replacementRequestId: 'request-3',
      replacementText: 'second edited',
      action: 'edit',
    );

    expect(admission, isNotNull);
    expect(
      sessions.getMessages(sessionId).map((message) => message.content),
      ['first', 'second edited'],
    );
    expect(
      sessions
          .getMessages(sessionId, includeSuperseded: true)
          .singleWhere((message) => message.content == 'first')
          .metadata?['history_status'],
      isNot('superseded'),
    );
  });

  test('replaying the first root in a shared batch turn drops its later sibling', () {
    Message root(String requestId, String messageId, String content) => Message(
      role: MessageRole.user,
      content: content,
      metadata: {
        'request_id': requestId,
        'message_id': messageId,
        'turn_id': 'turn-shared',
      },
    );
    sessions.saveSessionHistory(sessionId, [
      root('request-1', 'msg-1', 'first'),
      root('request-2', 'msg-2', 'second'),
      Message(role: MessageRole.assistant, content: 'batch answer'),
    ]);
    final service = TurnReplayService(
      sessionManager: sessions,
      persistedState: runtime,
    );

    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-1',
      targetMessageId: 'msg-1',
      targetTurnId: 'turn-shared',
      expectedHistoryRevision: 1,
    );
    expect(inspection.canReplay, isTrue);
    expect(inspection.targetMessageIndex, 0);
    final admission = service.admitReplacement(
      inspection: inspection,
      replacementRequestId: 'request-3',
      replacementText: 'first edited',
      action: 'edit',
    );

    expect(admission, isNotNull);
    expect(
      sessions.getMessages(sessionId).map((message) => message.content),
      ['first edited'],
    );
  });

  test('mismatched target message identity is not replayable', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-1', 'first'),
      Message(role: MessageRole.assistant, content: 'first answer'),
      user('request-2', 'second'),
    ]);
    final stored = sessions.getMessages(sessionId);
    final service = TurnReplayService(
      sessionManager: sessions,
      persistedState: runtime,
    );

    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-1',
      targetMessageId: stored.last.metadata?['message_id']?.toString(),
      targetTurnId: stored.first.metadata?['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );

    expect(inspection.failure, TurnReplayInspectionFailure.targetNotFound);
    expect(
      service.admitReplacement(
        inspection: inspection,
        replacementRequestId: 'request-3',
        replacementText: 'must not land',
        action: 'retry',
      ),
      isNull,
    );
    expect(sessions.getMessages(sessionId), hasLength(3));
    expect(sessions.getSession(sessionId)!.historyRevision, 1);
  });

  test('in-transaction revalidation rejects a superseded exact row', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-1', 'first'),
      Message(role: MessageRole.assistant, content: 'first answer'),
    ]);
    final original = sessions.getMessages(sessionId);
    final first = sessions.commitSoftRewindAdmission(
      sessionId: sessionId,
      expectedHistoryRevision: 1,
      targetMessageId: original.first.metadata?['message_id']?.toString() ?? '',
      targetTurnId: original.first.metadata?['turn_id']?.toString() ?? '',
      targetRequestId: 'request-1',
      replacement: user('request-2', 'replacement'),
    );
    expect(first, isNotNull);
    final active = sessions.getMessages(sessionId);
    expect(active.single.content, 'replacement');

    final replay = sessions.commitSoftRewindAdmission(
      sessionId: sessionId,
      expectedHistoryRevision: first!.historyRevision,
      targetMessageId: original.first.metadata?['message_id']?.toString() ?? '',
      targetTurnId: original.first.metadata?['turn_id']?.toString() ?? '',
      targetRequestId: 'request-1',
      replacement: user('request-3', 'must not land'),
    );

    expect(replay, isNull);
    expect(
      sessions.getSession(sessionId)!.historyRevision,
      first.historyRevision,
    );
    expect(sessions.getMessages(sessionId).single.content, 'replacement');
  });

  test('unsafe tool metadata requires confirmation', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-tool', 'change the file'),
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(id: 'tool-1', name: 'file_edit', arguments: const {}),
        ],
      ),
      Message(role: MessageRole.tool, toolCallId: 'tool-1', content: 'done'),
    ]);
    final now = DateTime.now().toUtc();
    runtime.workItems.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-1',
        sessionId: sessionId,
        requestId: 'request-tool',
        sequence: 1,
        attempt: 0,
        state: SessionWorkState.completed,
        continuationMetadata: const {
          'tool_replay_safety': {'tool-1': false},
        },
        createdAt: now,
        updatedAt: now,
      ),
    );
    final service = TurnReplayService(
      sessionManager: sessions,
      persistedState: runtime,
    );

    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-tool',
    );

    expect(inspection.safety, TurnReplaySafety.unsafe);
    expect(inspection.requiresConfirmation, isTrue);
  });

  test('pending steers are not replay targets', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-1', 'root'),
      Message(role: MessageRole.assistant, content: 'working'),
    ]);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'steer-pending',
      runId: 'run-1',
      generation: 1,
      text: 'nudge',
      receivedAt: DateTime.utc(2026, 8, 30),
    );
    final service = TurnReplayService(
      sessionManager: sessions,
      persistedState: runtime,
    );

    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'steer-pending',
      targetMessageId: 'missing-message',
      targetTurnId: 'missing-turn',
      expectedHistoryRevision: 1,
    );
    expect(
      inspection.failure,
      TurnReplayInspectionFailure.targetNotReplayableInput,
    );
    expect(sessions.getMessages(sessionId), hasLength(2));
    expect(sessions.getSession(sessionId)!.historyRevision, 1);
  });

  test('steer user records are not replay targets', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-1', 'root'),
      Message(role: MessageRole.assistant, content: 'working'),
      Message(
        role: MessageRole.user,
        content: 'nudge',
        metadata: const {'steer': true, 'request_id': 'steer-1'},
      ),
    ]);
    final stored = sessions.getMessages(sessionId);
    final root = stored.first;
    final service = TurnReplayService(sessionManager: sessions);

    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'steer-1',
      targetMessageId: stored.last.metadata?['message_id']?.toString(),
      targetTurnId: stored.last.metadata?['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );
    expect(
      inspection.failure,
      TurnReplayInspectionFailure.targetNotReplayableInput,
    );
    expect(sessions.getMessages(sessionId), hasLength(3));

    final rootInspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-1',
      targetMessageId: root.metadata?['message_id']?.toString(),
      targetTurnId: root.metadata?['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );
    expect(rootInspection.canReplay, isTrue);
    expect(rootInspection.containsSteers, isTrue);

    final admission = service.admitReplacement(
      inspection: rootInspection,
      replacementRequestId: 'request-2',
      replacementText: 'root',
      action: 'retry',
    );
    expect(admission, isNotNull);
    final active = sessions.getMessages(sessionId);
    expect(active, hasLength(1));
    expect(active.single.content, 'root');
    expect(active.single.metadata?['request_id'], 'request-2');
    expect(active.any(MessageHistoryIdentity.isSteer), isFalse);
    final storedAll = sessions.getMessages(sessionId, includeSuperseded: true);
    expect(storedAll.where(MessageHistoryIdentity.isSteer), isNotEmpty);
    expect(
      storedAll
          .where(MessageHistoryIdentity.isSteer)
          .every(
            (message) => message.metadata?['history_status'] == 'superseded',
          ),
      isTrue,
    );
  });

  test('admitReplacement is atomic and keeps superseded rows', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-1', 'first'),
      Message(role: MessageRole.assistant, content: 'first answer'),
    ]);
    final stored = sessions.getMessages(sessionId);
    final service = TurnReplayService(sessionManager: sessions);
    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-1',
      targetMessageId: stored.first.metadata?['message_id']?.toString(),
      targetTurnId: stored.first.metadata?['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );
    final admission = service.admitReplacement(
      inspection: inspection,
      replacementRequestId: 'request-2',
      replacementText: 'retry first',
      action: 'retry',
    );
    expect(admission, isNotNull);
    expect(admission!.historyRevision, 2);
    expect(sessions.getSession(sessionId)!.historyRevision, 2);
    final active = sessions.getMessages(sessionId);
    expect(active, hasLength(1));
    expect(active.single.content, 'retry first');
    expect(active.single.metadata?['request_id'], 'request-2');
    expect(
      active.single.metadata?['message_id'],
      isNot(stored.first.metadata?['message_id']),
    );
    expect(
      active.single.metadata?['turn_id'],
      isNot(stored.first.metadata?['turn_id']),
    );
    expect(
      sessions.getMessages(sessionId, includeSuperseded: true),
      hasLength(3),
    );
    expect(
      sessions
          .getMessages(sessionId, includeSuperseded: true)
          .where(
            (message) =>
                message.metadata?['history_status'] == 'superseded' &&
                message.content == 'first',
          ),
      isNotEmpty,
    );

    final stale = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-2',
      targetMessageId: active.single.metadata?['message_id']?.toString(),
      targetTurnId: active.single.metadata?['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );
    expect(stale.failure, TurnReplayInspectionFailure.historyRevisionMismatch);
  });

  test('missing tool safety metadata is fail-closed as unknown', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-tool', 'use a tool'),
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(id: 'tool-1', name: 'unknown', arguments: const {}),
        ],
      ),
    ]);
    final service = TurnReplayService(
      sessionManager: sessions,
      persistedState: runtime,
    );

    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-tool',
    );

    expect(inspection.safety, TurnReplaySafety.unknown);
    expect(inspection.requiresConfirmation, isTrue);
  });

  test('embedded steer_messages require steer-drop confirmation', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-root', 'please wait'),
      Message(
        role: MessageRole.tool,
        content: 'result',
        toolCallId: 'call-1',
        metadata: const {
          'steer_messages': [
            {'text': 'keep going', 'request_id': 'steer-1'},
          ],
        },
      ),
    ]);
    final stored = sessions.getMessages(sessionId);
    final inspection = TurnReplayService(sessionManager: sessions).inspect(
      sessionId: sessionId,
      targetRequestId: 'request-root',
      targetMessageId: stored.first.metadata?['message_id']?.toString(),
      targetTurnId: stored.first.metadata?['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );
    expect(inspection.canReplay, isTrue);
    expect(inspection.containsSteers, isTrue);
  });

  test('embedded steer identity is rejected as non-replayable input', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-root', 'please wait'),
      Message(
        role: MessageRole.tool,
        content: 'result',
        toolCallId: 'call-1',
        metadata: const {
          'steer_messages': [
            {'text': 'keep going', 'request_id': 'steer-1'},
          ],
        },
      ),
    ]);
    final stored = sessions.getMessages(sessionId);
    final steer = Map<String, dynamic>.from(
      (stored.last.metadata?['steer_messages'] as List).single as Map,
    );

    final inspection = TurnReplayService(sessionManager: sessions).inspect(
      sessionId: sessionId,
      targetRequestId: 'steer-1',
      targetMessageId: steer['message_id']?.toString(),
      targetTurnId: steer['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );

    expect(
      inspection.failure,
      TurnReplayInspectionFailure.targetNotReplayableInput,
    );
    expect(sessions.getSession(sessionId)!.historyRevision, 1);
    expect(sessions.getMessages(sessionId), hasLength(2));
  });

  test('CAS mismatch rolls back and keeps the original turn active', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-1', 'keep me'),
      Message(role: MessageRole.assistant, content: 'answer'),
    ]);
    final original = sessions.getMessages(sessionId);
    final rejected = sessions.commitSoftRewindAdmission(
      sessionId: sessionId,
      expectedHistoryRevision: 99,
      targetMessageId: original.first.metadata?['message_id']?.toString() ?? '',
      targetTurnId: original.first.metadata?['turn_id']?.toString() ?? '',
      targetRequestId: 'request-1',
      replacement: user('request-2', 'should not land'),
    );
    expect(rejected, isNull);
    expect(sessions.getSession(sessionId)!.historyRevision, 1);
    final stillActive = sessions.getMessages(sessionId);
    expect(stillActive, hasLength(2));
    expect(stillActive.first.content, 'keep me');
    expect(
      stillActive.first.metadata?['message_id'],
      original.first.metadata?['message_id'],
    );
  });

  test('mutation failure rolls back replacement and supersession', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-1', 'keep me'),
      Message(role: MessageRole.assistant, content: 'answer'),
    ]);
    final original = sessions.getMessages(sessionId);
    final service = TurnReplayService(sessionManager: sessions);
    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-1',
      targetMessageId: original.first.metadata?['message_id']?.toString(),
      targetTurnId: original.first.metadata?['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );
    state.db.execute('''
      CREATE TRIGGER reject_replay_supersession
      BEFORE UPDATE OF history_status ON messages
      WHEN NEW.history_status = 'superseded'
      BEGIN
        SELECT RAISE(ABORT, 'forced replay rollback');
      END;
    ''');

    expect(
      () => service.admitReplacement(
        inspection: inspection,
        replacementRequestId: 'request-2',
        replacementText: 'must roll back',
        action: 'retry',
      ),
      throwsA(anything),
    );

    expect(sessions.getSession(sessionId)!.historyRevision, 1);
    final active = sessions.getMessages(sessionId);
    expect(active.map((message) => message.content), ['keep me', 'answer']);
    expect(
      sessions.getMessages(sessionId, includeSuperseded: true),
      hasLength(2),
    );
  });

  test('in-transaction revalidation keeps a newer root active', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-1', 'first'),
      Message(role: MessageRole.assistant, content: 'first answer'),
    ]);
    final stored = sessions.getMessages(sessionId);
    final service = TurnReplayService(sessionManager: sessions);
    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-1',
      targetMessageId: stored.first.metadata?['message_id']?.toString(),
      targetTurnId: stored.first.metadata?['turn_id']?.toString(),
      expectedHistoryRevision: 1,
    );
    expect(inspection.canReplay, isTrue);
    sessions.saveSessionHistory(sessionId, [
      ...sessions.getMessages(sessionId),
      user('request-2', 'newer'),
    ]);
    expect(
      service.admitReplacement(
        inspection: inspection,
        replacementRequestId: 'request-3',
        replacementText: 'should not land',
        action: 'retry',
      ),
      isNull,
    );
    expect(sessions.getSession(sessionId)!.historyRevision, 2);
    expect(sessions.getMessages(sessionId).map((message) => message.content), [
      'first',
      'first answer',
      'newer',
    ]);
  });

  test('unsafe tools that precede a steer still require confirmation', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-root', 'change the file then wait'),
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(id: 'tool-1', name: 'file_edit', arguments: const {}),
        ],
      ),
      Message(role: MessageRole.tool, toolCallId: 'tool-1', content: 'done'),
      Message(
        role: MessageRole.user,
        content: 'nudge',
        metadata: const {'steer': true, 'request_id': 'steer-1'},
      ),
    ]);
    final now = DateTime.now().toUtc();
    runtime.workItems.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-root',
        sessionId: sessionId,
        requestId: 'request-root',
        sequence: 1,
        attempt: 0,
        state: SessionWorkState.completed,
        continuationMetadata: const {
          'tool_replay_safety': {'tool-1': false},
        },
        createdAt: now,
        updatedAt: now,
      ),
    );
    final stored = sessions.getMessages(sessionId);
    final inspection =
        TurnReplayService(
          sessionManager: sessions,
          persistedState: runtime,
        ).inspect(
          sessionId: sessionId,
          targetRequestId: 'request-root',
          targetMessageId: stored.first.metadata?['message_id']?.toString(),
          targetTurnId: stored.first.metadata?['turn_id']?.toString(),
          expectedHistoryRevision: 1,
        );
    expect(inspection.canReplay, isTrue);
    expect(inspection.containsSteers, isTrue);
    expect(inspection.safety, TurnReplaySafety.unsafe);
    expect(inspection.requiresConfirmation, isTrue);
  });

  test(
    'root user turn with empty content but attachments is replay-eligible',
    () {
      final attachment = UserAttachment(
        id: 'att-1',
        mediaId: 'med-1',
        safeName: 'photo.png',
        mimeType: 'image/png',
        sizeBytes: 100,
        sha256: 'a' * 64,
        kind: UserAttachmentKind.image,
        agentLocalReference: 'rel/photo.png',
      );
      sessions.saveSessionHistory(sessionId, [
        Message(
          role: MessageRole.user,
          content: '',
          attachments: [attachment],
          metadata: const {'request_id': 'root-empty-att'},
        ),
      ]);
      final service = TurnReplayService(
        sessionManager: sessions,
        persistedState: runtime,
      );

      final inspection = service.inspect(
        sessionId: sessionId,
        targetRequestId: 'root-empty-att',
      );

      expect(inspection.canReplay, isTrue);
      expect(inspection.failure, isNull);
      expect(inspection.originalMessage, '');
    },
  );

  test(
    'admitReplacement preserves attachments and commits them in transaction',
    () {
      final attachment = UserAttachment(
        id: 'att-1',
        mediaId: 'med-1',
        safeName: 'photo.png',
        mimeType: 'image/png',
        sizeBytes: 100,
        sha256: 'a' * 64,
        kind: UserAttachmentKind.image,
        agentLocalReference: 'rel/photo.png',
      );
      sessions.saveSessionHistory(sessionId, [
        Message(
          role: MessageRole.user,
          content: 'inspect this',
          attachments: [attachment],
          metadata: const {'request_id': 'root-with-att'},
        ),
        Message(role: MessageRole.assistant, content: 'done'),
      ]);
      final initialMessage = sessions.getMessages(sessionId).first;
      state.db.execute(
        '''
      INSERT INTO user_attachments (
        attachment_id, media_id, session_id, admission_id, message_id,
        status, safe_name, mime_type, byte_size, sha256, kind,
        relative_path, created_at
      ) VALUES (?, ?, ?, ?, ?, 'attached', ?, ?, ?, ?, 'image', ?, ?)
      ''',
        [
          'att-1',
          'med-1',
          sessionId,
          'root-with-att',
          initialMessage.metadata?['message_id'],
          'photo.png',
          'image/png',
          100,
          'a' * 64,
          'rel/photo.png',
          DateTime.now().toIso8601String(),
        ],
      );

      final service = TurnReplayService(
        sessionManager: sessions,
        persistedState: runtime,
      );

      final inspection = service.inspect(
        sessionId: sessionId,
        targetRequestId: 'root-with-att',
      );
      expect(inspection.canReplay, isTrue);
      final admission = service.admitReplacement(
        inspection: inspection,
        replacementRequestId: 'cmd-rep-1',
        replacementText: 'retry this',
        action: 'retry',
        attachments: [attachment],
      );
      expect(admission, isNotNull);
      final active = sessions.getMessages(sessionId);
      expect(active, hasLength(1));
      expect(active.single.attachments, hasLength(1));
      expect(active.single.attachments.single.id, 'att-1');
    },
  );

  test(
    'commitSoftRewindAdmission with unowned attachment rolls back and preserves history',
    () {
      final originalMessage = Message(
        role: MessageRole.user,
        content: 'original message',
        metadata: const {
          'request_id': 'root-unowned-att',
          'message_id': 'msg-orig-1',
          'turn_id': 'turn-orig-1',
        },
      );
      sessions.saveSessionHistory(sessionId, [
        originalMessage,
        Message(role: MessageRole.assistant, content: 'done'),
      ]);

      final foreignAttachment = UserAttachment(
        id: 'att-foreign',
        mediaId: 'med-foreign',
        safeName: 'foreign.png',
        mimeType: 'image/png',
        sizeBytes: 100,
        sha256: 'b' * 64,
        kind: UserAttachmentKind.image,
        agentLocalReference: 'rel/foreign.png',
      );

      final rejected = sessions.commitSoftRewindAdmission(
        sessionId: sessionId,
        expectedHistoryRevision: 1,
        targetMessageId: 'msg-orig-1',
        targetTurnId: 'turn-orig-1',
        targetRequestId: 'root-unowned-att',
        replacement: Message(
          role: MessageRole.user,
          content: 'replacement text',
          attachments: [foreignAttachment],
          metadata: const {
            'request_id': 'cmd-foreign-1',
            'input_kind': MessageHistoryIdentity.rootTurn,
            'history_status': MessageHistoryIdentity.active,
          },
        ),
      );

      expect(rejected, isNull);
      expect(sessions.getSession(sessionId)!.historyRevision, 1);
      final active = sessions.getMessages(sessionId);
      expect(active, hasLength(2));
      expect(active.first.content, 'original message');
      expect(active.first.metadata?['message_id'], 'msg-orig-1');
    },
  );

  test('a failed_turn row is not a replay root and latest-root replay '
      'soft-rewinds and supersedes it', () {
    sessions.saveSessionHistory(sessionId, [
      user('request-failed', 'retry this prompt'),
      Message(
        role: MessageRole.assistant,
        content: 'The API key is invalid.',
        metadata: {
          'display_kind': 'failed_turn',
          'request_id': 'request-failed',
          'reason': 'auth',
          'retryable': false,
        },
      ),
    ]);
    final stored = sessions.getMessages(sessionId);
    final root = stored.first;
    final failedRow = stored.last;
    expect(MessageHistoryIdentity.isDisplayOnlyFailedTurn(failedRow), isTrue);
    expect(MessageHistoryIdentity.isRootUser(failedRow), isFalse);
    expect(MessageHistoryIdentity.read(failedRow).replayEligible, isFalse);
    final service = TurnReplayService(
      sessionManager: sessions,
      persistedState: runtime,
    );

    final inspection = service.inspect(
      sessionId: sessionId,
      targetRequestId: 'request-failed',
      targetMessageId: root.metadata?['message_id']?.toString(),
      targetTurnId: root.metadata?['turn_id']?.toString(),
    );
    expect(inspection.canReplay, isTrue);
    final admission = service.admitReplacement(
      inspection: inspection,
      replacementRequestId: 'request-retry',
      replacementText: 'retry this prompt',
      action: 'retry',
    );
    expect(admission, isNotNull);
    final active = sessions.getMessages(sessionId);
    expect(active.map((message) => message.content), ['retry this prompt']);
    expect(
      active.where(
        (message) => message.metadata?['display_kind'] == 'failed_turn',
      ),
      isEmpty,
    );
    final superseded = sessions
        .getMessages(sessionId, includeSuperseded: true)
        .where(
          (message) =>
              message.metadata?['display_kind'] == 'failed_turn' &&
              message.metadata?['history_status'] ==
                  MessageHistoryIdentity.superseded,
        );
    expect(superseded, hasLength(1));
  });

  test(
    'first-class steered and promoted root rows are replayable root targets',
    () {
      for (final entry in const <(String, Map<String, dynamic>)>[
        ('steered', {'request_id': 'steer-1'}),
        ('promoted', {'request_id': 'steer-2', 'delivery_mode': 'user_row'}),
      ]) {
        final label = entry.$1;
        final targetSession = sessions.createSession('model').sessionId;
        sessions.saveSessionHistory(targetSession, [
          user('root-$label', 'root'),
          Message(role: MessageRole.assistant, content: 'root answer'),
          Message(
            role: MessageRole.user,
            content: label,
            metadata: {...entry.$2, 'input_kind': 'root_turn'},
          ),
        ]);
        final stored = sessions.getMessages(targetSession).last;
        final service = TurnReplayService(
          sessionManager: sessions,
          persistedState: runtime,
        );

        final inspection = service.inspect(
          sessionId: targetSession,
          targetRequestId: entry.$2['request_id'] as String,
          targetMessageId: stored.metadata?['message_id']?.toString(),
          targetTurnId: stored.metadata?['turn_id']?.toString(),
          expectedHistoryRevision: sessions
              .getSession(targetSession)!
              .historyRevision,
        );

        expect(inspection.canReplay, isTrue, reason: label);
        expect(inspection.safety, TurnReplaySafety.safe, reason: label);
        expect(inspection.containsSteers, isFalse, reason: label);
        final identity = MessageHistoryIdentity.read(stored);
        expect(
          identity.inputKind,
          MessageHistoryIdentity.rootTurn,
          reason: label,
        );
        expect(identity.replayEligible, isTrue, reason: label);
      }
    },
  );
}

void _insertCompletedCompaction(
  AgentStateDatabase state, {
  required String sessionId,
  required int sourceStartRowId,
  required int sourceEndRowId,
  required int tailStartRowId,
  required int tailEndRowId,
}) {
  state.db.execute(
    '''
    INSERT INTO session_compaction_operations (
      compaction_id, session_id, trigger, status,
      source_history_revision,
      source_start_message_id, source_end_message_id,
      tail_start_message_id, tail_end_message_id,
      provider_instance_id, model_id, template_id, protocol,
      normalized_base_url, config_revision, credential_revision,
      context_window_tokens, effective_input_budget_tokens,
      auto_threshold_tokens, estimated_request_tokens_before,
      estimated_request_tokens_after, retained_tail_tokens,
      internal_summary_json, started_at, completed_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''',
    [
      'compaction-replay-guard',
      sessionId,
      'manual',
      'completed',
      1,
      sourceStartRowId,
      sourceEndRowId,
      tailStartRowId,
      tailEndRowId,
      'provider',
      'model',
      'template',
      'test',
      'https://example.invalid',
      1,
      1,
      1000,
      900,
      800,
      700,
      200,
      100,
      '{"currentGoal":"guard replay"}',
      '2026-08-31T00:00:00Z',
      '2026-08-31T00:00:01Z',
    ],
  );
}
