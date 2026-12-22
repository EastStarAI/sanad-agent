/// Card 63 G2: a new message sent while a provider failure is parked cancels
/// the failed request and starts a carrying turn (O2), before and after a
/// daemon restart (O5), while Retry without a new message resumes it.
///
/// Drives the real `SessionRunOrchestrator` admission path, the real
/// `SessionTurnExecutor`, `AgentRunner`, `LocalRuntimeOrchestrator`,
/// `RuntimeRecoveryService` and the SQLite-backed durable execution state with
/// a scripted provider only.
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
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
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

/// A provider that fails its first call and succeeds afterwards, recording the
/// exact history each call was given.
class _ScriptedAdapter implements LLMAdapter {
  int calls = 0;
  final List<List<Message>> histories = [];

  /// When set, the next provider call waits until the test releases it.
  Completer<void>? holdNext;

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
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
    calls++;
    histories.add(history.whereType<Message>().toList(growable: false));
    final hold = holdNext;
    holdNext = null;
    if (hold != null) await hold.future;
    if (calls == 1) {
      throw const LlmHttpException(
        statusCode: 401,
        body: 'Unauthorized',
        headers: {},
        operation: 'generateStream',
      );
    }
    yield AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'ok'),
    );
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
  const providerId = 'inst-63';
  const modelId = 'g63-model';

  late Directory tempDir;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late RuntimeRecoveryService recovery;
  late _ScriptedAdapter adapter;
  late SessionRunOrchestrator orchestrator;
  late List<GatewayResponse> responses;
  late StreamSubscription<GatewayResponse> responseSub;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('g2_blocked_replace_');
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

    adapter = _ScriptedAdapter();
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

  AgentTurnRequest request(String sessionId, String requestId, String message) =>
      AgentTurnRequest(
        sessionId: sessionId,
        message: message,
        providerInstanceId: providerId,
        model: modelId,
        requestId: requestId,
      );

  GatewayEvent think(String sessionId, String requestId, String message) =>
      GatewayEvent(
        sessionId: sessionId,
        platformId: 'client',
        message: Message(role: MessageRole.user, content: message),
        runId: requestId,
        turnRequest: request(sessionId, requestId, message),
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
      turnRequest: request(sessionId, 'create-$sessionId', ''),
    ),
  );

  Future<void> waitFor(
    bool Function() condition, {
    String reason = 'condition not met',
  }) async {
    for (var i = 0; i < 400; i++) {
      if (condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail(reason);
  }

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

  List<String> userContents(List<Message> history) => history
      .where((message) => message.role == MessageRole.user)
      .map((message) => message.content ?? '')
      .toList(growable: false);

  test(
    'a new message replaces the blocked request: the failed request is '
    'cancelled once and the new turn carries both user messages',
    () async {
      const sessionId = 's-63-replace';
      await createSession(sessionId);

      await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
      await waitFor(
        () => recovery.activeNotice(sessionId)?.status ==
            RuntimeNoticeStatus.blocked,
        reason: 'the provider failure parks the turn',
      );
      final parked = runtime.findActiveWorkItem(sessionId);
      expect(parked?.state, SessionWorkState.blocked);
      expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);
      expect(adapter.calls, 1);

      await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
      final second = await terminalFor('req-2');

      expect(second.message.metadata?['error_code'], isNull);
      expect(second.message.content, contains('ok'));
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
        SessionWorkState.cancelled,
        reason: 'the failed request is cancelled exactly once',
      );
      expect(recovery.activeNotice(sessionId), isNull);
      expect(orchestrator.hasSuspendedEvent(sessionId), isFalse);
      expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
      expect(adapter.calls, 2, reason: 'the failed request never runs again');
      expect(userContents(adapter.histories[1]), ['first', 'second']);
      expect(
        adapter.histories[1].last.role,
        MessageRole.user,
        reason: 'the new user message is the last request input',
      );
    },
  );

  test(
    'after a daemon restart a new message still replaces the blocked request',
    () async {
      const sessionId = 's-63-restart-replace';
      await createSession(sessionId);
      await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
      await waitFor(
        () => recovery.activeNotice(sessionId)?.status ==
            RuntimeNoticeStatus.blocked,
      );

      // Restart: a fresh orchestrator and recovery service over the same
      // durable state, restored from SQLite before new events are admitted.
      await responseSub.cancel();
      orchestrator.dispose();
      getIt.unregister<SessionRunOrchestrator>();
      getIt.unregister<RuntimeRecoveryService>();
      recovery = RuntimeRecoveryService(
        getIt<ProviderInstanceRepository>(),
        ProviderRateLimiter(),
      )..attachPersistedState(runtime);
      getIt.registerSingleton<RuntimeRecoveryService>(recovery);
      orchestrator = SessionRunOrchestrator();
      getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
      responses = [];
      responseSub = orchestrator.responses.listen(responses.add);
      await orchestrator.restorePersistedState();

      expect(runtime.findActiveWorkItem(sessionId)?.state, SessionWorkState.blocked);
      expect(runtime.findNotice(sessionId)?.status, 'blocked');
      expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);

      await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
      final second = await terminalFor('req-2');

      expect(second.message.content, contains('ok'));
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
        SessionWorkState.cancelled,
      );
      expect(orchestrator.hasSuspendedEvent(sessionId), isFalse);
      expect(adapter.calls, 2);
      expect(userContents(adapter.histories[1]), ['first', 'second']);
    },
  );

  test('after a daemon restart Retry without a new message resumes the '
      'parked request', () async {
    const sessionId = 's-63-restart-retry';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
    await waitFor(
      () => recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.blocked,
    );

    await responseSub.cancel();
    orchestrator.dispose();
    getIt.unregister<SessionRunOrchestrator>();
    getIt.unregister<RuntimeRecoveryService>();
    recovery = RuntimeRecoveryService(
      getIt<ProviderInstanceRepository>(),
      ProviderRateLimiter(),
    )..attachPersistedState(runtime);
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    responses = [];
    responseSub = orchestrator.responses.listen(responses.add);
    await orchestrator.restorePersistedState();

    final resumed = await orchestrator.resumeSuspended(
      sessionId,
      recoveryReason: 'manual_retry',
      recoveryMessage: 'The agent is retrying the last request.',
    );

    expect(resumed, ResumeSuspendedResult.claimed);
    expect(adapter.calls, 2, reason: 'the parked request ran again');
    expect(userContents(adapter.histories[1]), ['first']);
    final terminal = await terminalFor('req-1');
    expect(terminal.message.content, contains('ok'));
  });

  test('O2a: messages queued before the failure keep their order and run as '
      'new turns after the replacement', () async {
    const sessionId = 's-63-order';
    await createSession(sessionId);

    orchestrator.debugMarkSessionBusy(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    orchestrator.debugClearSessionBusy(sessionId);
    orchestrator.debugExitCompactionBarrier(sessionId);

    await waitFor(
      () =>
          recovery.activeNotice(sessionId)?.status ==
              RuntimeNoticeStatus.blocked &&
          adapter.calls == 1,
      reason: 'the first queued turn fails and parks',
    );
    expect(
      orchestrator.getQueuedEvents(sessionId).length,
      1,
      reason: 'the second message stays queued behind the parked request',
    );

    await orchestrator.handleEvent(think(sessionId, 'req-3', 'third'));
    await terminalFor('req-2');
    await terminalFor('req-3');

    expect(adapter.calls, 3, reason: 'the failed request is never rerun');
    expect(userContents(adapter.histories[0]), ['first']);
    expect(userContents(adapter.histories[1]), ['first', 'second']);
    expect(userContents(adapter.histories[2]), ['first', 'second', 'third']);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
      SessionWorkState.cancelled,
    );
    expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
  });

  test('two new messages quickly: one replacement, both run in order',
      () async {
    const sessionId = 's-63-two-sends';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
    await waitFor(
      () => recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.blocked,
    );

    final second = orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    final third = orchestrator.handleEvent(think(sessionId, 'req-3', 'third'));
    await Future.wait([second, third]);
    await terminalFor('req-2');
    await terminalFor('req-3');

    expect(adapter.calls, 3);
    expect(userContents(adapter.histories[1]), ['first', 'second']);
    expect(userContents(adapter.histories[2]), ['first', 'second', 'third']);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
      SessionWorkState.cancelled,
    );
    expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
  });

  test('Retry and a new message together never run the failed request twice',
      () async {
    const sessionId = 's-63-race';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
    await waitFor(
      () => recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.blocked,
    );

    final retry = orchestrator.resumeSuspended(
      sessionId,
      recoveryReason: 'manual_retry',
      recoveryMessage: 'The agent is retrying the last request.',
    );
    final send = orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await Future.wait([retry, send]);
    await waitFor(
      () =>
          !orchestrator.isSessionBusy(sessionId) &&
          orchestrator.getQueuedEvents(sessionId).isEmpty,
      reason: 'the session settles after the race',
    );

    // Either Retry won (the failed request ran once more, then the queued
    // message) or the replacement won (only the carrying turn ran).
    expect(adapter.calls, lessThanOrEqualTo(3));
    expect(
      adapter.histories
          .where((history) => userContents(history).join('|') == 'first')
          .length,
      lessThanOrEqualTo(2),
      reason: 'the failed request is never executed twice',
    );
    expect(adapter.histories.last.last.content, 'second');
  });

  test('a new message while a retry is already running queues as today',
      () async {
    const sessionId = 's-63-retry-running';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
    await waitFor(
      () => recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.blocked,
    );

    final hold = Completer<void>();
    adapter.holdNext = hold;
    final retry = orchestrator.resumeSuspended(
      sessionId,
      recoveryReason: 'manual_retry',
      recoveryMessage: 'The agent is retrying the last request.',
    );
    await waitFor(
      () => adapter.calls == 2,
      reason: 'the retried request is dispatched and held',
    );

    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    expect(
      runtime.pendingInputs.find(sessionId, 'req-2'),
      isNotNull,
      reason: 'the running retry owns the session, so the message steers it',
    );
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
      SessionWorkState.resuming,
      reason: 'the parked request was not cancelled while Retry ran',
    );

    // Release the held provider call.
    hold.complete();
    await retry;

    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
      SessionWorkState.completed,
      reason: 'Retry resumed the parked request instead of replacing it',
    );
  });

  test('Stop then a new message starts a fresh turn', () async {
    const sessionId = 's-63-stop-send';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
    await waitFor(
      () => recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.blocked,
    );

    await orchestrator.requestStop(sessionId, forceEmitStopped: true);
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    final terminal = await terminalFor('req-2');

    expect(terminal.message.content, contains('ok'));
    expect(adapter.calls, 2);
    expect(userContents(adapter.histories[1]), ['first', 'second']);
    expect(recovery.activeNotice(sessionId), isNull);
    expect(orchestrator.hasSuspendedEvent(sessionId), isFalse);
  });
}
