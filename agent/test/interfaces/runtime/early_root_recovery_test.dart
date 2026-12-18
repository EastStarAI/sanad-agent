/// Actual persisted-reopen recovery matrix for T6/G1: accepted roots enter
/// checked resume, unaccepted/unsafe work blocks with a notice, legacy NULL
/// identity rows stay supported while active work exists, and promoted/queued
/// ordering is preserved across a real database reopen.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/session_queue_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/session_recovery_restorer.dart';
import 'package:test/test.dart';

import '../interfaces_test.mocks.dart';

class _RestoredCall {
  final GatewayEvent event;
  final AgentTurnRequest request;
  final bool isResume;

  const _RestoredCall(this.event, this.request, this.isResume);
}

void main() {
  const sessionId = 'recovery-session';
  late Directory tempDir;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository repo;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('t6_recovery_');
    setSanadHomeOverride(tempDir.path);
    getIt.allowReassignment = true;
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (_, _) => MockAgentRunner(),
    );
    state = AgentStateDatabase.atPath(tempDir.path);
    repo = PersistedRuntimeStateRepository.fromState(state);
    state.db.execute(
      '''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES (?, ?, ?, ?)
      ''',
      [sessionId, 'model', '2026-09-14', '2026-09-14'],
    );
  });

  tearDown(() async {
    try {
      state.dispose();
    } catch (_) {}
    await getIt.reset();
    setSanadHomeOverride(null);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  Message acceptedRoot({
    required String requestId,
    required String messageId,
    required String turnId,
  }) => Message(
    role: MessageRole.user,
    content: 'accepted $requestId',
    metadata: {
      'request_id': requestId,
      'message_id': messageId,
      'turn_id': turnId,
      'input_kind': 'root_turn',
      'history_status': 'active',
    },
  );

  void seedRunningWork({
    required String workItemId,
    required String requestId,
    String? messageId,
    String? turnId,
    Map<String, dynamic> continuationMetadata = const {},
  }) {
    repo.enqueueWorkItem(
      workItemId: workItemId,
      sessionId: sessionId,
      requestId: requestId,
      state: SessionWorkState.running,
      payload: {
        'message': 'accepted $requestId',
        'eventMetadata': {
          'request_id': requestId,
          'message_id': ?messageId,
          'turn_id': ?turnId,
        },
      },
      continuationMetadata: {
        'owner_run_id': 'old-run',
        'owner_generation': 4,
        'checkpoint_kind': AgentRunner.checkpointKindInitialModelRequest,
        'currently_executing_tools': <String>[],
        ...continuationMetadata,
      },
    );
  }

  Message seedAcceptedRoot({
    required String requestId,
    required String messageId,
    required String turnId,
  }) {
    final commit = SessionDB.fromState(state).appendRootUserMessage(
      sessionId,
      acceptedRoot(
        requestId: requestId,
        messageId: messageId,
        turnId: turnId,
      ),
    );
    return commit.message;
  }

  Future<({List<_RestoredCall> calls, Map<String, SuspendedRun> suspended, Set<String> busy})>
  reopenAndRestore({
    List<SuspendedCheckpoint> awaitingSuspensions = const <SuspendedCheckpoint>[],
  }) async {
    state.dispose();
    state = AgentStateDatabase.atPath(tempDir.path);
    repo = PersistedRuntimeStateRepository.fromState(state);
    final calls = <_RestoredCall>[];
    final suspended = <String, SuspendedRun>{};
    final busy = <String>{};
    final queueCoordinator = SessionQueueCoordinator(
      getPersistedState: () => repo,
      defaultModelForProvider: (_) => 'model',
    );
    final restorer = SessionRecoveryRestorer(
      getPersistedState: () => repo,
      queueCoordinator: queueCoordinator,
      suspendedEvents: suspended,
      busySessions: busy,
      listAwaitingSuspensions: () async => awaitingSuspensions,
      runTurnCallback:
          ({
            required event,
            required turnRequest,
            required agentRunner,
            required isResume,
          }) async {
            calls.add(_RestoredCall(event, turnRequest, isResume));
          },
      resumeSuspendedCallback: (_) async {},
    );
    await restorer.restorePersistedState();
    for (var i = 0; i < 50 && calls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    return (calls: calls, suspended: suspended, busy: busy);
  }

  test(
    'accepted root committed before any checkpoint enters checked resume '
    'with a fresh owner after reopen',
    () async {
      seedRunningWork(
        workItemId: 'work-root-before-checkpoint',
        requestId: 'req-root-before-checkpoint',
        messageId: 'root-before-checkpoint',
        turnId: 'turn-before-checkpoint',
      );
      seedAcceptedRoot(
        requestId: 'req-root-before-checkpoint',
        messageId: 'root-before-checkpoint',
        turnId: 'turn-before-checkpoint',
      );
      expect(
        repo.bindRunOwnership(
          sessionId: sessionId,
          workItemId: 'work-root-before-checkpoint',
          runId: 'old-run',
          generation: 4,
        ),
        isTrue,
      );

      final restored = await reopenAndRestore();

      expect(restored.calls, hasLength(1));
      expect(restored.calls.single.isResume, isTrue);
      expect(restored.calls.single.request.requestId, 'req-root-before-checkpoint');
      final item = repo.findWorkItem('work-root-before-checkpoint')!;
      expect(item.state, SessionWorkState.resuming);
      expect(item.continuationMetadata['owner_run_id'], isNull);
      expect(item.continuationMetadata['owner_generation'], isNull);
      expect(restored.suspended, isEmpty);
      expect(restored.busy, contains(sessionId));
      final durable = SessionDB.fromState(
        state,
      ).getPersistedMessages(sessionId).single.message;
      expect(durable.metadata?['root_acceptance'], isNotNull);
    },
  );

  test(
    'accepted root with an initial provider checkpoint but no executing tools '
    'enters checked resume after reopen',
    () async {
      seedRunningWork(
        workItemId: 'work-after-checkpoint',
        requestId: 'req-after-checkpoint',
        messageId: 'root-after-checkpoint',
        turnId: 'turn-after-checkpoint',
        continuationMetadata: const {
          'checkpoint_kind': AgentRunner.checkpointKindInitialModelRequest,
        },
      );
      seedAcceptedRoot(
        requestId: 'req-after-checkpoint',
        messageId: 'root-after-checkpoint',
        turnId: 'turn-after-checkpoint',
      );

      final restored = await reopenAndRestore();

      expect(restored.calls, hasLength(1));
      expect(restored.calls.single.isResume, isTrue);
      expect(
        repo.findWorkItem('work-after-checkpoint')!.state,
        SessionWorkState.resuming,
      );
    },
  );

  test(
    'unaccepted claimed running work blocks with a recovery notice and never '
    'runs a fresh send after reopen',
    () async {
      seedRunningWork(
        workItemId: 'work-no-root',
        requestId: 'req-no-root',
        messageId: 'root-missing',
        turnId: 'turn-missing',
      );

      final restored = await reopenAndRestore();

      expect(restored.calls, isEmpty);
      expect(repo.findWorkItem('work-no-root')!.state, SessionWorkState.blocked);
      expect(repo.findNotice(sessionId)?.status, 'blocked');
      expect(restored.suspended, contains(sessionId));
      expect(restored.busy, isNot(contains(sessionId)));
    },
  );

  test(
    'accepted work with executing tools and no recognized checkpoint is '
    'unsafe and blocks after reopen',
    () async {
      seedRunningWork(
        workItemId: 'work-unsafe',
        requestId: 'req-unsafe',
        messageId: 'root-unsafe',
        turnId: 'turn-unsafe',
        continuationMetadata: const {
          'checkpoint_kind': 'unknown_crash_point',
          'currently_executing_tools': ['tool-unsafe'],
        },
      );
      seedAcceptedRoot(
        requestId: 'req-unsafe',
        messageId: 'root-unsafe',
        turnId: 'turn-unsafe',
      );

      final restored = await reopenAndRestore();

      expect(restored.calls, isEmpty);
      expect(repo.findWorkItem('work-unsafe')!.state, SessionWorkState.blocked);
      expect(repo.findNotice(sessionId)?.status, 'blocked');
    },
  );

  test(
    'unaccepted claimed running work with an in-flight provider checkpoint '
    'blocks with a notice before any requeue or resume after reopen',
    () async {
      seedRunningWork(
        workItemId: 'work-inflight-no-root',
        requestId: 'req-inflight-no-root',
        messageId: 'root-inflight-missing',
        turnId: 'turn-inflight-missing',
        continuationMetadata: const {
          'checkpoint_kind':
              ContinuationCheckpointCoordinator.checkpointKindModelRequestInFlight,
          'checkpoint_before_model_request':
              AgentRunner.checkpointKindInitialModelRequest,
        },
      );

      final restored = await reopenAndRestore();

      expect(restored.calls, isEmpty);
      expect(
        repo.findWorkItem('work-inflight-no-root')!.state,
        SessionWorkState.blocked,
      );
      expect(repo.findNotice(sessionId)?.status, 'blocked');
      expect(restored.suspended, contains(sessionId));
    },
  );

  test(
    'unaccepted claimed running interactive wait blocks instead of resuming '
    'waiting without accepted-root evidence',
    () async {
      seedRunningWork(
        workItemId: 'work-interactive-no-root',
        requestId: 'req-interactive-no-root',
        messageId: 'root-interactive-missing',
        turnId: 'turn-interactive-missing',
        continuationMetadata: const {
          'currently_executing_tools': ['tool-ask-1'],
        },
      );
      final restored = await reopenAndRestore(
        awaitingSuspensions: [
          SuspendedCheckpoint(
            checkpointId: 'checkpoint-ask-1',
            sessionId: sessionId,
            requestId: 'req-interactive-no-root',
            toolCallId: 'tool-ask-1',
            toolName: 'ask_user',
            status: 'decision_ready',
            toolArguments: const {},
            permissionPayload: const {},
            createdAt: DateTime(2026, 1, 1),
            updatedAt: DateTime(2026, 1, 1),
          ),
        ],
      );

      expect(restored.calls, isEmpty);
      expect(
        repo.findWorkItem('work-interactive-no-root')!.state,
        SessionWorkState.blocked,
      );
      expect(repo.findNotice(sessionId)?.status, 'blocked');
    },
  );

  test(
    'legacy root with NULL durable identity remains recoverable while active '
    'work owns the request',
    () async {
      seedRunningWork(
        workItemId: 'work-legacy-null',
        requestId: 'req-legacy-null',
        messageId: null,
        turnId: null,
      );
      const legacyData = {
        'role': 'user',
        'content': 'accepted req-legacy-null',
        'metadata': {
          'request_id': 'req-legacy-null',
          'input_kind': 'root_turn',
          'history_status': 'active',
        },
      };
      state.db.execute(
        '''
        INSERT INTO messages (
          session_id, data, message_id, turn_id, history_status,
          input_kind, request_id
        ) VALUES (?, ?, NULL, NULL, 'active', 'root_turn', ?)
        ''',
        [sessionId, jsonEncode(legacyData), 'req-legacy-null'],
      );

      final restored = await reopenAndRestore();

      expect(restored.calls, hasLength(1));
      expect(restored.calls.single.isResume, isTrue);
      expect(
        repo.findWorkItem('work-legacy-null')!.state,
        SessionWorkState.resuming,
      );
      // Recovery must not fabricate root evidence for the legacy row.
      final row = state.db.select(
        'SELECT * FROM messages WHERE session_id = ? AND request_id = ?',
        [sessionId, 'req-legacy-null'],
      ).single;
      expect(row['message_id'], isNull);
      expect(MessageHistoryIdentity.fromRow(row).metadata?['root_acceptance'], isNull);
    },
  );

  test(
    'recovery bootstraps the oldest queued promoted batch member in FIFO '
    'order after reopen',
    () async {
      seedRunningWork(
        workItemId: 'work-queued-later',
        requestId: 'req-queued-later',
      );
      repo.transitionWorkItemState(
        workItemId: 'work-queued-later',
        fromState: SessionWorkState.running,
        toState: SessionWorkState.cancelled,
      );
      repo.enqueueWorkItem(
        workItemId: 'work-promoted-second',
        sessionId: sessionId,
        requestId: 'req-promoted-second',
        state: SessionWorkState.queued,
        payload: const {
          'message': 'second',
          'eventMetadata': {'request_id': 'req-promoted-second'},
        },
      );
      repo.enqueueWorkItem(
        workItemId: 'work-promoted-first',
        sessionId: sessionId,
        requestId: 'req-promoted-first',
        state: SessionWorkState.queued,
        payload: const {
          'message': 'first',
          'eventMetadata': {'request_id': 'req-promoted-first'},
        },
      );
      state.db.execute(
        'UPDATE session_work_items SET sequence = 2 WHERE work_item_id = ?',
        ['work-promoted-second'],
      );
      state.db.execute(
        'UPDATE session_work_items SET sequence = 1 WHERE work_item_id = ?',
        ['work-promoted-first'],
      );

      final restored = await reopenAndRestore();

      expect(restored.calls, hasLength(1));
      expect(restored.calls.single.request.requestId, 'req-promoted-first');
      expect(restored.calls.single.isResume, isFalse);
      expect(
        repo.findWorkItem('work-promoted-first')!.state,
        SessionWorkState.running,
      );
      expect(
        repo.findWorkItem('work-promoted-second')!.state,
        SessionWorkState.queued,
      );
    },
  );
}
