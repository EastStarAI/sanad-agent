import 'dart:convert';

import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/pending_steer_send_now_coordinator.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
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
    expect(commit.result.promoted.map((e) => e.turnId).toSet(), hasLength(2));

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
      expect(identity.turnId, isNotEmpty);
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
      expect(record.turnId, isNotEmpty);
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
      'req-b',
      'req-queued-old',
    ]);
    expect(queued.map((item) => item.sequence).toList(), [0, 1, 3]);
    expect(queued.first.payload['message'], 'first by time');
    expect(
      (queued.first.payload['eventMetadata'] as Map)['root_precommitted'],
      isTrue,
    );

    final receipt = runtime.pendingInputs.findSendNowReceipt(
      sessionId,
      'cmd-1',
    );
    expect(receipt, isNotNull);
    expect(receipt!.outcome, 'promoted');
    expect(receipt.promoted, hasLength(2));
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
    expect(deliveredResult.promotedTurns, isEmpty);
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
    expect(cancelledResult.promotedTurns, isEmpty);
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
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-rollback',
      runId: 'run-active',
      generation: 1,
      text: 'retry me',
      receivedAt: DateTime.utc(2026, 7, 15, 10),
    );
    final target = runtime.pendingInputs.find(sessionId, 'req-rollback')!;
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
}
