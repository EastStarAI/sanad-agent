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
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/root_acceptance_evidence.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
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
}
