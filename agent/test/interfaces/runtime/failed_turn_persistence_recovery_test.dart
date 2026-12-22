/// Plan 460a review-629 F2: a failed closure whose SQLite write really fails
/// (SQLITE_FULL) rolls back atomically, keeps an explicit pending-close
/// outcome, surfaces the storage failure, rejects/never queues another send
/// until the owner-checked close commits, and then admits the next turn.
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
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_wire_vocabulary.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

import '../../support/isolated_sanad_test_home.dart';

class _GatedAdapter implements LLMAdapter {
  final List<Object> failures = [];
  Completer<void>? failureGate;
  int calls = 0;
  final List<List<Message>> histories = [];

  void enqueueFailure(Object error, {Completer<void>? gate}) {
    failures.add(error);
    if (gate != null) failureGate = gate;
  }

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    calls++;
    histories.add([for (final message in history) message as Message]);
    if (failures.isNotEmpty) {
      final gate = failureGate;
      failureGate = null;
      if (gate != null) await gate.future;
      throw failures.removeAt(0);
    }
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
    yield await generateResponse(
      history,
      tools: tools,
      modelOverride: modelOverride,
      options: options,
    );
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 4096;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];
}

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager(String homePath)
    : super(settingsStore: SanadSettingsStore(homeDirectoryPath: homePath));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

// A local, non-provider failure: the pending-close machinery under test stays
// reachable while terminal provider failures park their turn instead. Its
// detail is large enough that the failed-turn row genuinely cannot fit once the
// database is capped, which is what forces the pending-close outcome.
ThinkingWireSerializationException _localFailure() =>
    ThinkingWireSerializationException(
      'unsupported thinking directive: ${'x' * 48 * 1024}',
    );

void main() {
  useIsolatedSanadStateRoot();

  const providerId = 'inst-460a-f2';
  const modelId = 'model-460a-f2';

  late Directory tempDir;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late RuntimeRecoveryService recovery;
  late _GatedAdapter adapter;
  late SessionRunOrchestrator orchestrator;
  late List<GatewayResponse> responses;
  late StreamSubscription<GatewayResponse> responseSub;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('failed_turn_460a_f2_');
    Directory('${tempDir.path}/memories').createSync(recursive: true);
    setSanadHomeOverride(tempDir.path);
    await getIt.reset();
    SessionManager.resetForTesting();
    getIt.allowReassignment = true;

    state = AgentStateDatabase.atPath(tempDir.path);
    getIt.registerSingleton<AgentStateDatabase>(state);
    runtime = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
    final repo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(repo);
    repo.createInstance(
      ProviderInstance(
        id: providerId,
        templateId: kCustomProviderTemplateId,
        displayName: '460a F2 provider',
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
      mcpRuntimeManager: _NoopMcpRuntimeManager(tempDir.path),
    );
    getIt.registerSingleton<LocalRuntimeCatalog>(catalog);
    getIt.registerSingleton<LocalRuntimeOrchestrator>(
      LocalRuntimeOrchestrator(workspace, catalog),
    );

    adapter = _GatedAdapter();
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
    recovery.attachNoticeSink(null);
    await getIt.reset();
    SessionManager.resetForTesting();
    state.dispose();
    setSanadHomeOverride(null);
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  GatewayEvent think(
    String sessionId,
    String requestId,
    String message,
  ) => GatewayEvent(
    sessionId: sessionId,
    platformId: 'client',
    message: Message(role: MessageRole.user, content: message),
    runId: requestId,
    turnRequest: AgentTurnRequest(
      sessionId: sessionId,
      message: message,
      providerInstanceId: providerId,
      model: modelId,
      requestId: requestId,
    ),
  );

  Future<GatewayResponse> terminalFor(String runId) async {
    for (var i = 0; i < 800; i++) {
      final terminal = responses.where(
        (response) =>
            response.isComplete &&
            response.message.role == MessageRole.assistant &&
            response.runId == runId,
      );
      if (terminal.isNotEmpty) return terminal.last;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('no terminal response for $runId');
  }

  Future<void> waitForCalls(int calls) async {
    for (var i = 0; i < 400 && adapter.calls < calls; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(adapter.calls, greaterThanOrEqualTo(calls));
  }

  List<Message> failedRows(String sessionId) => runtime
      .findActiveMessages(sessionId)
      .where((message) => message.metadata?['display_kind'] == 'failed_turn')
      .toList();

  test(
    'a real SQLITE_FULL closure rolls back, gates sends until freed, retries '
    'the owner-checked close, then admits the next turn',
    () async {
      final session = sessions.createSession(modelId, providerId: providerId);
      final sessionId = session.sessionId;
      final gate = Completer<void>();
      adapter.enqueueFailure(_localFailure(), gate: gate);

      final failedTurnRun = orchestrator.handleEvent(
        think(sessionId, 'req-fail', 'fails while the disk is full'),
      );
      await waitForCalls(1);
      final pageCount =
          state.db.select('PRAGMA page_count').first.values.first as int;
      state.db.execute('PRAGMA max_page_count = $pageCount');
      gate.complete();
      await failedTurnRun;

      final failedSurface = await terminalFor('req-fail');
      expect(
        failedSurface.message.metadata?['error_code'],
        'failed_turn_pending_close',
      );
      expect(failedSurface.message.metadata?['storage_full'], isTrue);
      expect(failedSurface.message.metadata?['display_kind'], isNull);
      expect(failedSurface.message.content, contains('storage'));
      expect(failedRows(sessionId), isEmpty);
      expect(runtime.findNotice(sessionId), isNull);
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-fail')?.state,
        SessionWorkState.running,
      );
      expect(orchestrator.isSessionBusy(sessionId), isTrue);

      await orchestrator.handleEvent(
        think(sessionId, 'req-while-full', 'must not be queued'),
      );
      final blockedSurface = await terminalFor('req-while-full');
      expect(
        blockedSurface.message.metadata?['error_code'],
        'failed_turn_pending_close',
      );
      expect(runtime.workItems.findByRequestId(
        sessionId,
        'req-while-full',
      ), isNull);
      expect(
        responses.where(
          (response) =>
              (response.message.metadata?['canonical_payload']
                      as Map?)?['request_id'] ==
              'req-while-full',
        ),
        isEmpty,
      );
      expect(failedRows(sessionId), isEmpty);

      state.db.execute('PRAGMA max_page_count = 1000000');
      await orchestrator.handleEvent(
        think(sessionId, 'req-after-free', 'runs after space is freed'),
      );
      final next = await terminalFor('req-after-free');
      expect(next.message.metadata?['error_code'], isNull);
      expect(next.message.content, contains('ok'));
      expect(failedRows(sessionId), hasLength(1));
      expect(failedRows(sessionId).single.metadata?['request_id'], 'req-fail');
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-fail')?.state,
        SessionWorkState.cancelled,
      );
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-after-free')?.state,
        SessionWorkState.completed,
      );
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-while-full'),
        isNull,
      );
      expect(adapter.calls, 2);
    },
  );
}
