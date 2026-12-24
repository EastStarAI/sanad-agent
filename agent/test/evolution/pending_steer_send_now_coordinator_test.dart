import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/pending_steer_send_now_coordinator.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'package:test/test.dart';

void main() {
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late PendingSteerSendNowCoordinator coordinator;

  setUp(() {
    state = AgentStateDatabase.inMemory();
    runtime = PersistedRuntimeStateRepository(state.db);
    coordinator = PendingSteerSendNowCoordinator(
      state: state,
      pendingInputs: runtime.pendingInputs,
      workItems: runtime.workItems,
      executionState: runtime.executionState,
    );
  });

  tearDown(() => state.dispose());

  void seedSession(String sessionId) {
    state.db.execute(
      'INSERT INTO sessions (session_id, model, created_at, updated_at) '
      'VALUES (?, ?, ?, ?)',
      [sessionId, 'test-model', '2026-07-15', '2026-07-15'],
    );
  }

  void seedActiveWorkItem(String sessionId) {
    runtime.workItems.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-active',
        sessionId: sessionId,
        requestId: 'req-active',
        sequence: 0,
        providerInstanceId: 'provider-1',
        modelId: 'test-model',
        payload: const {'message': 'running'},
        attempt: 0,
        state: SessionWorkState.running,
        createdAt: DateTime.utc(2026, 7, 15, 9),
        updatedAt: DateTime.utc(2026, 7, 15, 9),
      ),
    );
  }

  void seedQueuedWorkItem(String sessionId) {
    runtime.workItems.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-queued-old',
        sessionId: sessionId,
        requestId: 'req-queued-old',
        sequence: 1,
        providerInstanceId: 'provider-1',
        modelId: 'test-model',
        payload: const {'message': 'queued older'},
        attempt: 0,
        state: SessionWorkState.queued,
        createdAt: DateTime.utc(2026, 7, 15, 9, 1),
        updatedAt: DateTime.utc(2026, 7, 15, 9, 1),
      ),
    );
  }

  List<Message> persistedMessages(String sessionId) {
    final rows = state.db.select(
      'SELECT data FROM messages WHERE session_id = ? ORDER BY id ASC',
      [sessionId],
    );
    return rows
        .map(
          (row) => Message.fromJson(
            jsonDecode(row['data'] as String) as Map<String, dynamic>,
          ),
        )
        .toList(growable: false);
  }

  test('promotes pending rows atomically in received_at order', () {
    const sessionId = 'session-promote';
    seedSession(sessionId);
    seedActiveWorkItem(sessionId);
    seedQueuedWorkItem(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-b',
      runId: 'run-active',
      generation: 1,
      text: 'second by time',
      receivedAt: DateTime.utc(2026, 7, 15, 10, 2),
    );
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-a',
      runId: 'run-active',
      generation: 1,
      text: 'first by time',
      receivedAt: DateTime.utc(2026, 7, 15, 10, 1),
    );
    final before = runtime.pendingInputs.findForSession(sessionId);
    final target = before.firstWhere((r) => r.requestId == 'req-b');
    final revisionBefore = SessionHistoryRevisionRepository(
      state,
    ).read(sessionId)!.value;

    final commit = coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-1',
      activeWorkItemIds: const ['work-active'],
      interruptedTurnId: 'turn-active',
    );

    expect(commit.result.outcome, PendingSteerSendNowOutcome.promoted);
    expect(commit.result.requestId, 'cmd-1');
    expect(commit.result.targetMessageId, target.messageId);
    expect(commit.result.interruptedTurnId, 'turn-active');
    expect(
      commit.result.promoted.map((e) => e.requestId).toList(),
      ['req-a', 'req-b'],
    );
    expect(
      commit.result.promoted.map((e) => e.messageId).toSet(),
      hasLength(2),
    );
    expect(commit.result.promoted.map((e) => e.turnId).toSet(), hasLength(1));
    final sharedTurnId = commit.result.promoted.first.turnId;

    final messages = persistedMessages(sessionId);
    expect(messages, hasLength(2));
    expect(messages.map((m) => m.content).toList(), [
      'first by time',
      'second by time',
    ]);
    for (final message in messages) {
      final identity = MessageHistoryIdentity.read(message);
      expect(message.role, MessageRole.user);
      expect(identity.inputKind, MessageHistoryIdentity.rootTurn);
      expect(identity.replayEligible, isTrue);
      expect(identity.messageId, isNotEmpty);
      expect(identity.turnId, sharedTurnId);
      expect(message.metadata?['steer'], isNull);
    }
    expect(
      messages.map((m) => m.metadata?['request_id']).toList(),
      ['req-a', 'req-b'],
    );
    expect(
      SessionHistoryRevisionRepository(state).read(sessionId)!.value,
      revisionBefore + 2,
    );

    final delivered = runtime.pendingInputs.findForSession(
      sessionId,
      includeTerminal: true,
    );
    expect(delivered, hasLength(2));
    for (final record in delivered) {
      expect(record.state, PendingSteerState.delivered);
      expect(record.deliveryMode, 'user_row');
      expect(record.sendNowRequestId, 'cmd-1');
      expect(record.turnId, sharedTurnId);
    }
    expect(
      delivered.map((record) => record.historyRevision).toSet(),
      {revisionBefore + 1, revisionBefore + 2},
    );

    final active = runtime.findWorkItem('work-active')!;
    expect(active.state, SessionWorkState.cancelled);
    final queued = runtime.findAllWorkItems(sessionId)
        .where((item) => item.state == SessionWorkState.queued)
        .toList()
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    expect(queued.map((item) => item.requestId).toList(), [
      'req-a',
      'req-queued-old',
    ]);
    expect(queued.map((item) => item.sequence).toList(), [0, 2]);
    expect(queued.first.payload['message'], 'first by time');
    expect(
      (queued.first.payload['eventMetadata'] as Map)['root_precommitted'],
      isTrue,
    );
    expect(
      runtime.findAllWorkItems(sessionId).where(
        (item) => item.requestId == 'req-b',
      ),
      isEmpty,
    );

    final receipt = runtime.pendingInputs.findSendNowReceipt(
      sessionId,
      'cmd-1',
    );
    expect(receipt, isNotNull);
    expect(receipt!.outcome, 'promoted');
    expect(receipt.promoted, hasLength(2));
    expect(receipt.promoted.map((e) => e.turnId).toSet(), {sharedTurnId});
  });

  test('exact receipt retry returns stored result without mutation', () {
    const sessionId = 'session-retry';
    seedSession(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-1',
      runId: 'run-1',
      generation: 1,
      text: 'promote me',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    final target = runtime.pendingInputs.find(sessionId, 'req-1')!;
    final first = coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-retry',
      activeWorkItemIds: const [],
    );
    expect(first.result.outcome, PendingSteerSendNowOutcome.promoted);
    final revisionAfter = SessionHistoryRevisionRepository(
      state,
    ).read(sessionId)!.value;
    final messageCount = persistedMessages(sessionId).length;

    final retry = coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-retry',
      activeWorkItemIds: const [],
    );
    expect(retry.exactReceiptRetry, isTrue);
    expect(retry.result.outcome, PendingSteerSendNowOutcome.promoted);
    expect(
      retry.result.promoted.map((e) => e.messageId).toList(),
      first.result.promoted.map((e) => e.messageId).toList(),
    );
    expect(
      SessionHistoryRevisionRepository(state).read(sessionId)!.value,
      revisionAfter,
    );
    expect(persistedMessages(sessionId), hasLength(messageCount));
  });

  test('same receipt request id for another target conflicts', () {
    const sessionId = 'session-conflict';
    seedSession(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-1',
      runId: 'run-1',
      generation: 1,
      text: 'one',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-2',
      runId: 'run-1',
      generation: 1,
      text: 'two',
      receivedAt: DateTime.utc(2026, 7, 15, 10, 1),
    );
    final first = runtime.pendingInputs.find(sessionId, 'req-1')!;
    final second = runtime.pendingInputs.find(sessionId, 'req-2')!;
    coordinator.promote(
      sessionId: sessionId,
      messageId: first.messageId!,
      commandRequestId: 'cmd-conflict',
      activeWorkItemIds: const [],
    );
    // req-2 was promoted in the same all-pending transaction.
    final retry = coordinator.promote(
      sessionId: sessionId,
      messageId: second.messageId!,
      commandRequestId: 'cmd-conflict',
      activeWorkItemIds: const [],
    );
    expect(retry.result.outcome, PendingSteerSendNowOutcome.error);
    expect(
      retry.result.errorCode,
      PendingSteerSendNowErrorCodes.requestConflict,
    );
    expect(runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-conflict'), isNotNull);
  });

  test('no-op outcomes mutate nothing and store no receipt', () {
    const sessionId = 'session-noop';
    seedSession(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-delivered',
      runId: 'run-1',
      generation: 1,
      text: 'delivered',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    runtime.pendingInputs.reserve(
      sessionId: sessionId,
      requestId: 'req-delivered',
      runId: 'run-1',
      generation: 1,
    );
    runtime.pendingInputs.markDelivered(
      sessionId: sessionId,
      requestId: 'req-delivered',
      runId: 'run-1',
      generation: 1,
      messageId: 'msg-delivered',
      turnId: 'turn-delivered',
    );
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-cancelled',
      runId: 'run-1',
      generation: 1,
      text: 'cancelled',
      receivedAt: DateTime.utc(2026, 7, 15, 10, 1),
    );
    runtime.pendingInputs.cancel(
      sessionId: sessionId,
      requestId: 'req-cancelled',
      runId: 'run-1',
      generation: 1,
    );
    final delivered = runtime.pendingInputs.find(sessionId, 'req-delivered')!;
    final cancelled = runtime.pendingInputs.find(sessionId, 'req-cancelled')!;
    final revisionBefore = SessionHistoryRevisionRepository(
      state,
    ).read(sessionId)!.value;

    final deliveredResult = coordinator.promote(
      sessionId: sessionId,
      messageId: delivered.messageId!,
      commandRequestId: 'cmd-noop-1',
      activeWorkItemIds: const [],
    );
    expect(
      deliveredResult.result.outcome,
      PendingSteerSendNowOutcome.alreadyDelivered,
    );
    expect(deliveredResult.publicationRows, isEmpty);
    expect(deliveredResult.dispatch, isNull);
    final cancelledResult = coordinator.promote(
      sessionId: sessionId,
      messageId: cancelled.messageId!,
      commandRequestId: 'cmd-noop-2',
      activeWorkItemIds: const [],
    );
    expect(
      cancelledResult.result.outcome,
      PendingSteerSendNowOutcome.alreadyCancelled,
    );
    expect(cancelledResult.publicationRows, isEmpty);
    expect(cancelledResult.dispatch, isNull);
    expect(persistedMessages(sessionId), isEmpty);
    expect(
      SessionHistoryRevisionRepository(state).read(sessionId)!.value,
      revisionBefore,
    );
    expect(
      runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-noop-1'),
      isNull,
    );
    expect(
      runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-noop-2'),
      isNull,
    );
  });

  test('not_found and session_not_found are terminal error-free outcomes', () {
    seedSession('session-missing-target');
    final missing = coordinator.promote(
      sessionId: 'session-missing-target',
      messageId: 'missing-message',
      commandRequestId: 'cmd-missing',
      activeWorkItemIds: const [],
    );
    expect(missing.result.outcome, PendingSteerSendNowOutcome.notFound);
    expect(
      missing.result.errorCode,
      PendingSteerSendNowErrorCodes.pendingSteerNotFound,
    );

    final noSession = coordinator.promote(
      sessionId: 'session-unknown',
      messageId: 'missing-message',
      commandRequestId: 'cmd-no-session',
      activeWorkItemIds: const [],
    );
    expect(noSession.result.outcome, PendingSteerSendNowOutcome.error);
    expect(
      noSession.result.errorCode,
      PendingSteerSendNowErrorCodes.sessionNotFound,
    );
  });

  test('storage failure rolls back everything and stays retryable', () {
    const sessionId = 'session-rollback';
    seedSession(sessionId);
    seedActiveWorkItem(sessionId);
    seedQueuedWorkItem(sessionId);
    runtime.executionState.recompute(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-rollback',
      runId: 'run-active',
      generation: 1,
      text: 'retry me',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    final target = runtime.pendingInputs.find(sessionId, 'req-rollback')!;
    final before = runtime.executionSnapshots.getSnapshot(sessionId);
    expect(before.state, SessionExecutionState.running);
    expect(before.workItemId, 'work-active');
    expect(before.requestId, 'req-active');
    state.db.execute('''
      CREATE TRIGGER fail_send_now_receipt
      BEFORE INSERT ON session_pending_steer_send_now_receipts
      BEGIN
        SELECT RAISE(ABORT, 'receipt failure');
      END;
    ''');

    final failed = coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-rollback',
      activeWorkItemIds: const ['work-active'],
    );
    expect(failed.result.outcome, PendingSteerSendNowOutcome.error);
    expect(
      failed.result.errorCode,
      PendingSteerSendNowErrorCodes.storageUnavailable,
    );
    expect(runtime.findWorkItem('work-active')!.state, SessionWorkState.running);
    expect(persistedMessages(sessionId), isEmpty);
    final stillPending = runtime.pendingInputs.find(sessionId, 'req-rollback')!;
    expect(stillPending.state, PendingSteerState.pending);
    expect(
      runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-rollback'),
      isNull,
    );
    final afterFailure = runtime.executionSnapshots.getSnapshot(sessionId);
    expect(afterFailure.state, SessionExecutionState.running);
    expect(afterFailure.workItemId, 'work-active');
    expect(afterFailure.requestId, 'req-active');
    final queuedAfterFailure = runtime.findQueuedWorkItems(sessionId);
    expect(queuedAfterFailure.map((item) => item.requestId).toList(), [
      'req-queued-old',
    ]);

    state.db.execute('DROP TRIGGER fail_send_now_receipt');
    final retry = coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-rollback',
      activeWorkItemIds: const ['work-active'],
    );
    expect(retry.result.outcome, PendingSteerSendNowOutcome.promoted);
    expect(persistedMessages(sessionId), hasLength(1));
    expect(runtime.findWorkItem('work-active')!.state, SessionWorkState.cancelled);
    final afterRetry = runtime.executionSnapshots.getSnapshot(sessionId);
    expect(afterRetry.state, SessionExecutionState.queued);
    expect(afterRetry.requestId, 'req-rollback');
    final queuedAfterRetry = runtime.findQueuedWorkItems(sessionId);
    expect(queuedAfterRetry.map((item) => item.requestId).toList(), [
      'req-rollback',
      'req-queued-old',
    ]);
    expect(queuedAfterRetry.first.sequence, lessThan(queuedAfterRetry.last.sequence));
  });

  test(
    'finalizeInterruption recovers guards and work after unexpected cleanup failure',
    () {
      const sessionId = 'session-finalize-unexpected';
      seedSession(sessionId);
      seedActiveWorkItem(sessionId);
      seedQueuedWorkItem(sessionId);
      runtime.executionState.recompute(sessionId);
      state.db.execute(
        '''INSERT INTO messages (session_id, data, history_status)
           VALUES (?, ?, 'active')''',
        [sessionId, 'not-json'],
      );

      final finalization = coordinator.finalizeInterruption(
        sessionId: sessionId,
        activeWorkItemIds: const ['work-active'],
        toolWorkItemId: 'work-active',
        toolRunId: 'run-active',
        toolGeneration: 1,
        checkpointOutputs: const {
          'tool-1': {
            'session_id': sessionId,
            'tool_call_id': 'tool-1',
            'run_id': 'run-active',
            'generation': 1,
            'status': 'cancelled',
            'result': 'cancelled',
          },
        },
        toolHistoryMessages: {
          'tool-1': Message(
            role: MessageRole.tool,
            toolCallId: 'tool-1',
            content: 'cancelled',
          ),
        },
      );

      expect(finalization, isNotNull);
      expect(finalization!.committedToolCallIds, isEmpty);
      expect(runtime.findWorkItem('work-active')!.state, SessionWorkState.cancelled);
      expect(runtime.findQueuedWorkItems(sessionId).map((i) => i.requestId), [
        'req-queued-old',
      ]);
      final snapshot = runtime.executionSnapshots.getSnapshot(sessionId);
      expect(snapshot.state, SessionExecutionState.queued);
      expect(snapshot.requestId, 'req-queued-old');
    },
  );

  test('legacy null-message-id pending row is promoted as a sibling with a fresh id', () {
    const sessionId = 'session-legacy-null';
    seedSession(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-legacy-null',
      runId: 'run-1',
      generation: 1,
      text: 'legacy row',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-target-sibling',
      runId: 'run-1',
      generation: 1,
      text: 'target row',
      receivedAt: DateTime.utc(2026, 7, 15, 10, 1),
    );
    state.db.execute(
      '''UPDATE session_pending_steers SET message_id = NULL
         WHERE session_id = ? AND request_id = ?''',
      [sessionId, 'req-legacy-null'],
    );
    final legacyBefore = runtime.pendingInputs.find(
      sessionId,
      'req-legacy-null',
    )!;
    expect(legacyBefore.messageId, isNull);
    final target = runtime.pendingInputs.find(
      sessionId,
      'req-target-sibling',
    )!;

    final commit = coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-legacy-sibling',
      activeWorkItemIds: const [],
    );
    expect(commit.result.outcome, PendingSteerSendNowOutcome.promoted);
    expect(
      commit.result.promoted.map((entry) => entry.requestId).toList(),
      ['req-legacy-null', 'req-target-sibling'],
    );
    final legacyEntry = commit.result.promoted.first;
    final targetEntry = commit.result.promoted[1];
    expect(legacyEntry.messageId, isNotEmpty);
    expect(legacyEntry.messageId, isNot(equals(target.messageId)));
    expect(legacyEntry.messageId, isNot(equals(legacyBefore.messageId)));
    expect(legacyEntry.turnId, isNotEmpty);
    expect(legacyEntry.turnId, targetEntry.turnId);

    final legacyAfter = runtime.pendingInputs.find(
      sessionId,
      'req-legacy-null',
    )!;
    expect(legacyAfter.state, PendingSteerState.delivered);
    expect(legacyAfter.deliveryMode, 'user_row');
    expect(legacyAfter.messageId, legacyEntry.messageId);
    expect(legacyAfter.turnId, legacyEntry.turnId);
    expect(legacyAfter.historyRevision, isNotNull);
    expect(legacyAfter.sendNowRequestId, 'cmd-legacy-sibling');

    final messages = persistedMessages(sessionId);
    expect(messages, hasLength(2));
    for (final message in messages) {
      expect(MessageHistoryIdentity.read(message).turnId, legacyEntry.turnId);
    }
    expect(
      runtime
          .findAllWorkItems(sessionId)
          .map((item) => item.requestId)
          .toList(),
      ['req-legacy-null'],
    );
    final legacyRow = messages.firstWhere(
      (message) => message.metadata?['request_id'] == 'req-legacy-null',
    );
    final identity = MessageHistoryIdentity.read(legacyRow);
    expect(identity.messageId, legacyEntry.messageId);
    expect(identity.turnId, legacyEntry.turnId);
    expect(identity.inputKind, MessageHistoryIdentity.rootTurn);
    expect(identity.replayEligible, isTrue);
    expect(legacyRow.metadata?['root_precommitted'], isTrue);
    expect(
      legacyRow.metadata?['history_revision'],
      legacyAfter.historyRevision,
    );
    final receipt = runtime.pendingInputs.findSendNowReceipt(
      sessionId,
      'cmd-legacy-sibling',
    )!;
    expect(
      receipt.promoted.map((entry) => entry.messageId).toList(),
      commit.result.promoted.map((entry) => entry.messageId).toList(),
    );
  });

  test('blank and stale targets cannot address a null-message-id pending row', () {
    const sessionId = 'session-legacy-stale';
    seedSession(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-legacy-stale',
      runId: 'run-1',
      generation: 1,
      text: 'legacy stale row',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    state.db.execute(
      '''UPDATE session_pending_steers SET message_id = NULL
         WHERE session_id = ? AND request_id = ?''',
      [sessionId, 'req-legacy-stale'],
    );

    final blankPrecheck = coordinator.precheck(
      sessionId: sessionId,
      messageId: '',
      requestId: 'cmd-blank-legacy',
    );
    expect(blankPrecheck.canProceed, isFalse);
    expect(blankPrecheck.terminalResult!.outcome, PendingSteerSendNowOutcome.notFound);
    expect(
      blankPrecheck.terminalResult!.errorCode,
      PendingSteerSendNowErrorCodes.pendingSteerNotFound,
    );
    final blank = coordinator.promote(
      sessionId: sessionId,
      messageId: '',
      commandRequestId: 'cmd-blank-legacy',
      activeWorkItemIds: const [],
    );
    expect(blank.result.outcome, PendingSteerSendNowOutcome.notFound);
    expect(
      blank.result.errorCode,
      PendingSteerSendNowErrorCodes.pendingSteerNotFound,
    );
    final stale = coordinator.promote(
      sessionId: sessionId,
      messageId: 'missing-message-id',
      commandRequestId: 'cmd-stale-legacy',
      activeWorkItemIds: const [],
    );
    expect(stale.result.outcome, PendingSteerSendNowOutcome.notFound);
    expect(
      stale.result.errorCode,
      PendingSteerSendNowErrorCodes.pendingSteerNotFound,
    );

    final legacy = runtime.pendingInputs.find(
      sessionId,
      'req-legacy-stale',
    )!;
    expect(legacy.state, PendingSteerState.pending);
    expect(legacy.messageId, isNull);
    expect(persistedMessages(sessionId), isEmpty);
    expect(
      runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-blank-legacy'),
      isNull,
    );
    expect(
      runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-stale-legacy'),
      isNull,
    );
  });

  test('restart reconciliation never resends promoted rows', () {
    const sessionId = 'session-restart';
    seedSession(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-promoted',
      runId: 'run-1',
      generation: 1,
      text: 'already promoted',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    final target = runtime.pendingInputs.find(sessionId, 'req-promoted')!;
    coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-restart',
      activeWorkItemIds: const [],
    );

    final outcomes = runtime.pendingInputs.reconcileAfterRestart();
    expect(outcomes, isEmpty);
    final record = runtime.pendingInputs.find(sessionId, 'req-promoted')!;
    expect(record.state, PendingSteerState.delivered);
    expect(
      runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-restart'),
      isNotNull,
    );
  });

  Future<AttachmentStore> createAttachmentStore() async {
    final home = await Directory.systemTemp.createTemp('steer-claim-coord-');
    addTearDown(() async {
      if (await home.exists()) await home.delete(recursive: true);
    });
    final store = AttachmentStore(state, stateHome: home.path);
    await store.initialize();
    return store;
  }

  Future<String> stageAttachment(
    AttachmentStore store, {
    required String sessionId,
    required String admissionId,
    required String fileName,
  }) async {
    final upload = await store.create(fileName: fileName);
    await store.write(upload, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    final attachment = await store.commit(
      upload,
      sessionId: sessionId,
      admissionId: admissionId,
    );
    return attachment.id;
  }

  test('promotion claims staged attachments and carries anchor ids', () async {
    const sessionId = 'session-promote-attachments';
    seedSession(sessionId);
    seedActiveWorkItem(sessionId);
    final store = await createAttachmentStore();
    final firstId = await stageAttachment(
      store,
      sessionId: sessionId,
      admissionId: 'req-attachment',
      fileName: 'first.png',
    );
    final secondId = await stageAttachment(
      store,
      sessionId: sessionId,
      admissionId: 'req-attachment',
      fileName: 'second.png',
    );
    final attachmentCoordinator = PendingSteerSendNowCoordinator(
      state: state,
      pendingInputs: runtime.pendingInputs,
      workItems: runtime.workItems,
      executionState: runtime.executionState,
      attachmentStore: store,
    );
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-attachment',
      runId: 'run-active',
      generation: 1,
      text: 'first with files',
      receivedAt: DateTime.utc(2026, 7, 15, 10, 1),
      attachmentIds: [firstId, secondId],
    );
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-text-second',
      runId: 'run-active',
      generation: 1,
      text: 'second text',
      receivedAt: DateTime.utc(2026, 7, 15, 10, 2),
    );
    final target = runtime.pendingInputs.find(sessionId, 'req-attachment')!;

    final commit = attachmentCoordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-attachments',
      activeWorkItemIds: const ['work-active'],
    );

    expect(commit.result.outcome, PendingSteerSendNowOutcome.promoted);
    expect(
      commit.result.promoted.map((entry) => entry.requestId).toList(),
      ['req-attachment', 'req-text-second'],
    );
    final messages = persistedMessages(sessionId);
    expect(messages, hasLength(2));
    expect(messages.first.attachments.map((attachment) => attachment.id), [
      firstId,
      secondId,
    ]);
    expect(messages.last.attachments, isEmpty);
    final rootIdentity = MessageHistoryIdentity.read(messages.first);
    expect(rootIdentity.inputKind, MessageHistoryIdentity.rootTurn);
    expect(rootIdentity.replayEligible, isTrue);
    expect(
      commit.publicationRows.first.rootMessage.attachments.map((a) => a.id),
      [firstId, secondId],
    );
    final attachmentRows = state.db.select(
      'SELECT attachment_id, status, message_id FROM user_attachments '
      'WHERE session_id = ? ORDER BY created_at, attachment_id',
      [sessionId],
    );
    expect(attachmentRows, hasLength(2));
    for (final row in attachmentRows) {
      expect(row['status'], 'attached');
      expect(row['message_id'], rootIdentity.messageId);
    }
    expect(
      state.db.select(
        "SELECT attachment_id FROM user_attachments "
        "WHERE session_id = ? AND status = 'staged'",
        [sessionId],
      ),
      isEmpty,
    );
    final anchor = runtime.findAllWorkItems(sessionId).firstWhere(
      (item) => item.requestId == 'req-attachment',
    );
    final metadata = Map<String, dynamic>.from(
      anchor.payload['eventMetadata'] as Map,
    );
    expect((metadata['payload'] as Map)['attachment_ids'], [
      firstId,
      secondId,
    ]);
    expect(commit.dispatch!.attachmentIds, [firstId, secondId]);
  });

  test(
    'attachment claim mismatch rolls back pending, roots, and work cancellation',
    () async {
      const sessionId = 'session-promote-attachment-rollback';
      seedSession(sessionId);
      seedActiveWorkItem(sessionId);
      final store = await createAttachmentStore();
      final attachmentId = await stageAttachment(
        store,
        sessionId: sessionId,
        admissionId: 'req-bad-attachment',
        fileName: 'mismatch.png',
      );
      final attachmentCoordinator = PendingSteerSendNowCoordinator(
        state: state,
        pendingInputs: runtime.pendingInputs,
        workItems: runtime.workItems,
        executionState: runtime.executionState,
        attachmentStore: store,
      );
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-first-text',
        runId: 'run-active',
        generation: 1,
        text: 'first text',
        receivedAt: DateTime.utc(2026, 7, 15, 10, 1),
      );
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-bad-attachment',
        runId: 'run-active',
        generation: 1,
        text: 'bad attachment',
        receivedAt: DateTime.utc(2026, 7, 15, 10, 2),
        attachmentIds: [attachmentId],
      );
      state.db.execute(
        'UPDATE user_attachments SET admission_id = ? WHERE attachment_id = ?',
        ['req-other-admission', attachmentId],
      );
      final target = runtime.pendingInputs.find(
        sessionId,
        'req-bad-attachment',
      )!;

      final commit = attachmentCoordinator.promote(
        sessionId: sessionId,
        messageId: target.messageId!,
        commandRequestId: 'cmd-attachment-rollback',
        activeWorkItemIds: const ['work-active'],
      );

      expect(commit.result.outcome, PendingSteerSendNowOutcome.error);
      expect(
        commit.result.errorCode,
        PendingSteerSendNowErrorCodes.storageUnavailable,
      );
      expect(persistedMessages(sessionId), isEmpty);
      expect(
        runtime.findWorkItem('work-active')!.state,
        SessionWorkState.running,
      );
      for (final requestId in ['req-first-text', 'req-bad-attachment']) {
        final pending = runtime.pendingInputs.findForSession(
          sessionId,
          includeTerminal: true,
        ).firstWhere((record) => record.requestId == requestId);
        expect(pending.state, PendingSteerState.pending);
      }
      final attachmentRow = state.db.select(
        'SELECT status, message_id FROM user_attachments WHERE attachment_id = ?',
        [attachmentId],
      ).single;
      expect(attachmentRow['status'], 'staged');
      expect(attachmentRow['message_id'], isNull);
      expect(
        runtime.pendingInputs.findSendNowReceipt(
          sessionId,
          'cmd-attachment-rollback',
        ),
        isNull,
      );
    },
  );

  test('receipt is removed with its session', () {
    const sessionId = 'session-cleanup';
    seedSession(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-cleanup',
      runId: 'run-1',
      generation: 1,
      text: 'cleanup',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    final target = runtime.pendingInputs.find(sessionId, 'req-cleanup')!;
    coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-cleanup',
      activeWorkItemIds: const [],
    );
    state.db.execute('PRAGMA foreign_keys = ON');
    state.db.execute('DELETE FROM sessions WHERE session_id = ?', [sessionId]);
    expect(
      runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-cleanup'),
      isNull,
    );
  });

  test('a manual reservation click promotes its rows ahead of FIFO', () {
    const sessionId = 'session-manual';
    seedSession(sessionId);
    seedQueuedWorkItem(sessionId);
    for (final entry in [
      (id: 'req-manual-1', at: DateTime.utc(2026, 7, 15, 10, 1)),
      (id: 'req-manual-2', at: DateTime.utc(2026, 7, 15, 10, 2)),
    ]) {
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: entry.id,
        runId: 'compaction-manual',
        generation: 0,
        text: entry.id,
        receivedAt: entry.at,
      );
    }
    final target = runtime.pendingInputs.find(sessionId, 'req-manual-1')!;

    final commit = coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-manual',
      activeWorkItemIds: const [],
    );

    expect(commit.result.outcome, PendingSteerSendNowOutcome.promoted);
    expect(commit.result.interruptedTurnId, isNull);
    expect(
      commit.result.promoted.map((entry) => entry.requestId).toList(),
      ['req-manual-1', 'req-manual-2'],
    );
    final queued = runtime
        .findAllWorkItems(sessionId)
        .where((item) => item.state == SessionWorkState.queued)
        .toList()
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    expect(queued.map((item) => item.requestId).toList(), [
      'req-manual-1',
      'req-queued-old',
    ]);
    expect(queued.map((item) => item.sequence).toList(), [0, 2]);
    final delivered = runtime.pendingInputs.findForSession(
      sessionId,
      includeTerminal: true,
    );
    expect(delivered.map((record) => record.state).toSet(), {
      PendingSteerState.delivered,
    });
    expect(
      delivered.map((record) => record.sendNowRequestId).toSet(),
      {'cmd-manual'},
    );
  });

  test('passive handoff promotes only its owner at the normal FIFO position',
      () {
    const sessionId = 'session-handoff';
    seedSession(sessionId);
    seedQueuedWorkItem(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-handoff',
      runId: 'compaction-manual',
      generation: 0,
      text: 'handoff text',
      receivedAt: DateTime.utc(2026, 7, 15, 10, 1),
    );
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-other-owner',
      runId: 'other-run',
      generation: 1,
      text: 'other owner',
      receivedAt: DateTime.utc(2026, 7, 15, 10, 2),
    );

    final batch = coordinator.handOff(
      sessionId: sessionId,
      ownerRunId: 'compaction-manual',
    );

    expect(batch, isNotNull);
    expect(batch!.dispatch, isNotNull);
    final handed = batch.promotedRecords.single;
    expect(handed.requestId, 'req-handoff');
    expect(handed.state, PendingSteerState.delivered);
    expect(handed.sendNowRequestId, isNull);
    expect(handed.deliveryMode, 'user_row');
    expect(persistedMessages(sessionId).single.content, 'handoff text');
    final queued = runtime
        .findAllWorkItems(sessionId)
        .where((item) => item.state == SessionWorkState.queued)
        .toList()
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    expect(queued.map((item) => item.requestId).toList(), [
      'req-queued-old',
      'req-handoff',
    ]);
    expect(queued.map((item) => item.sequence).toList(), [1, 2]);
    expect(
      runtime.pendingInputs.find(sessionId, 'req-other-owner')!.state,
      PendingSteerState.pending,
    );
    expect(
      state.db.select('SELECT * FROM session_pending_steer_send_now_receipts'),
      isEmpty,
    );
    expect(
      coordinator.handOff(sessionId: sessionId, ownerRunId: 'compaction-manual'),
      isNull,
      reason: 'the handoff happens once',
    );
  });

  test('the compaction-cancel marker is stamped once on the promoted work', () {
    const sessionId = 'session-marker';
    seedSession(sessionId);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-marker',
      runId: 'compaction-manual',
      generation: 0,
      text: 'marker text',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    final target = runtime.pendingInputs.find(sessionId, 'req-marker')!;

    final commit = coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-marker',
      activeWorkItemIds: const [],
      compactionCancelled: true,
    );
    expect(commit.result.outcome, PendingSteerSendNowOutcome.promoted);
    Map eventMetadata() =>
        runtime.findAllWorkItems(sessionId).single.payload['eventMetadata']
            as Map;
    expect(eventMetadata()['compaction_cancel_promoted'], isTrue);

    final replay = coordinator.promote(
      sessionId: sessionId,
      messageId: target.messageId!,
      commandRequestId: 'cmd-marker',
      activeWorkItemIds: const [],
      compactionCancelled: true,
    );
    expect(replay.exactReceiptRetry, isTrue);
    expect(runtime.findAllWorkItems(sessionId), hasLength(1));
    expect(eventMetadata()['compaction_cancel_promoted'], isTrue);
  });

  test(
    'promoted pending steer keeps its own run_command marker across restart',
    () {
      const sessionId = 'session-promote-run-command';
      seedSession(sessionId);
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-delegated-promoted',
        runId: 'run-active',
        generation: 1,
        text: 'delegated promoted text',
        receivedAt: DateTime.utc(2026, 7, 15, 10, 1),
        runCommandTurn: true,
      );

      final restarted = PersistedRuntimeStateRepository(state.db);
      expect(
        restarted.pendingInputs
            .find(sessionId, 'req-delegated-promoted')!
            .runCommandTurn,
        isTrue,
      );
      final restartedCoordinator = PendingSteerSendNowCoordinator(
        state: state,
        pendingInputs: restarted.pendingInputs,
        workItems: restarted.workItems,
        executionState: restarted.executionState,
      );
      final target = restarted.pendingInputs.find(
        sessionId,
        'req-delegated-promoted',
      )!;
      final marked = restartedCoordinator.promote(
        sessionId: sessionId,
        messageId: target.messageId!,
        commandRequestId: 'cmd-delegated-promote',
        activeWorkItemIds: const [],
      );
      expect(marked.result.outcome, PendingSteerSendNowOutcome.promoted);
      final markedDispatch = marked.dispatch!;
      expect(
        runCommandMarkerInEventMetadata(markedDispatch.eventMetadata),
        isTrue,
      );
      expect(
        (markedDispatch.eventMetadata['payload'] as Map)['session_metadata'],
        {runCommandTurnMetadataKey: true},
      );
      final markedWork = restarted.workItems.findWorkItem(
        markedDispatch.workItemId,
      )!;
      expect(
        runCommandMarkerInEventMetadata(
          markedWork.payload['eventMetadata'] as Map,
        ),
        isTrue,
      );

      // The next unmarked app request in the same conversation gets a fresh
      // row whose promotion carries no marker from the previous turn.
      restarted.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-app-promoted',
        runId: 'run-active',
        generation: 1,
        text: 'ordinary promoted text',
        receivedAt: DateTime.utc(2026, 7, 15, 10, 2),
      );
      final appTarget = restarted.pendingInputs.find(
        sessionId,
        'req-app-promoted',
      )!;
      final app = restartedCoordinator.promote(
        sessionId: sessionId,
        messageId: appTarget.messageId!,
        commandRequestId: 'cmd-app-promote',
        activeWorkItemIds: const [],
      );
      expect(app.dispatch, isNotNull);
      expect(
        runCommandMarkerInEventMetadata(app.dispatch!.eventMetadata),
        isFalse,
      );
      expect(
        (app.dispatch!.eventMetadata['payload'] as Map)
            .containsKey('session_metadata'),
        isFalse,
      );

      // An unmarked anchor must not hide a marked sibling in the same batch.
      restarted.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-app-anchor',
        runId: 'run-active',
        generation: 1,
        text: 'unmarked batch anchor',
        receivedAt: DateTime.utc(2026, 7, 15, 10, 3),
      );
      restarted.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-marked-sibling',
        runId: 'run-active',
        generation: 1,
        text: 'marked batch sibling',
        receivedAt: DateTime.utc(2026, 7, 15, 10, 4),
        runCommandTurn: true,
      );
      final sibling = restarted.pendingInputs.find(
        sessionId,
        'req-marked-sibling',
      )!;
      final batch = restartedCoordinator.promote(
        sessionId: sessionId,
        messageId: sibling.messageId!,
        commandRequestId: 'cmd-marked-batch',
        activeWorkItemIds: const [],
      );
      expect(batch.promotedRecords, hasLength(2));
      expect(
        runCommandMarkerInEventMetadata(batch.dispatch!.eventMetadata),
        isTrue,
      );
    },
  );
}
