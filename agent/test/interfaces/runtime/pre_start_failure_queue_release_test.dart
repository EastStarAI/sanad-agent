/// Task 125 (G2 defect 1): a turn that fails before the engine's typed
/// recovery must never hold the session queue.
///
/// Drives the real `SessionRunOrchestrator` admission path, the real
/// `SessionTurnExecutor`, `AgentRunner`, `LocalRuntimeOrchestrator`,
/// `RuntimeRecoveryService` and the SQLite-backed durable execution state. The
/// pre-start failure is a real one: the turn names an execution root whose
/// directory no longer exists, so runtime-context construction throws before
/// any provider call.
library;

import 'dart:async';
import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy_store.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/runtime/runtime_context_builder.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_resume_service.dart';
import 'package:test/test.dart';

class _RecordingAdapter implements LLMAdapter {
  int calls = 0;

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    calls++;
    return AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'ok'),
    );
  }

  @override
  Stream<AgentResponse> generateStream(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    yield await generateResponse(history, options: options);
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 4096;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];
}

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

void main() {
  const providerId = 'inst-g2';
  const modelId = 'g2-model';

  late Directory tempDir;
  late String missingExecutionRoot;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late RuntimeRecoveryService recovery;
  late _RecordingAdapter adapter;
  late SessionRunOrchestrator orchestrator;
  late List<GatewayResponse> responses;
  late StreamSubscription<GatewayResponse> responseSub;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('g2_pre_start_');
    Directory('${tempDir.path}/memories').createSync(recursive: true);
    final gone = Directory('${tempDir.path}/deleted-root')..createSync();
    missingExecutionRoot = gone.path;
    gone.deleteSync();
    setSanadHomeOverride(tempDir.path);
    await getIt.reset();
    SessionManager.resetForTesting();
    getIt.allowReassignment = true;

    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    runtime = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
    final repo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(repo);
    repo.createInstance(
      ProviderInstance(
        id: providerId,
        templateId: kCustomProviderTemplateId,
        displayName: 'G2 provider',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: modelId,
        status: InstanceStatus.ready,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
    sessions = SessionManager();
    getIt.registerSingleton<SessionManager>(sessions);
    getIt.registerSingleton<Config>(Config());
    recovery = RuntimeRecoveryService(repo, ProviderRateLimiter())
      ..attachPersistedState(runtime);
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);

    final workspace = LocalWorkspaceRuntimeService(
      sanadHomePath: tempDir.path,
      currentWorkingDirectory: tempDir.path,
    );
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(workspace);
    final catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: workspace,
      mcpRuntimeManager: _NoopMcpRuntimeManager(),
    );
    getIt.registerSingleton<LocalRuntimeCatalog>(catalog);
    getIt.registerSingleton<LocalRuntimeOrchestrator>(
      LocalRuntimeOrchestrator(workspace, catalog),
    );

    adapter = _RecordingAdapter();
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (sessionId, _) => AgentRunner(
        adapter,
        ToolsRegistry(),
        sessions,
        existingSessionId: sessionId,
      ),
    );
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    responses = [];
    responseSub = orchestrator.responses.listen(responses.add);
  });

  tearDown(() async {
    await responseSub.cancel();
    await getIt.reset();
    SessionManager.resetForTesting();
    state.dispose();
    setSanadHomeOverride(null);
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  AgentTurnRequest request(
    String sessionId,
    String requestId, {
    String message = 'hi',
    String? executionRoot,
  }) => AgentTurnRequest(
    sessionId: sessionId,
    message: message,
    providerInstanceId: providerId,
    model: modelId,
    requestId: requestId,
    metadata: {'execution_root': ?executionRoot},
  );

  GatewayEvent think(
    String sessionId,
    String requestId, {
    String message = 'hi',
    String? executionRoot,
  }) => GatewayEvent(
    sessionId: sessionId,
    platformId: 'client',
    message: Message(role: MessageRole.user, content: message),
    runId: requestId,
    turnRequest: request(
      sessionId,
      requestId,
      message: message,
      executionRoot: executionRoot,
    ),
  );

  Future<void> createSession(String sessionId) => orchestrator.handleEvent(
    GatewayEvent(
      sessionId: sessionId,
      platformId: 'client',
      type: 'create_session',
      message: Message(role: MessageRole.user, content: ''),
      metadata: {
        'payload': {'request_id': 'create-$sessionId'},
      },
      runId: 'create-$sessionId',
      turnRequest: request(sessionId, 'create-$sessionId', message: ''),
    ),
  );

  Future<GatewayResponse> terminalFor(String runId) async {
    for (var i = 0; i < 400; i++) {
      final terminal = responses.where(
        (r) =>
            r.isComplete &&
            !r.isSessionCreated &&
            r.message.role == MessageRole.assistant &&
            r.runId == runId,
      );
      if (terminal.isNotEmpty) return terminal.last;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('no terminal response for $runId');
  }

  /// Waits for [condition] only up to a failure deadline, so a test proves an
  /// absence by its deadline instead of sleeping a fixed delay.
  Future<void> waitUntil(
    bool Function() condition, {
    Duration timeout = const Duration(milliseconds: 500),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  /// Creates one durable queued head and a claim-blocking storage fault.
  void seedRestoredHeadWithClaimFault(String sessionId, String requestId) {
    runtime.insertWorkItem(
      SessionWorkItem(
        workItemId: 'work-$requestId',
        sessionId: sessionId,
        requestId: requestId,
        sequence: 1,
        state: SessionWorkState.queued,
        attempt: 0,
        payload: {
          'message': 'start me',
          'eventMetadata': const <String, dynamic>{},
          'runId': requestId,
        },
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
    state.db.execute('CREATE TABLE claim_fault (id INTEGER PRIMARY KEY)');
    state.db.execute('INSERT INTO claim_fault (id) VALUES (1)');
    state.db.execute('''
      CREATE TRIGGER fail_claim
      BEFORE UPDATE ON session_work_items
      WHEN (SELECT COUNT(*) FROM claim_fault) > 0
      BEGIN
        SELECT RAISE(ABORT, 'claim blocked');
      END;
    ''');
  }

  List<String> classifications(String requestId) => responses
      .where(
        (r) =>
            r.message.metadata?['canonical_event_type'] ==
                'session.message_classified' &&
            (r.message.metadata?['canonical_payload'] as Map?)?['request_id'] ==
                requestId,
      )
      .map(
        (r) =>
            (r.message.metadata!['canonical_payload'] as Map)['classification']
                as String,
      )
      .toList();

  test(
    'a pre-start failure terminalizes its own work item with a typed outcome '
    'and the next message runs instead of queuing forever',
    () async {
      const sessionId = 's-g2-pre-start';
      await createSession(sessionId);

      await orchestrator.handleEvent(
        think(sessionId, 'req-fails', executionRoot: missingExecutionRoot),
      );
      final failed = await terminalFor('req-fails');

      // A typed terminal outcome the Client and CLI can show.
      expect(failed.message.metadata?['error_code'], 'turn_failed');
      expect(failed.message.content, startsWith('Error:'));
      expect(adapter.calls, 0, reason: 'the failure happened before dispatch');

      // Durable state: the failed owner is terminal, nothing holds the queue.
      final failedItem = runtime.workItems.findByRequestId(
        sessionId,
        'req-fails',
      );
      expect(failedItem?.state, SessionWorkState.cancelled);
      expect(runtime.findActiveWorkItem(sessionId), isNull);
      expect(orchestrator.isSessionBusy(sessionId), isFalse);
      expect(
        recovery.activeNotice(sessionId),
        isNull,
        reason: 'no blocked notice advertises a Retry that cannot work',
      );

      // The next message is admitted and executed, not queued behind it.
      await orchestrator.handleEvent(think(sessionId, 'req-next'));
      final next = await terminalFor('req-next');
      expect(next.message.metadata?['error_code'], isNull);
      expect(next.message.content, contains('ok'));
      expect(classifications('req-next'), ['think']);
      expect(adapter.calls, 1);
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-next')?.state,
        SessionWorkState.completed,
      );
    },
  );

  test('work queued behind a pre-start failure drains in FIFO order', () async {
    const sessionId = 's-g2-fifo';
    await createSession(sessionId);

    // Hold the session busy so the failing turn and its follow-up queue in
    // order, then release it and let the queue drain.
    orchestrator.debugMarkSessionBusy(sessionId);
    await orchestrator.handleEvent(
      think(sessionId, 'req-q-fails', executionRoot: missingExecutionRoot),
    );
    await orchestrator.handleEvent(think(sessionId, 'req-q-next'));
    await Future<void>.delayed(Duration.zero);
    expect(classifications('req-q-fails'), ['queue']);
    expect(classifications('req-q-next'), ['queue']);
    orchestrator.debugClearSessionBusy(sessionId);
    orchestrator.debugExitCompactionBarrier(sessionId);

    final failed = await terminalFor('req-q-fails');
    expect(failed.message.metadata?['error_code'], 'turn_failed');
    final next = await terminalFor('req-q-next');
    expect(next.message.content, contains('ok'));
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-q-fails')?.state,
      SessionWorkState.cancelled,
    );
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-q-next')?.state,
      SessionWorkState.completed,
    );
    expect(runtime.findActiveWorkItem(sessionId), isNull);
  });

  test(
    'Transient claim failure preserves head and drains once without another '
    'Send',
    () async {
      const sessionId = 's-g3-claim';
      await createSession(sessionId);

      // Park the session busy so the next Send is durably queued.
      orchestrator.debugMarkSessionBusy(sessionId);
      await orchestrator.handleEvent(think(sessionId, 'req-queued'));
      await Future<void>.delayed(Duration.zero);
      expect(classifications('req-queued'), ['queue']);
      expect(orchestrator.getQueuedEvents(sessionId), hasLength(1));

      // Storage fault: the claim UPDATE aborts while the marker row exists.
      state.db.execute('CREATE TABLE claim_fault (id INTEGER PRIMARY KEY)');
      state.db.execute('INSERT INTO claim_fault (id) VALUES (1)');
      state.db.execute('''
        CREATE TRIGGER fail_claim
        BEFORE UPDATE ON session_work_items
        WHEN (SELECT COUNT(*) FROM claim_fault) > 0
        BEGIN
          SELECT RAISE(ABORT, 'claim blocked');
        END;
      ''');

      orchestrator.debugClearSessionBusy(sessionId);
      orchestrator.debugExitCompactionBarrier(sessionId);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(adapter.calls, 0, reason: 'a failed claim never dispatches');
      expect(
        orchestrator.getQueuedEvents(sessionId).map((event) => event.runId),
        ['req-queued'],
        reason: 'the accepted head is never dequeued on failure',
      );
      expect(
        runtime.workItems
            .findAllWorkItems(sessionId)
            .firstWhere((item) => item.requestId == 'req-queued')
            .state,
        SessionWorkState.queued,
      );

      // Fault clears: the bounded re-drive drains the same head exactly once.
      state.db.execute('DELETE FROM claim_fault');
      final terminal = await terminalFor('req-queued');
      expect(terminal.message.content, contains('ok'));
      expect(adapter.calls, 1);
      expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
      expect(
        runtime.workItems
            .findAllWorkItems(sessionId)
            .firstWhere((item) => item.requestId == 'req-queued')
            .state,
        SessionWorkState.completed,
      );
    },
  );

  test(
    'startup claim failure re-drives the restored head once without another '
    'Send',
    () async {
      const sessionId = 's-startup-claim';
      const requestId = 'req-startup-claim';
      await createSession(sessionId);
      seedRestoredHeadWithClaimFault(sessionId, requestId);

      await orchestrator.restorePersistedState();
      expect(adapter.calls, 0, reason: 'a failed claim never dispatches');
      expect(
        orchestrator.getQueuedEvents(sessionId).map((event) => event.runId),
        [requestId],
        reason: 'the restored head stays in its FIFO place',
      );

      // Fault clears: the bounded re-drive drains the restored head once.
      state.db.execute('DELETE FROM claim_fault');
      final terminal = await terminalFor(requestId);
      expect(terminal.message.content, contains('ok'));
      expect(adapter.calls, 1);
      expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
      expect(
        runtime.workItems.findByRequestId(sessionId, requestId)?.state,
        SessionWorkState.completed,
      );
    },
  );

  test(
    'a retried startup claim starts no turn while a controlled restart drain '
    'is active',
    () async {
      const sessionId = 's-startup-drain';
      const requestId = 'req-startup-drain';
      await createSession(sessionId);
      seedRestoredHeadWithClaimFault(sessionId, requestId);

      await orchestrator.restorePersistedState();
      expect(adapter.calls, 0);

      // The retry window now overlaps an active restart drain.
      orchestrator.beginControlledRestartDrain();
      addTearDown(orchestrator.cancelControlledRestartDrain);
      state.db.execute('DELETE FROM claim_fault');
      await waitUntil(
        () =>
            adapter.calls > 0 ||
            runtime.workItems.findByRequestId(sessionId, requestId)?.state !=
                SessionWorkState.queued,
      );

      expect(adapter.calls, 0, reason: 'a restart drain freezes the queue');
      expect(
        runtime.workItems.findByRequestId(sessionId, requestId)?.state,
        SessionWorkState.queued,
      );

      // Ending the drain hands the retained head back to the normal drain.
      orchestrator.cancelControlledRestartDrain();
      final terminal = await terminalFor(requestId);
      expect(terminal.message.content, contains('ok'));
      expect(adapter.calls, 1);
    },
  );

  test('a pending startup claim retry does nothing after dispose', () async {
    const sessionId = 's-startup-dispose';
    const requestId = 'req-startup-dispose';
    await createSession(sessionId);
    seedRestoredHeadWithClaimFault(sessionId, requestId);

    await orchestrator.restorePersistedState();
    expect(adapter.calls, 0);

    orchestrator.dispose();
    state.db.execute('DELETE FROM claim_fault');
    await waitUntil(
      () =>
          adapter.calls > 0 ||
          runtime.workItems.findByRequestId(sessionId, requestId)?.state !=
              SessionWorkState.queued,
    );

    expect(adapter.calls, 0, reason: 'a disposed runtime starts nothing');
    expect(
      runtime.workItems.findByRequestId(sessionId, requestId)?.state,
      SessionWorkState.queued,
    );
  });

  test('exhausted storage keeps the queue instead of rejecting the Send',
      () async {
    const sessionId = 's-g3-exhausted';
    await createSession(sessionId);

    orchestrator.debugMarkSessionBusy(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-queued'));
    await Future<void>.delayed(Duration.zero);
    expect(classifications('req-queued'), ['queue']);

    state.db.execute('CREATE TABLE claim_fault (id INTEGER PRIMARY KEY)');
    state.db.execute('INSERT INTO claim_fault (id) VALUES (1)');
    state.db.execute('''
      CREATE TRIGGER fail_claim
      BEFORE UPDATE ON session_work_items
      WHEN (SELECT COUNT(*) FROM claim_fault) > 0
      BEGIN
        SELECT RAISE(ABORT, 'claim blocked');
      END;
    ''');

    orchestrator.debugClearSessionBusy(sessionId);
    orchestrator.debugExitCompactionBarrier(sessionId);
    // Let the bounded re-drive exhaust itself.
    await Future<void>.delayed(const Duration(milliseconds: 600));

    expect(adapter.calls, 0);
    expect(
      orchestrator.getQueuedEvents(sessionId).map((event) => event.runId),
      ['req-queued'],
      reason: 'an exhausted claim keeps the queue',
    );
    expect(
      runtime.workItems
          .findAllWorkItems(sessionId)
          .firstWhere((item) => item.requestId == 'req-queued')
          .state,
      SessionWorkState.queued,
    );
    expect(
      responses.where(
        (response) =>
            (response.message.metadata?['canonical_payload']
                as Map?)?['code'] ==
            'replacement_refused',
      ),
      isEmpty,
      reason: 'the accepted Send is never rejected by a storage failure',
    );
  });

  test(
    'a live background task holds the queue and its last release re-drives it',
    () async {
      const sessionId = 's-background-hold';
      await createSession(sessionId);
      final background = ToolBackgroundRegistry(
        repository: runtime.backgroundTasks,
        busySessions: orchestrator.busySessions,
      );
      final task = background.register(
        sessionId: sessionId,
        toolCall: ToolCall(
          id: 'bg-call',
          name: 'shell_execute',
          arguments: const {},
        ),
        runId: 'bg-run',
        generation: 1,
      );

      await orchestrator.handleEvent(think(sessionId, 'req-held-by-task'));
      await Future<void>.delayed(Duration.zero);
      expect(classifications('req-held-by-task'), ['queue']);
      expect(adapter.calls, 0, reason: 'the running task holds the queue');

      // The task ends: the last hold ends and re-drives the queued head.
      background.release(task);
      final terminal = await terminalFor('req-held-by-task');
      expect(terminal.message.content, contains('ok'));
      expect(adapter.calls, 1);
      expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
    },
  );

  test('a failed resume stays blocked but resumable: the orchestrator records '
      'the suspended state so Retry can claim it', () async {
    final sessionId = sessions
        .createSession(modelId, providerId: providerId)
        .sessionId;
    runtime.admitWorkItem(
      workItemId: 'work-resume',
      sessionId: sessionId,
      requestId: 'req-resume',
      providerInstanceId: providerId,
      modelId: modelId,
      payload: {'message': 'resume me'},
    );
    final recorded = <String?>[];
    final executor = SessionTurnExecutor(
      emitResponse: responses.add,
      getPersistedState: () => runtime,
    );
    final resumeRequest = request(
      sessionId,
      'req-resume',
      message: 'resume me',
      executionRoot: missingExecutionRoot,
    );
    await executor.runTurn(
      event: think(
        sessionId,
        'req-resume',
        message: 'resume me',
        executionRoot: missingExecutionRoot,
      ),
      turnRequest: resumeRequest,
      agentRunner: getIt<AgentRunner>(param1: sessionId),
      workItemId: 'work-resume',
      isResume: true,
      onRecoveryRequired: (_, request, _, workItemId) =>
          recorded.add(workItemId),
      onTurnComplete: () {},
    );

    expect(
      runtime.findWorkItem('work-resume')?.state,
      SessionWorkState.blocked,
    );
    expect(
      recovery.activeNotice(sessionId)?.status,
      RuntimeNoticeStatus.blocked,
    );
    expect(recorded, [
      'work-resume',
    ], reason: 'a blocked resume must own a SuspendedRun so Retry works');
  });

  test(
    'a suspended permission answer with a deleted root settles idle, Stop '
    'and the next turn work, and a second restore replays nothing',
    () async {
      const sessionId = 's-missing-answer';
      const requestId = 'req-perm-missing';
      const toolCallId = 'call-perm-missing';
      const workItemId = 'work-missing-answer';
      await createSession(sessionId);
      final now = DateTime.now().toUtc();
      sessions.saveSessionMetadata(sessionId, {
        ...?sessions.getSessionMetadata(sessionId),
        'execution_root': missingExecutionRoot,
        'model': modelId,
      });
      sessions.saveSuspendedCheckpoint(
        SuspendedCheckpoint(
          checkpointId: 'checkpoint-perm-missing',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          status: 'awaiting_permission',
          toolArguments: const {'command': 'echo never'},
          permissionPayload: const {'command': 'echo never'},
          createdAt: now,
          updatedAt: now,
        ),
      );
      runtime.insertWorkItem(
        SessionWorkItem(
          workItemId: workItemId,
          sessionId: sessionId,
          requestId: 'turn-missing-answer',
          sequence: 0,
          state: SessionWorkState.waiting,
          attempt: 0,
          continuationMetadata: const {
            'owner_run_id': 'run-missing-answer',
            'owner_generation': 1,
            'currently_executing_tools': [toolCallId],
          },
          payload: const {
            'message': 'run the command',
            'eventMetadata': <String, dynamic>{},
          },
          createdAt: now,
          updatedAt: now,
        ),
      );
      await orchestrator.restorePersistedState();
      expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);

      final checkpointStore = SuspendedCheckpointStore(
        sessionManager: sessions,
      );
      final permissionManager = PermissionManager(
        policyStore: WorkspacePolicyStore(),
        platformRuntimeBridge: PlatformRuntimeBridge(),
        checkpointStore: checkpointStore,
      );
      final service = SuspendedResumeService(
        checkpointStore: checkpointStore,
        sessionManager: sessions,
        runtimeCatalog: getIt<LocalRuntimeCatalog>(),
        runtimeContextBuilder: const RuntimeContextBuilder(),
        workspaceRuntimeService: getIt<LocalWorkspaceRuntimeService>(),
        permissionManager: permissionManager,
        persistedState: runtime,
        onTerminalCommitted: (id) =>
            orchestrator.reconcilePersistedSuspendedTerminal(id),
      );
      final emitted = <GatewayResponse>[];
      final resumed = await service.resumeFromDecision(
        requestId: requestId,
        decision: const {'allowed': false},
        emitResponse: (response) async => emitted.add(response),
      );

      expect(resumed, isTrue);
      expect(emitted, hasLength(1));
      expect(emitted.single.isComplete, isTrue);
      expect(emitted.single.message.metadata?['error_code'], 'turn_failed');
      expect(
        emitted.single.message.content,
        contains('Execution root directory does not exist'),
      );
      expect(adapter.calls, 0, reason: 'no model request for the failure answer');
      expect(sessions.getSuspendedCheckpointByRequestId(requestId), isNull);
      expect(
        runtime.findWorkItem(workItemId)?.state,
        SessionWorkState.cancelled,
      );
      expect(runtime.findActiveWorkItem(sessionId), isNull);
      expect(orchestrator.isSessionBusy(sessionId), isFalse);
      expect(orchestrator.hasSuspendedEvent(sessionId), isFalse);

      await orchestrator.requestStop(sessionId);
      expect(orchestrator.isSessionBusy(sessionId), isFalse);

      final secondOrchestrator = SessionRunOrchestrator();
      await secondOrchestrator.restorePersistedState();
      expect(secondOrchestrator.hasSuspendedEvent(sessionId), isFalse);
      expect(adapter.calls, 0, reason: 'a second restart replays nothing');

      Directory(missingExecutionRoot).createSync(recursive: true);
      await orchestrator.handleEvent(think(sessionId, 'req-after-missing'));
      final next = await terminalFor('req-after-missing');
      expect(next.message.content, contains('ok'));
      expect(next.message.metadata?['error_code'], isNull);
      expect(adapter.calls, 1, reason: 'the retried turn reaches the model');
    },
  );

  test(
    'a suspended answer whose registered workspace folder was deleted uses '
    'the existing workspace failure text and settles idle once',
    () async {
      const sessionId = 's-missing-workspace-answer';
      const requestId = 'req-workspace-missing';
      const toolCallId = 'call-workspace-missing';
      const workItemId = 'work-workspace-missing';
      await createSession(sessionId);
      final workspace = getIt<LocalWorkspaceRuntimeService>();
      final created = await workspace.createWorkspace(
        name: 'gone-workspace',
        path: missingExecutionRoot,
      );
      final workspaceId = created['id'] as String;
      Directory(missingExecutionRoot).deleteSync(recursive: true);
      final now = DateTime.now().toUtc();
      sessions.saveSessionMetadata(sessionId, {
        ...?sessions.getSessionMetadata(sessionId),
        'workspace_id': workspaceId,
        'model': modelId,
      });
      sessions.saveSuspendedCheckpoint(
        SuspendedCheckpoint(
          checkpointId: 'checkpoint-workspace-missing',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          status: 'awaiting_permission',
          toolArguments: const {'command': 'echo never'},
          permissionPayload: const {'command': 'echo never'},
          createdAt: now,
          updatedAt: now,
        ),
      );
      runtime.insertWorkItem(
        SessionWorkItem(
          workItemId: workItemId,
          sessionId: sessionId,
          requestId: 'turn-workspace-missing',
          sequence: 0,
          state: SessionWorkState.waiting,
          attempt: 0,
          continuationMetadata: {
            'owner_run_id': 'run-workspace-missing',
            'owner_generation': 1,
            'currently_executing_tools': [toolCallId],
          },
          payload: const {
            'message': 'run the command',
            'eventMetadata': <String, dynamic>{},
          },
          createdAt: now,
          updatedAt: now,
        ),
      );
      await orchestrator.restorePersistedState();

      final checkpointStore = SuspendedCheckpointStore(
        sessionManager: sessions,
      );
      final service = SuspendedResumeService(
        checkpointStore: checkpointStore,
        sessionManager: sessions,
        runtimeCatalog: getIt<LocalRuntimeCatalog>(),
        runtimeContextBuilder: const RuntimeContextBuilder(),
        workspaceRuntimeService: workspace,
        permissionManager: PermissionManager(
          policyStore: WorkspacePolicyStore(),
          platformRuntimeBridge: PlatformRuntimeBridge(),
          checkpointStore: checkpointStore,
        ),
        persistedState: runtime,
        onTerminalCommitted: (id) =>
            orchestrator.reconcilePersistedSuspendedTerminal(id),
      );
      final emitted = <GatewayResponse>[];
      final resumed = await service.resumeFromDecision(
        requestId: requestId,
        decision: const {'allowed': false},
        emitResponse: (response) async => emitted.add(response),
      );

      expect(resumed, isTrue);
      expect(emitted, hasLength(1));
      expect(emitted.single.message.metadata?['error_code'], 'turn_failed');
      expect(
        emitted.single.message.content,
        contains('Workspace folder is unavailable. Reconnect it before continuing.'),
      );
      expect(adapter.calls, 0);
      expect(sessions.getSuspendedCheckpointByRequestId(requestId), isNull);
      expect(
        runtime.findWorkItem(workItemId)?.state,
        SessionWorkState.cancelled,
      );
      expect(runtime.findActiveWorkItem(sessionId), isNull);
      expect(orchestrator.isSessionBusy(sessionId), isFalse);
      expect(orchestrator.hasSuspendedEvent(sessionId), isFalse);
    },
  );
}
