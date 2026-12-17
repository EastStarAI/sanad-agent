import 'package:mockito/mockito.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_snapshot_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/session_execution_state_coordinator.dart';
import 'package:sanad_agent/evolution/db/runtime/session_work_item_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/runtime/terminal_turn_publication_stage.dart';
import 'package:test/test.dart';

import '../interfaces_test.mocks.dart';

void main() {
  const runId = 'stage-run';
  const generation = 2;
  const workItemId = 'stage-work';
  late AgentStateDatabase state;
  late SessionManager sessions;
  late PersistedRuntimeStateRepository repo;
  late SessionWorkItemRepository workItems;
  late SessionExecutionStateCoordinator coordinator;
  late MockAgentRunner runner;
  late String sessionId;
  late int baseRevision;

  void stubRunner() {
    when(runner.currentModelStepId).thenReturn('step-1');
    when(runner.lastUsage).thenReturn(const {'output_tokens': 3});
    when(runner.runtimeMs).thenReturn(25);
    when(runner.activeModel).thenReturn('mock-model');
    when(runner.activeModelDisplay).thenReturn('Mock Model');
    when(runner.activeProvider).thenReturn('mock-provider');
    when(runner.markProviderResponseTerminalCommitted()).thenReturn(null);
  }

  void ownWork() {
    workItems.insertWorkItem(
      SessionWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        requestId: 'req-stage',
        sequence: 1,
        attempt: 0,
        state: SessionWorkState.running,
        createdAt: DateTime.utc(2026, 9, 15),
        updatedAt: DateTime.utc(2026, 9, 15),
      ),
    );
    coordinator.bindRunOwnership(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: runId,
      generation: generation,
    );
  }

  int revision() =>
      state.db
              .select(
                'SELECT history_revision FROM sessions WHERE session_id = ?',
                [sessionId],
              )
              .first['history_revision']
          as int;

  int assistantRows() =>
      state.db
              .select(
                "SELECT COUNT(*) AS c FROM messages WHERE session_id = ? AND json_extract(data, '\$.role') = 'assistant'",
                [sessionId],
              )
              .first['c']
          as int;

  Message terminalMessage(String content) => Message(
    role: MessageRole.assistant,
    content: content,
    metadata: const {'run_id': runId, 'model': 'mock-model'},
  );

  Future<bool> publish({
    required Message message,
    required void Function(GatewayResponse response) emitResponse,
    PersistedRuntimeStateRepository? overrideRepo,
  }) {
    return const TerminalTurnPublicationStage().commitAndPublish(
      sessionId: sessionId,
      platformId: 'macos',
      runId: runId,
      generation: generation,
      workItemId: workItemId,
      turnId: 'turn-stage',
      terminalMessage: message,
      contextUsage: const {'window': 1000},
      contextTokens: 12,
      repo: overrideRepo ?? repo,
      sessionManager: sessions,
      agentRunner: runner,
      emitResponse: emitResponse,
    );
  }

  setUp(() {
    state = AgentStateDatabase.inMemory();
    getIt.allowReassignment = true;
    getIt.registerSingleton<AgentStateDatabase>(state);
    SessionManager.resetForTesting();
    sessions = SessionManager();
    final session = sessions.createSession('model');
    sessionId = session.sessionId;
    final rootWrite = sessions.saveSessionHistory(sessionId, [
      Message(
        role: MessageRole.user,
        content: 'hello',
        metadata: const {
          'message_id': 'root-1',
          'turn_id': 'turn-stage',
          'request_id': 'req-stage',
        },
      ),
    ])!;
    baseRevision = rootWrite.committedRevision;
    workItems = SessionWorkItemRepository(state);
    coordinator = SessionExecutionStateCoordinator(
      state: state,
      workItems: workItems,
      snapshots: SessionExecutionSnapshotRepository(state),
    );
    repo = PersistedRuntimeStateRepository.fromState(state);
    ownWork();
    runner = MockAgentRunner();
    stubRunner();
  });

  tearDown(() {
    getIt.reset();
    SessionManager.resetForTesting();
    state.dispose();
  });

  test('durable assistant and cache delta are visible inside synchronous emit', () async {
    GatewayResponse? emitted;
    bool? durableVisibleInsideEmit;
    SessionHistoryReadInfo? readInsideEmit;
    Message? cachedLastInsideEmit;
    var emitCalls = 0;

    final result = await publish(
      message: terminalMessage('final answer'),
      emitResponse: (response) {
        emitCalls++;
        emitted = response;
        durableVisibleInsideEmit = assistantRows() == 1;
        final loaded = sessions.getSession(
          sessionId,
          onHistoryRead: (info) => readInsideEmit = info,
        );
        cachedLastInsideEmit = loaded?.messages.last;
      },
    );

    expect(result, isTrue);
    expect(emitCalls, 1);
    expect(durableVisibleInsideEmit, isTrue);
    expect(readInsideEmit?.cacheHit, isTrue);
    expect(cachedLastInsideEmit?.content, 'final answer');
    expect(emitted?.isComplete, isTrue);
    expect(emitted?.message.content, 'final answer');
    expect(emitted?.message.metadata?['terminal_work_item_id'], workItemId);
    expect(emitted?.model, 'mock-model');
    expect(emitted?.contextTokens, 12);
    expect(emitted?.usage, const {'output_tokens': 3});
    expect(revision(), baseRevision + 1);
    expect(workItems.findWorkItem(workItemId)?.state, SessionWorkState.completed);
    expect(sessions.hasInFlightSnapshot(sessionId), isFalse);
  });

  test('publish failure after commit never repeats persistence', () async {
    var emitCalls = 0;
    final result = await publish(
      message: terminalMessage('saved once'),
      emitResponse: (_) {
        emitCalls++;
        throw StateError('client stream closed');
      },
    );

    expect(result, isTrue);
    expect(emitCalls, 1);
    expect(assistantRows(), 1);
    expect(revision(), baseRevision + 1);
    expect(workItems.findWorkItem(workItemId)?.state, SessionWorkState.completed);
  });

  test('database rollback emits error, keeps work running, and publishes no assistant', () async {
    state.db.execute(
      '''
      CREATE TRIGGER block_terminal_insert
      BEFORE INSERT ON messages
      BEGIN
        SELECT RAISE(ABORT, 'simulated database rollback');
      END;
      ''',
    );
    final emitted = <GatewayResponse>[];
    final result = await publish(
      message: terminalMessage('must not persist'),
      emitResponse: emitted.add,
    );

    expect(result, isFalse);
    expect(emitted.length, 1);
    expect(
      emitted.single.message.content,
      'Error: The final response could not be saved safely. The request remains recoverable.',
    );
    expect(emitted.single.isComplete, isTrue);
    expect(assistantRows(), 0);
    expect(revision(), baseRevision);
    expect(workItems.findWorkItem(workItemId)?.state, SessionWorkState.running);
    expect(sessions.getInFlightSnapshot(sessionId), isNull);
  });

  test('blocked recovery-owned work commits nothing and emits nothing', () async {
    workItems.transitionWorkItemState(
      workItemId: workItemId,
      fromState: SessionWorkState.running,
      toState: SessionWorkState.blocked,
    );
    final emitted = <GatewayResponse>[];
    final result = await publish(
      message: terminalMessage('blocked final'),
      emitResponse: emitted.add,
    );

    expect(result, isFalse);
    expect(emitted, isEmpty);
    expect(assistantRows(), 0);
    expect(revision(), baseRevision);
    expect(workItems.findWorkItem(workItemId)?.state, SessionWorkState.blocked);
  });

  test('cancelled work before transaction commits nothing and emits nothing', () async {
    workItems.transitionWorkItemState(
      workItemId: workItemId,
      fromState: SessionWorkState.running,
      toState: SessionWorkState.cancelled,
    );
    final emitted = <GatewayResponse>[];
    final result = await publish(
      message: terminalMessage('late final'),
      emitResponse: emitted.add,
    );

    expect(result, isFalse);
    expect(emitted, isEmpty);
    expect(assistantRows(), 0);
    expect(revision(), baseRevision);
  });

  test('empty response still commits one durable row and publishes the durable assistant', () async {
    GatewayResponse? emitted;
    var emitCalls = 0;
    final result = await publish(
      message: terminalMessage(''),
      emitResponse: (response) {
        emitCalls++;
        emitted = response;
      },
    );

    expect(result, isTrue);
    expect(emitCalls, 1);
    expect(assistantRows(), 1);
    expect(revision(), baseRevision + 1);
    expect(emitted?.message.role, MessageRole.assistant);
    expect(emitted?.message.content, '');
    expect(emitted?.message.metadata?['terminal_work_item_id'], workItemId);
    SessionHistoryReadInfo? read;
    sessions.getSession(sessionId, onHistoryRead: (info) => read = info);
    expect(read?.cacheHit, isTrue);
  });

  test('stale ownership leaves durable history untouched', () async {
    final staleRepo = repo;
    // Re-bind ownership to another generation so this commit is stale.
    coordinator.bindRunOwnership(
      sessionId: sessionId,
      workItemId: workItemId,
      runId: 'newer-run',
      generation: generation + 1,
    );
    final emitted = <GatewayResponse>[];
    final result = await publish(
      message: terminalMessage('stale final'),
      emitResponse: emitted.add,
      overrideRepo: staleRepo,
    );

    expect(result, isFalse);
    expect(emitted, isEmpty);
    expect(assistantRows(), 0);
    expect(revision(), baseRevision);
  });
}
