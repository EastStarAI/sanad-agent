/// Early root acceptance: root evidence, echo, duplicate/conflict/expired
/// dispositions through the request-correlated typed refusal path.
library;

import 'dart:async';
import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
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
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/turn_acceptance_coordinator.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/root_acceptance_evidence.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/engine/runtime/history_heal_repair_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:test/test.dart';

class _RecordingAdapter implements LLMAdapter {
  int calls = 0;
  Completer<void>? gate;
  void Function()? onGenerate;

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    calls++;
    onGenerate?.call();
    if (gate != null) await gate!.future;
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
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late RuntimeRecoveryService recovery;
  late LocalWorkspaceRuntimeService workspace;
  late _RecordingAdapter adapter;
  late SessionRunOrchestrator orchestrator;
  late List<GatewayResponse> responses;
  late StreamSubscription<GatewayResponse> responseSub;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('g2_pre_start_');
    Directory('${tempDir.path}/memories').createSync(recursive: true);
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

    workspace = LocalWorkspaceRuntimeService(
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
    String? workspaceId,
  }) => AgentTurnRequest(
    sessionId: sessionId,
    message: message,
    providerInstanceId: providerId,
    model: modelId,
    requestId: requestId,
    metadata: {
      'execution_root': ?executionRoot,
      'workspace_id': ?workspaceId,
    },
  );

  GatewayEvent think(
    String sessionId,
    String requestId, {
    String message = 'hi',
    String? executionRoot,
    String? workspaceId,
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
      workspaceId: workspaceId,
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

  test('accepted ordinary send persists root evidence and echoes once', () async {
    const sessionId = 's-accept-fresh';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-accept', message: 'hello'));
    await terminalFor('req-accept');

    final messages = sessions.getSession(sessionId)!.messages;
    final roots = messages
        .where(
          (m) =>
              m.role == MessageRole.user &&
              m.metadata?['request_id'] == 'req-accept',
        )
        .toList();
    expect(roots, hasLength(1));
    final evidence = RootAcceptanceEvidence.tryParse(
      roots.single.metadata?[RootAcceptanceEvidence.metadataKey],
    );
    expect(evidence, isNotNull);
    expect(evidence!.source, RootAcceptanceSource.ordinary);
    expect(evidence.requestId, 'req-accept');
    expect(evidence.messageId, isNotEmpty);
    expect(evidence.turnId, isNotEmpty);
    expect(evidence.workItemId, isNotNull);
    expect(evidence.attempt, 0);
    expect(adapter.calls, 1);
    final echoes = responses.where(
      (r) =>
          r.message.role == MessageRole.user &&
          r.message.metadata?['request_id'] == 'req-accept',
    );
    expect(echoes, hasLength(1));
  });

  test('Stop before acceptance prevents a late root and producer echo', () async {
    const sessionId = 's-accept-stop-before';
    await createSession(sessionId);
    final runner = getIt<AgentRunner>(param1: sessionId);
    final before = runner.history.length;
    var echoes = 0;
    final outcome = const TurnAcceptanceCoordinator().accept(
      runner: runner,
      sessionManager: sessions,
      persistedState: runtime,
      sessionId: sessionId,
      runId: 'run-stop-before',
      generation: 1,
      workItemId: null,
      requestId: 'req-stop-before',
      content: 'late root',
      attachmentIds: const [],
      isResume: false,
      rootPrecommitted: false,
      isOwnerCurrent: () => false,
      emitEcho: (_) => echoes++,
    );
    expect(outcome.disposition, TurnAcceptanceDisposition.stopped);
    expect(outcome.shouldProceed, isFalse);
    expect(echoes, 0);
    expect(runner.history.length, before);
    expect(
      sessions
          .getSession(sessionId)!
          .messages
          .where((m) => m.metadata?['request_id'] == 'req-stop-before'),
      isEmpty,
    );
  });

  test(
    'root and one echo precede the first provider request; Stop releases the '
    'next generation and keeps the duplicate bounded',
    () async {
      const sessionId = 's-accept-barrier';
      await createSession(sessionId);
      var rootAtProvider = false;
      var echoesAtProvider = 0;
      adapter.onGenerate = () {
        rootAtProvider = sessions
            .getSession(sessionId)!
            .messages
            .any(
              (m) =>
                  m.role == MessageRole.user &&
                  m.metadata?['request_id'] == 'req-barrier',
            );
        echoesAtProvider = responses
            .where(
              (r) =>
                  r.message.role == MessageRole.user &&
                  r.message.metadata?['request_id'] == 'req-barrier',
            )
            .length;
      };
      adapter.gate = Completer<void>();
      final firstTurn = orchestrator.handleEvent(
        think(sessionId, 'req-barrier', message: 'held'),
      );
      for (var i = 0; i < 200 && adapter.calls == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(adapter.calls, 1);
      expect(rootAtProvider, isTrue);
      expect(echoesAtProvider, 1);

      final stop = orchestrator.requestStop(sessionId);
      await Future<void>.delayed(Duration.zero);
      adapter.gate!.complete();
      adapter.gate = null;
      await Future.wait([firstTurn, stop]).timeout(
        const Duration(seconds: 5),
      );
      expect(
        sessions
            .getSession(sessionId)!
            .messages
            .where(
              (m) =>
                  m.role == MessageRole.assistant && m.content == 'ok',
            ),
        isEmpty,
      );

      adapter.onGenerate = null;
      await orchestrator.handleEvent(
        think(sessionId, 'req-next-gen', message: 'next'),
      );
      final next = await terminalFor('req-next-gen');
      expect(next.message.content, contains('ok'));
      expect(adapter.calls, 2);
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-next-gen')?.state,
        SessionWorkState.completed,
      );

      final responseStart = responses.length;
      final revisionBefore = sessions.getSessionRecord(sessionId)!.historyRevision;
      await orchestrator.handleEvent(
        think(sessionId, 'req-barrier', message: 'held'),
      );
      await Future<void>.delayed(Duration.zero);
      final duplicate = responses
          .skip(responseStart)
          .where((r) => r.isComplete && r.requestId == 'req-barrier')
          .single;
      expect(duplicate.message.metadata?['error_code'], 'duplicate_request');
      expect(
        sessions.getSessionRecord(sessionId)!.historyRevision,
        revisionBefore,
      );
      expect(adapter.calls, 2);
    },
  );

  test('duplicate while the original turn is still in flight is a no-op', () async {
    const sessionId = 's-accept-inflight';
    await createSession(sessionId);
    adapter.gate = Completer<void>();
    final firstTurn = orchestrator.handleEvent(
      think(sessionId, 'req-inflight', message: 'same'),
    );
    for (var i = 0; i < 200 && adapter.calls == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(adapter.calls, 1);
    final responseStart = responses.length;
    await orchestrator.handleEvent(
      think(sessionId, 'req-inflight', message: 'same'),
    );
    await Future<void>.delayed(Duration.zero);

    final disposition = responses
        .skip(responseStart)
        .where((r) => r.isComplete && r.requestId == 'req-inflight')
        .single;
    expect(disposition.message.metadata?['error_code'], 'duplicate_request');
    final roots = sessions
        .getSession(sessionId)!
        .messages
        .where(
          (m) =>
              m.role == MessageRole.user &&
              m.metadata?['request_id'] == 'req-inflight',
        )
        .toList();
    expect(roots, hasLength(1));
    expect(
      responses
          .where(
            (r) =>
                r.message.role == MessageRole.user &&
                r.message.metadata?['request_id'] == 'req-inflight',
          )
          .length,
      1,
    );
    expect(
      runtime.findAllWorkItems(sessionId).where(
        (item) =>
            item.requestId == 'req-inflight' &&
            item.state == SessionWorkState.running,
      ),
      hasLength(1),
    );
    expect(adapter.calls, 1);

    adapter.gate!.complete();
    adapter.gate = null;
    await firstTurn.timeout(const Duration(seconds: 5));
    await terminalFor('req-inflight');
  });

  test(
    'duplicate with a lost echo and pending heal reports one disposition '
    'without repair, revision bump or echo',
    () async {
      const sessionId = 's-accept-lost-echo';
      await createSession(sessionId);
      runtime.enqueueWorkItem(
        workItemId: 'work-lost-echo',
        sessionId: sessionId,
        requestId: 'req-lost-echo',
        state: SessionWorkState.running,
        payload: const {
          'message': 'heal me',
          'eventMetadata': {
            'request_id': 'req-lost-echo',
            'message_id': 'root-lost-echo',
            'turn_id': 'turn-lost-echo',
          },
        },
      );
      final committed = sessions.appendRootUserMessage(
        sessionId,
        Message(
          role: MessageRole.user,
          content: 'heal me',
          metadata: const {
            'request_id': 'req-lost-echo',
            'message_id': 'root-lost-echo',
            'turn_id': 'turn-lost-echo',
            'input_kind': 'root_turn',
            'history_status': 'active',
          },
        ),
      );
      sessions.saveSessionHistory(sessionId, [
        committed.message,
        Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(id: 'orphan-heal', name: 'shell_execute', arguments: const {}),
          ],
        ),
      ]);
      final revisionBefore = sessions.getSessionRecord(sessionId)!.historyRevision;
      final responseStart = responses.length;

      await orchestrator.handleEvent(
        think(sessionId, 'req-lost-echo', message: 'heal me'),
      );
      await Future<void>.delayed(Duration.zero);

      final disposition = responses
          .skip(responseStart)
          .where((r) => r.isComplete && r.requestId == 'req-lost-echo')
          .toList();
      expect(disposition, hasLength(1));
      expect(
        disposition.single.message.metadata?['error_code'],
        'duplicate_request',
      );
      expect(
        sessions.getSessionRecord(sessionId)!.historyRevision,
        revisionBefore,
      );
      final messages = sessions.getSession(sessionId)!.messages;
      expect(messages, hasLength(2));
      expect(
        messages.any(
          (m) =>
              m.role == MessageRole.tool && m.toolCallId == 'orphan-heal',
        ),
        isFalse,
      );
      expect(
        responses
            .skip(responseStart)
            .where(
              (r) =>
                  r.message.role == MessageRole.user &&
                  r.message.metadata?['request_id'] == 'req-lost-echo',
            ),
        isEmpty,
      );
      expect(adapter.calls, 0);
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-lost-echo')?.state,
        SessionWorkState.running,
      );
    },
  );

  test(
    'missing execution root and missing workspace are pre-accept rootless '
    'refusals with no echo or provider call',
    () async {
      const sessionId = 's-accept-refusals';
      await createSession(sessionId);
      final goneRoot = Directory('${tempDir.path}/gone-root')..createSync();
      goneRoot.deleteSync();
      await orchestrator.handleEvent(
        think(
          sessionId,
          'req-missing-exec',
          message: 'x',
          executionRoot: goneRoot.path,
        ),
      );
      final missingExec = await terminalFor('req-missing-exec');
      expect(missingExec.message.metadata?['error_code'], 'turn_failed');
      expect(
        sessions
            .getSession(sessionId)!
            .messages
            .where((m) => m.metadata?['request_id'] == 'req-missing-exec'),
        isEmpty,
      );
      expect(
        responses.where(
          (r) =>
              r.message.role == MessageRole.user &&
              r.message.metadata?['request_id'] == 'req-missing-exec',
        ),
        isEmpty,
      );
      expect(adapter.calls, 0);
      expect(
        runtime
            .workItems
            .findByRequestId(sessionId, 'req-missing-exec')
            ?.state,
        SessionWorkState.cancelled,
      );

      final goneWorkspace = Directory('${tempDir.path}/gone-ws')
        ..createSync();
      final created = await workspace.createWorkspace(
        name: 'Gone Workspace',
        path: goneWorkspace.path,
      );
      final workspaceId = created['id']!.toString();
      goneWorkspace.deleteSync(recursive: true);
      await orchestrator.handleEvent(
        think(
          sessionId,
          'req-missing-ws',
          message: 'y',
          workspaceId: workspaceId,
        ),
      );
      final missingWorkspace = await terminalFor('req-missing-ws');
      expect(
        missingWorkspace.message.metadata?['error_code'],
        'turn_failed',
      );
      expect(
        sessions
            .getSession(sessionId)!
            .messages
            .where((m) => m.metadata?['request_id'] == 'req-missing-ws'),
        isEmpty,
      );
      expect(
        responses.where(
          (r) =>
              r.message.role == MessageRole.user &&
              r.message.metadata?['request_id'] == 'req-missing-ws',
        ),
        isEmpty,
      );
      expect(adapter.calls, 0);
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-missing-ws')?.state,
        SessionWorkState.cancelled,
      );
    },
  );

  test('duplicate identical request is a bounded no-op disposition', () async {
    const sessionId = 's-accept-dup';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-dup', message: 'same'));
    await terminalFor('req-dup');
    final messagesBefore = sessions.getSession(sessionId)!.messages.length;
    final revisionBefore = sessions.getSessionRecord(sessionId)!.historyRevision;
    final workBefore = runtime.findAllWorkItems(sessionId).length;
    final echoesBefore = responses
        .where(
          (r) =>
              r.message.role == MessageRole.user &&
              r.message.metadata?['request_id'] == 'req-dup',
        )
        .length;
    final responseStart = responses.length;

    await orchestrator.handleEvent(think(sessionId, 'req-dup', message: 'same'));
    await Future<void>.delayed(Duration.zero);

    final disposition = responses
        .skip(responseStart)
        .where((r) => r.isComplete && r.requestId == 'req-dup')
        .toList();
    expect(disposition, hasLength(1));
    expect(disposition.single.message.metadata?['error_code'], 'duplicate_request');
    final canonical = SanadProtocolBridge().translateResponse(disposition.single);
    expect(canonical.type, 'session.message_classified');
    expect(canonical.payload['code'], 'duplicate_request');
    expect(canonical.payload['request_id'], 'req-dup');
    expect(canonical.payload['target_request_id'], 'req-dup');
    expect(canonical.payload['target_turn_id'], isNotEmpty);
    expect(canonical.payload['target_message_id'], isNotEmpty);
    expect(sessions.getSession(sessionId)!.messages.length, messagesBefore);
    expect(
      sessions.getSessionRecord(sessionId)!.historyRevision,
      revisionBefore,
    );
    expect(runtime.findAllWorkItems(sessionId).length, workBefore);
    expect(adapter.calls, 1);
    expect(
      responses
          .where(
            (r) =>
                r.message.role == MessageRole.user &&
                r.message.metadata?['request_id'] == 'req-dup',
          )
          .length,
      echoesBefore,
    );
  });

  test('same request id with different payload is rejected as conflict', () async {
    const sessionId = 's-accept-conflict';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-conflict', message: 'one'));
    await terminalFor('req-conflict');
    final countBefore = sessions.getSession(sessionId)!.messages.length;
    final responseStart = responses.length;

    await orchestrator.handleEvent(think(sessionId, 'req-conflict', message: 'two'));
    await Future<void>.delayed(Duration.zero);

    final disposition = responses
        .skip(responseStart)
        .where((r) => r.isComplete && r.requestId == 'req-conflict')
        .toList();
    expect(disposition, hasLength(1));
    expect(disposition.single.message.metadata?['error_code'], 'request_id_conflict');
    expect(sessions.getSession(sessionId)!.messages.length, countBefore);
    expect(adapter.calls, 1);
  });

  test('legacy root with no active work is rejected as expired', () async {
    const sessionId = 's-accept-expired';
    await createSession(sessionId);
    sessions.saveSessionHistory(sessionId, [
      Message(
        role: MessageRole.user,
        content: 'legacy root',
        metadata: {'request_id': 'req-legacy'},
      ),
    ]);
    final responseStart = responses.length;

    await orchestrator.handleEvent(
      think(sessionId, 'req-legacy', message: 'legacy root'),
    );
    await Future<void>.delayed(Duration.zero);

    final disposition = responses
        .skip(responseStart)
        .where((r) => r.isComplete && r.requestId == 'req-legacy')
        .toList();
    expect(disposition, hasLength(1));
    expect(
      disposition.single.message.metadata?['error_code'],
      'acceptance_evidence_expired',
    );
    expect(adapter.calls, 0);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-legacy'),
      isNull,
    );
  });

  Future<({
    List<GatewayResponse> emitted,
    int completed,
  })> runDirectTurn({
    required String sessionId,
    required String requestId,
    required String workItemId,
    required String message,
  }) async {
    final emitted = <GatewayResponse>[];
    var completed = 0;
    final executor = SessionTurnExecutor(
      emitResponse: emitted.add,
      getPersistedState: () => runtime,
    );
    await executor.runTurn(
      event: think(sessionId, requestId, message: message),
      turnRequest: request(sessionId, requestId, message: message),
      agentRunner: getIt<AgentRunner>(param1: sessionId),
      workItemId: workItemId,
      onRecoveryRequired: (_, _, _, _) {},
      onTurnComplete: () {
        completed++;
      },
    );
    return (emitted: emitted, completed: completed);
  }

  void seedAcceptedRoot({
    required String sessionId,
    required String requestId,
    required String content,
    String? messageId,
    String? turnId,
  }) {
    final message = Message(
      role: MessageRole.user,
      content: content,
      metadata: {
        'message_id': messageId ?? 'root-$requestId',
        'turn_id': turnId ?? 'turn-$requestId',
        'request_id': requestId,
        'input_kind': 'root_turn',
        'history_status': 'active',
      },
    );
    final evidence = RootAcceptanceEvidence.create(
      db: state.db,
      sessionId: sessionId,
      message: message,
      source: RootAcceptanceSource.ordinary,
    );
    sessions.appendRootUserMessage(
      sessionId,
      RootAcceptanceEvidence.attach(message, evidence),
    );
  }

  test(
    'duplicate request after work creation cancels the owned item and emits no provider',
    () async {
      const sessionId = 's-direct-duplicate';
      await createSession(sessionId);
      seedAcceptedRoot(
        sessionId: sessionId,
        requestId: 'req-direct-dup',
        content: 'same',
      );
      runtime.admitWorkItem(
        workItemId: 'work-direct-dup',
        sessionId: sessionId,
        requestId: 'req-direct-dup',
        providerInstanceId: providerId,
        modelId: modelId,
        payload: const {'message': 'same'},
      );

      final result = await runDirectTurn(
        sessionId: sessionId,
        requestId: 'req-direct-dup',
        workItemId: 'work-direct-dup',
        message: 'same',
      );

      expect(result.emitted, hasLength(1));
      expect(
        result.emitted.single.message.metadata?['error_code'],
        'duplicate_request',
      );
      expect(
        runtime.findWorkItem('work-direct-dup')?.state,
        SessionWorkState.cancelled,
      );
      expect(runtime.findActiveWorkItem(sessionId), isNull);
      expect(adapter.calls, 0);
      expect(result.completed, 1);
    },
  );

  test(
    'conflicting request after work creation cancels the owned item and emits no provider',
    () async {
      const sessionId = 's-direct-conflict';
      await createSession(sessionId);
      seedAcceptedRoot(
        sessionId: sessionId,
        requestId: 'req-direct-conflict',
        content: 'first',
      );
      runtime.admitWorkItem(
        workItemId: 'work-direct-conflict',
        sessionId: sessionId,
        requestId: 'req-direct-conflict',
        providerInstanceId: providerId,
        modelId: modelId,
        payload: const {'message': 'second'},
      );

      final result = await runDirectTurn(
        sessionId: sessionId,
        requestId: 'req-direct-conflict',
        workItemId: 'work-direct-conflict',
        message: 'second',
      );

      expect(result.emitted, hasLength(1));
      expect(
        result.emitted.single.message.metadata?['error_code'],
        'request_id_conflict',
      );
      expect(
        runtime.findWorkItem('work-direct-conflict')?.state,
        SessionWorkState.cancelled,
      );
      expect(runtime.findActiveWorkItem(sessionId), isNull);
      expect(adapter.calls, 0);
      expect(result.completed, 1);
    },
  );

  test(
    'expired evidence after work creation cancels the owned item and emits no provider',
    () async {
      const sessionId = 's-direct-expired';
      await createSession(sessionId);
      sessions.saveSessionHistory(sessionId, [
        Message(
          role: MessageRole.user,
          content: 'legacy',
          metadata: const {
            'message_id': 'root-direct-expired',
            'turn_id': 'turn-direct-expired',
            'request_id': 'req-direct-expired',
            'input_kind': 'root_turn',
            'history_status': 'active',
            'root_acceptance': {'version': 999},
          },
        ),
      ]);
      runtime.admitWorkItem(
        workItemId: 'work-direct-expired',
        sessionId: sessionId,
        requestId: 'req-direct-expired',
        providerInstanceId: providerId,
        modelId: modelId,
        payload: const {'message': 'legacy'},
      );

      final result = await runDirectTurn(
        sessionId: sessionId,
        requestId: 'req-direct-expired',
        workItemId: 'work-direct-expired',
        message: 'legacy',
      );

      expect(result.emitted, hasLength(1));
      expect(
        result.emitted.single.message.metadata?['error_code'],
        'acceptance_evidence_expired',
      );
      expect(
        runtime.findWorkItem('work-direct-expired')?.state,
        SessionWorkState.cancelled,
      );
      expect(runtime.findActiveWorkItem(sessionId), isNull);
      expect(adapter.calls, 0);
      expect(result.completed, 1);
    },
  );

  test(
    'heal CAS conflict reloads current revision and retries once',
    () async {
      const sessionId = 's-heal-retry';
      await createSession(sessionId);
      sessions.saveSessionHistory(sessionId, [
        Message(
          role: MessageRole.user,
          content: 'heal me',
          metadata: const {
            'message_id': 'heal-user-1',
            'turn_id': 'heal-turn-1',
            'request_id': 'req-prior-heal-retry',
            'input_kind': 'root_turn',
            'history_status': 'active',
          },
        ),
        Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(id: 'orphan-heal-retry', name: 'shell_execute', arguments: const {}),
          ],
          metadata: const {
            'message_id': 'heal-assistant-1',
            'turn_id': 'heal-turn-1',
            'history_status': 'active',
          },
        ),
      ]);
      final item = runtime.admitWorkItem(
        workItemId: 'work-heal-retry',
        sessionId: sessionId,
        requestId: 'req-heal-retry',
        providerInstanceId: providerId,
        modelId: modelId,
        payload: const {'message': 'heal me'},
      );
      expect(
        runtime.bindRunOwnership(
          sessionId: sessionId,
          workItemId: item.workItemId,
          runId: 'run-heal-retry',
          generation: 1,
        ),
        isTrue,
      );
      final currentRevision = sessions.getSessionRecord(sessionId)!.historyRevision;
      final outcome = const TurnAcceptanceCoordinator().accept(
        runner: getIt<AgentRunner>(param1: sessionId),
        sessionManager: sessions,
        persistedState: runtime,
        sessionId: sessionId,
        runId: 'run-heal-retry',
        generation: 1,
        workItemId: item.workItemId,
        requestId: 'req-heal-retry',
        content: 'heal me',
        attachmentIds: const [],
        isResume: false,
        rootPrecommitted: false,
        isOwnerCurrent: () => true,
        emitEcho: (_) {},
        expectedHistoryRevision: currentRevision - 1,
        repairCoordinator: HistoryHealRepairCoordinator(
          state: state,
          persistedState: runtime,
        ),
      );

      expect(outcome.shouldProceed, isTrue);
      expect(outcome.repair?.conflict, isFalse);
      expect(outcome.repair?.applied, isTrue);
      expect(
        sessions.getSession(sessionId)!.messages.any(
          (m) =>
              m.role == MessageRole.tool &&
              m.toolCallId == 'orphan-heal-retry',
        ),
        isTrue,
      );
    },
  );

  test(
    'unresolved heal conflict through the executor emits a typed refusal and cancels owned work',
    () async {
      const sessionId = 's-heal-conflict-executor';
      await createSession(sessionId);
      sessions.saveSessionHistory(sessionId, [
        Message(
          role: MessageRole.user,
          content: 'heal conflict',
          metadata: const {
            'message_id': 'heal-conflict-user',
            'turn_id': 'heal-conflict-turn',
            'request_id': 'req-prior-heal-conflict',
            'input_kind': 'root_turn',
            'history_status': 'active',
          },
        ),
        Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(id: 'orphan-heal-conflict', name: 'shell_execute', arguments: const {}),
          ],
          metadata: const {
            'message_id': 'heal-conflict-assistant',
            'turn_id': 'heal-conflict-turn',
            'history_status': 'active',
          },
        ),
      ]);
      runtime.admitWorkItem(
        workItemId: 'work-heal-conflict',
        sessionId: sessionId,
        requestId: 'req-heal-conflict',
        providerInstanceId: providerId,
        modelId: modelId,
        payload: const {'message': 'heal conflict'},
      );
      final emitted = <GatewayResponse>[];
      var completed = 0;
      final executor = SessionTurnExecutor(
        emitResponse: emitted.add,
        getPersistedState: () => runtime,
      );
      final turnFuture = executor.runTurn(
        event: think(sessionId, 'req-heal-conflict', message: 'heal conflict'),
        turnRequest: request(sessionId, 'req-heal-conflict', message: 'heal conflict'),
        agentRunner: getIt<AgentRunner>(param1: sessionId),
        workItemId: 'work-heal-conflict',
        onRecoveryRequired: (_, _, _, _) {},
        onTurnComplete: () {
          completed++;
        },
      );
      // runTurn is suspended at the metadata await after binding ownership;
      // change the durable owner binding so both repair attempts see conflict.
      final active = runtime.findWorkItem('work-heal-conflict')!;
      runtime.workItems.updateWorkItem(
        active.copyWith(
          continuationMetadata: {
            ...active.continuationMetadata,
            'owner_run_id': 'moved-owner-run',
          },
        ),
      );

      await turnFuture;

      expect(emitted, hasLength(1));
      expect(
        emitted.single.message.metadata?['error_code'],
        'history_repair_conflict',
      );
      expect(
        runtime.findWorkItem('work-heal-conflict')?.state,
        SessionWorkState.cancelled,
      );
      expect(runtime.findActiveWorkItem(sessionId), isNull);
      expect(adapter.calls, 0);
      expect(completed, 1);
      expect(
        sessions.getSession(sessionId)!.messages.any(
          (m) =>
              m.role == MessageRole.tool &&
              m.toolCallId == 'orphan-heal-conflict',
        ),
        isFalse,
      );
    },
  );
}
