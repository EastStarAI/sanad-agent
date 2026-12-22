/// Plan 460a: a terminal provider or deterministic runner failure closes its
/// turn, commits one display-only `failed_turn` history row stripped from every
/// provider request, clears recovery state, and admits the next message
/// immediately. Drives the real orchestrator, executor, runner, recovery
/// coordinator and SQLite durable state with a scripted adapter only.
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
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/core/provider_thinking/thinking_wire_vocabulary.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/session_fork_copy.dart';
import 'package:sanad_agent/evolution/db/terminal_assistant_classifier.dart';
import 'package:sanad_agent/evolution/search/session_search_projection.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/session_turn_executor.dart';
import 'package:test/test.dart';

class _ScriptedAdapter implements LLMAdapter {
  final List<Object> failures = [];
  final List<List<Message>> histories = [];
  Completer<void>? failureGate;
  int calls = 0;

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
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

LlmHttpException _authFailure() => LlmHttpException(
  statusCode: 401,
  body: 'Invalid API key',
  headers: const {},
  operation: 'chat.completions',
);

// A local, non-provider failure keeps exercising the failed-turn closure path
// that terminal provider failures no longer take.
ThinkingWireSerializationException _localFailure() =>
    const ThinkingWireSerializationException(
      'Unsupported thinking budget for this model',
    );

void main() {
  const providerId = 'inst-460a';
  const modelId = 'model-460a';

  late Directory tempDir;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late RuntimeRecoveryService recovery;
  late _ScriptedAdapter adapter;
  late SessionRunOrchestrator orchestrator;
  late List<GatewayResponse> responses;
  late StreamSubscription<GatewayResponse> responseSub;
  final eventLog = <String>[];
  StreamSubscription<SessionExecutionSnapshot>? snapshotSub;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('failed_turn_460a_');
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
        displayName: '460a provider',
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
    eventLog.clear();
    responseSub = orchestrator.responses.listen((response) {
      responses.add(response);
      final meta = response.message.metadata;
      if (meta?['display_kind'] == 'failed_turn') {
        eventLog.add('failed_turn');
      }
      if (response.isComplete &&
          response.message.role == MessageRole.assistant &&
          response.message.content == 'ok' &&
          response.runId == 'req-next') {
        eventLog.add('next_terminal');
      }
    });
  });

  tearDown(() async {
    await responseSub.cancel();
    await snapshotSub?.cancel();
    snapshotSub = null;
    recovery.attachNoticeSink(null);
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
  }) => AgentTurnRequest(
    sessionId: sessionId,
    message: message,
    providerInstanceId: providerId,
    model: modelId,
    requestId: requestId,
  );

  GatewayEvent think(
    String sessionId,
    String requestId, {
    String message = 'hi',
  }) => GatewayEvent(
    sessionId: sessionId,
    platformId: 'client',
    message: Message(role: MessageRole.user, content: message),
    runId: requestId,
    turnRequest: request(sessionId, requestId, message: message),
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

  List<Message> failedRows(String sessionId) => runtime
      .findActiveMessages(sessionId)
      .where((message) => message.metadata?['display_kind'] == 'failed_turn')
      .toList();

  Future<void> waitForParked(String sessionId, String requestId) async {
    for (var i = 0; i < 400; i++) {
      final item = runtime.workItems.findByRequestId(sessionId, requestId);
      if (item != null &&
          (item.state == SessionWorkState.blocked ||
              item.state == SessionWorkState.waiting) &&
          runtime.findNotice(sessionId) != null) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('request $requestId was never parked');
  }

  test('a terminal provider failure parks the turn with a blocked work item '
      'and notice, commits no failed_turn row, and the next message replaces '
      'it', () async {
    const sessionId = 's-failed-parks';
    await createSession(sessionId);
    adapter.enqueueFailure(_authFailure());

    await orchestrator.handleEvent(
      think(sessionId, 'req-fails', message: 'first prompt'),
    );
    await waitForParked(sessionId, 'req-fails');

    final notice = runtime.findNotice(sessionId);
    expect(notice, isNotNull);
    expect(notice!.reason, 'auth');
    expect(notice.status, 'blocked');
    expect(notice.requestId, 'req-fails');
    expect(notice.actions, contains('retry'));
    expect(recovery.activeNotice(sessionId)?.requestId, 'req-fails');

    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-fails')?.state,
      SessionWorkState.blocked,
    );
    expect(failedRows(sessionId), isEmpty);
    expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);

    // Seed a real legacy failed_turn row: it stays in the timeline but is
    // display-only, so the carrying provider request must never include it.
    sessions.saveSessionHistory(sessionId, [
      ...sessions.getMessages(sessionId),
      Message(
        role: MessageRole.assistant,
        content: 'Invalid API key provided.',
        metadata: const {
          'display_kind': 'failed_turn',
          'request_id': 'req-fails',
        },
      ),
    ]);

    await orchestrator.handleEvent(
      think(sessionId, 'req-next', message: 'after failure'),
    );
    final next = await terminalFor('req-next');
    expect(next.message.metadata?['error_code'], isNull);
    expect(next.message.content, contains('ok'));
    expect(classifications('req-next'), ['queue']);
    expect(adapter.calls, 2);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-next')?.state,
      SessionWorkState.completed,
    );
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-fails')?.state,
      SessionWorkState.cancelled,
    );

    expect(
      sessions
          .getMessages(sessionId)
          .where(
            (message) => message.metadata?['display_kind'] == 'failed_turn',
          ),
      hasLength(1),
      reason: 'the seeded failed_turn row stays in the timeline',
    );
    final providerRequest = adapter.histories.last;
    expect(
      providerRequest.where(
        (message) => message.metadata?['display_kind'] == 'failed_turn',
      ),
      isEmpty,
      reason: 'the failed_turn row is display-only and never sent',
    );
    expect(
      providerRequest.any(
        (message) =>
            message.role == MessageRole.assistant &&
            (message.content ?? '').contains('Invalid API key'),
      ),
      isFalse,
    );
  });

  test('duplicate delivery of a parked request_id yields one turn and no '
      'failed_turn row', () async {
    const sessionId = 's-duplicate';
    await createSession(sessionId);
    adapter.enqueueFailure(_authFailure());
    await orchestrator.handleEvent(
      think(sessionId, 'req-duplicate', message: 'once'),
    );
    await waitForParked(sessionId, 'req-duplicate');
    expect(adapter.calls, 1);
    expect(failedRows(sessionId), isEmpty);

    await orchestrator.handleEvent(
      think(sessionId, 'req-duplicate', message: 'once'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(adapter.calls, 1, reason: 'duplicate request_id is one turn');
    expect(failedRows(sessionId), isEmpty);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-duplicate')?.state,
      SessionWorkState.blocked,
    );
  });

  test(
    'event order is notice cleared, authoritative snapshot, then failed_turn',
    () async {
      const sessionId = 's-order';
      await createSession(sessionId);
      recovery.reportFailure(
        sessionId: sessionId,
        reason: RuntimeFailureReason.rateLimit,
        title: 'Prior waiting notice',
        message: 'waiting',
        providerInstanceId: providerId,
      );
      Map<String, dynamic>? clearedPayload;
      recovery.attachNoticeSink((payload) {
        if (payload['session_id'] != sessionId) return;
        if (payload['status'] == 'cleared') {
          eventLog.add('notice_cleared');
          clearedPayload = Map<String, dynamic>.from(payload);
        }
      });
      snapshotSub = runtime.executionState.changes.listen((snapshot) {
        if (snapshot.sessionId == sessionId &&
            snapshot.state == SessionExecutionState.idle) {
          eventLog.add('snapshot_idle');
        }
      });
      adapter.enqueueFailure(_localFailure());
      await orchestrator.handleEvent(
        think(sessionId, 'req-fails', message: 'will fail'),
      );
      await terminalFor('req-fails');

      expect(clearedPayload, isNotNull);
      expect(
        clearedPayload!['execution_revision'],
        runtime.executionSnapshots.getSnapshot(sessionId).revision,
      );
      expect(
        eventLog.indexOf('notice_cleared'),
        lessThan(eventLog.indexOf('snapshot_idle')),
      );
      expect(
        eventLog.indexOf('snapshot_idle'),
        lessThan(eventLog.indexOf('failed_turn')),
      );
    },
  );

  test('a message queued behind a failed turn drains in FIFO order after '
      'failed_turn', () async {
    const sessionId = 's-fifo';
    await createSession(sessionId);
    orchestrator.debugMarkSessionBusy(sessionId);
    await orchestrator.handleEvent(
      think(sessionId, 'req-fails', message: 'will fail'),
    );
    await orchestrator.handleEvent(
      think(sessionId, 'req-next', message: 'queued next'),
    );
    await Future<void>.delayed(Duration.zero);
    expect(classifications('req-fails'), ['queue']);
    expect(classifications('req-next'), ['queue']);
    adapter.enqueueFailure(_localFailure());
    orchestrator.debugClearSessionBusy(sessionId);
    orchestrator.debugExitCompactionBarrier(sessionId);

    await terminalFor('req-fails');
    final next = await terminalFor('req-next');
    expect(next.message.metadata?['error_code'], isNull);
    expect(next.message.content, contains('ok'));
    expect(adapter.calls, 2);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-fails')?.state,
      SessionWorkState.cancelled,
    );
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-next')?.state,
      SessionWorkState.completed,
    );
    expect(runtime.findActiveWorkItem(sessionId), isNull);
    expect(
      eventLog.indexOf('failed_turn'),
      lessThan(eventLog.indexOf('next_terminal')),
    );
  });

  test('a daemon restart preserves the parked turn and its blocked work item, '
      'and the next message replaces it', () async {
    const sessionId = 's-restart';
    await createSession(sessionId);
    adapter.enqueueFailure(_authFailure());
    await orchestrator.handleEvent(
      think(sessionId, 'req-restart-fail', message: 'fails before restart'),
    );
    await waitForParked(sessionId, 'req-restart-fail');
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-restart-fail')?.state,
      SessionWorkState.blocked,
    );
    expect(runtime.findNotice(sessionId), isNotNull);
    expect(failedRows(sessionId), isEmpty);

    final restored = SessionRunOrchestrator();
    await responseSub.cancel();
    orchestrator.dispose();
    getIt.registerSingleton<SessionRunOrchestrator>(restored);
    responses = [];
    eventLog.clear();
    responseSub = restored.responses.listen(responses.add);
    await restored.restorePersistedState();
    expect(restored.hasSuspendedEvent(sessionId), isTrue);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-restart-fail')?.state,
      SessionWorkState.blocked,
    );

    await restored.handleEvent(
      think(sessionId, 'req-after-restart', message: 'new turn'),
    );
    final next = await terminalFor('req-after-restart');
    expect(next.message.metadata?['error_code'], isNull);
    expect(next.message.content, contains('ok'));
    expect(classifications('req-after-restart'), ['queue']);
    expect(failedRows(sessionId), isEmpty);
  });

  test(
    'interrupted tools are terminalized with an unknown-outcome result before '
    'the failed turn closes',
    () async {
      final session = sessions.createSession(modelId, providerId: providerId);
      final sessionId = session.sessionId;
      sessions.saveSessionHistory(sessionId, [
        Message(
          role: MessageRole.user,
          content: 'run the tool',
          metadata: const {'request_id': 'req-tool-fail'},
        ),
        Message(
          role: MessageRole.assistant,
          content: '',
          toolCalls: [
            ToolCall(id: 'tool-1', name: 'shell_execute', arguments: const {}),
          ],
        ),
      ]);
      runtime.enqueueWorkItem(
        workItemId: 'work-tool-fail',
        sessionId: sessionId,
        requestId: 'req-tool-fail',
        providerInstanceId: providerId,
        modelId: modelId,
        state: SessionWorkState.running,
        continuationMetadata: {
          'currently_executing_tools': ['tool-1'],
          'tool_started_at': {
            'tool-1': DateTime.now().toUtc().toIso8601String(),
          },
          'executing_tool_progress': {
            'tool-1': {'tool_name': 'shell_execute', 'stdout': 'partial'},
          },
        },
        payload: const {'message': 'run the tool'},
      );
      adapter.enqueueFailure(_localFailure());
      final executor = SessionTurnExecutor(
        emitResponse: responses.add,
        getPersistedState: () => runtime,
      );
      final turnRequest = request(
        sessionId,
        'req-tool-fail',
        message: 'run the tool',
      );
      await executor.runTurn(
        event: think(sessionId, 'req-tool-fail', message: 'run the tool'),
        turnRequest: turnRequest,
        agentRunner: getIt<AgentRunner>(param1: sessionId),
        workItemId: 'work-tool-fail',
        onRecoveryRequired: (_, _, _, _) => fail('must not park blocked'),
        onTurnComplete: () {},
      );

      final active = runtime.findActiveMessages(sessionId);
      final toolResult = active.firstWhere(
        (message) =>
            message.role == MessageRole.tool && message.toolCallId == 'tool-1',
      );
      expect(toolResult.metadata?['status'], 'interrupted');
      expect(toolResult.metadata?['is_error'], isTrue);
      expect(toolResult.content, contains('outcome is unknown'));
      expect(toolResult.content, contains('partial'));
      expect(failedRows(sessionId), hasLength(1));
      expect(
        runtime.findWorkItem('work-tool-fail')?.state,
        SessionWorkState.cancelled,
      );
      expect(runtime.findNotice(sessionId), isNull);
    },
  );

  test(
    'a resumed turn provider failure parks blocked instead of closing',
    () async {
    final session = sessions.createSession(modelId, providerId: providerId);
    final sessionId = session.sessionId;
    sessions.saveSessionHistory(sessionId, [
      Message(
        role: MessageRole.user,
        content: 'resume me',
        metadata: const {'request_id': 'req-resume-fail'},
      ),
    ]);
    runtime.enqueueWorkItem(
      workItemId: 'work-resume-fail',
      sessionId: sessionId,
      requestId: 'req-resume-fail',
      providerInstanceId: providerId,
      modelId: modelId,
      state: SessionWorkState.running,
      payload: const {'message': 'resume me'},
    );
    adapter.enqueueFailure(_authFailure());
    final executor = SessionTurnExecutor(
      emitResponse: responses.add,
      getPersistedState: () => runtime,
    );
    final turnRequest = request(
      sessionId,
      'req-resume-fail',
      message: 'resume me',
    );
      String? parkedWorkItemId;
    await executor.runTurn(
      event: think(sessionId, 'req-resume-fail', message: 'resume me'),
      turnRequest: turnRequest,
      agentRunner: getIt<AgentRunner>(param1: sessionId),
      workItemId: 'work-resume-fail',
      isResume: true,
        onRecoveryRequired: (_, _, _, workItemId) {
          parkedWorkItemId = workItemId;
        },
      onTurnComplete: () {},
    );

      expect(parkedWorkItemId, 'work-resume-fail');
    expect(
        recovery.activeNotice(sessionId)?.status,
        RuntimeNoticeStatus.blocked,
    );
    expect(
        recovery.activeNotice(sessionId)?.reason,
        RuntimeFailureReason.auth,
      );
      expect(
        runtime.findWorkItem('work-resume-fail')?.state,
        SessionWorkState.blocked,
      );
      expect(failedRows(sessionId), isEmpty);
    },
    );

  test(
    'display-only failed_turn rows are excluded from terminal classification, '
    'fork terminality, and search surfaces',
    () {
      final failed = Message(
        role: MessageRole.assistant,
        content: 'The API key is invalid.',
        metadata: const {
          'display_kind': 'failed_turn',
          'request_id': 'req-display-only',
        },
      );
      expect(MessageHistoryIdentity.isDisplayOnlyFailedTurn(failed), isTrue);
      expect(MessageHistoryIdentity.isRootUser(failed), isFalse);
      expect(MessageHistoryIdentity.read(failed).replayEligible, isFalse);
      expect(TerminalAssistantClassifier.isCandidate(failed), isFalse);
      expect(
        TerminalAssistantClassifier.isTerminal(failed, next: null),
        isFalse,
      );
      expect(SessionForkCopy.isForkableFinalAnswer(failed), isFalse);
      expect(SearchSurfaceDefinition.forMessage(failed, next: null), isEmpty);
    },
  );

  test('deterministic local failures (image capability, thinking wire, storage '
      'full) close with a failed_turn row and no notice', () async {
    final cases = <String, (Object, RuntimeFailureReason, String)>{
      'image': (
        LocalImageCapabilityException(
          modelId: 'text-only',
          imageSupport: RouteImageSupport.unsupported,
        ),
        RuntimeFailureReason.invalidRequest,
        'Image input not supported',
      ),
      'thinking': (
        const ThinkingWireSerializationException(
          'Unsupported thinking budget for this model',
        ),
        RuntimeFailureReason.invalidRequest,
        'Thinking option not supported',
      ),
      'storage': (
        FileSystemException(
          'disk full',
          '',
          const OSError('No space left on device', 28),
        ),
        RuntimeFailureReason.storageFull,
        'Storage full',
      ),
    };
    for (final entry in cases.entries) {
      final name = entry.key;
      final (failure, reason, title) = entry.value;
      final sessionId = 's-local-$name';
      await createSession(sessionId);
      adapter.enqueueFailure(failure);
      final requestId = 'req-local-$name';
      await orchestrator.handleEvent(
        think(sessionId, requestId, message: 'local $name'),
      );
      final terminal = await terminalFor(requestId);
      final metadata = terminal.message.metadata!;
      expect(metadata['display_kind'], 'failed_turn', reason: name);
      expect(
        metadata['reason'],
        TerminalFailureRecordReason.of(reason),
        reason: name,
      );
      expect(metadata['title'], title, reason: name);
      expect(metadata['actions'], contains('retry'), reason: name);
      expect(metadata['provider_message'], isNull, reason: name);
      expect(metadata['error_code'], isNull, reason: name);
      expect(runtime.findNotice(sessionId), isNull, reason: name);
      expect(recovery.activeNotice(sessionId), isNull, reason: name);
      expect(failedRows(sessionId), hasLength(1), reason: name);
      expect(
        runtime.workItems.findByRequestId(sessionId, requestId)?.state,
        SessionWorkState.cancelled,
        reason: name,
      );
    }
  });

  test('a restart preserves an old-schema blocked provider notice instead of '
      'reconciling it into a failed turn', () async {
      final session = sessions.createSession(modelId, providerId: providerId);
      final sessionId = session.sessionId;
    sessions.appendRootUserMessage(
        sessionId,
        Message(
          role: MessageRole.user,
          content: 'legacy rejected prompt',
          metadata: const {'request_id': 'req-legacy'},
        ),
      );
      runtime.enqueueWorkItem(
        workItemId: 'work-legacy',
        sessionId: sessionId,
        requestId: 'req-legacy',
        providerInstanceId: providerId,
        modelId: modelId,
        payload: const {
          'message': 'legacy rejected prompt',
          'eventMetadata': <String, dynamic>{},
          'runId': 'run-legacy',
        },
        state: SessionWorkState.blocked,
        continuationMetadata: {
          'owner_run_id': 'run-legacy',
          'owner_generation': 1,
          'checkpoint_kind': AgentRunner.checkpointKindInitialModelRequest,
          'currently_executing_tools': const <String>[],
        },
      );
      runtime.upsertNotice(
        sessionId: sessionId,
        requestId: 'req-legacy',
        runId: 'run-legacy',
        status: 'blocked',
        reason: 'invalidRequest',
        severity: 'error',
        title: 'The request format was rejected by 460a provider.',
        message: 'The request format was rejected by 460a provider.',
        providerInstanceId: providerId,
        providerDisplayName: '460a provider',
        actions: const ['change_provider'],
      );
      runtime.enqueueWorkItem(
        workItemId: 'work-legacy-next',
        sessionId: sessionId,
        requestId: 'req-next-legacy',
        providerInstanceId: providerId,
        modelId: modelId,
        payload: const {
          'message': 'queued after legacy',
          'eventMetadata': <String, dynamic>{},
          'runId': 'req-next-legacy',
        },
      );

      final restored = SessionRunOrchestrator();
      await responseSub.cancel();
      orchestrator.dispose();
      getIt.registerSingleton<SessionRunOrchestrator>(restored);
      responses = [];
      eventLog.clear();
      responseSub = restored.responses.listen(responses.add);
      await restored.restorePersistedState();
    await Future<void>.delayed(Duration.zero);

      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-legacy')?.state,
      SessionWorkState.blocked,
      );
    expect(runtime.findNotice(sessionId)?.reason, 'invalidRequest');
    expect(runtime.findNotice(sessionId)?.requestId, 'req-legacy');
    expect(failedRows(sessionId), isEmpty);
    expect(adapter.calls, 0);
      expect(
      runtime.workItems.findByRequestId(sessionId, 'req-next-legacy')?.state,
      SessionWorkState.queued,
  );

      // A new message replaces the preserved legacy owner instead of
      // resuming it, then the queue drains in FIFO order.
      await restored.handleEvent(
        think(sessionId, 'req-after-legacy', message: 'after legacy'),
      );
      await terminalFor('req-next-legacy');
      await terminalFor('req-after-legacy');

      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-legacy')?.state,
        SessionWorkState.cancelled,
      );
      expect(runtime.findNotice(sessionId), isNull);
      expect(adapter.calls, 2, reason: 'the legacy request is never resumed');
  });

  test('a restart preserves an ambiguous legacy blocked owner', () async {
    final session = sessions.createSession(modelId, providerId: providerId);
    final sessionId = session.sessionId;
    sessions.appendRootUserMessage(
      sessionId,
      Message(
        role: MessageRole.user,
        content: 'ambiguous interrupted prompt',
        metadata: const {'request_id': 'req-ambiguous'},
      ),
    );
    runtime.enqueueWorkItem(
      workItemId: 'work-ambiguous',
      sessionId: sessionId,
      requestId: 'req-ambiguous',
      providerInstanceId: providerId,
      modelId: modelId,
      payload: const {
        'message': 'ambiguous interrupted prompt',
        'eventMetadata': <String, dynamic>{},
        'runId': 'run-ambiguous',
      },
      state: SessionWorkState.blocked,
      continuationMetadata: {
        'owner_run_id': 'run-ambiguous',
        'owner_generation': 1,
        'checkpoint_kind': ContinuationCheckpointCoordinator
            .checkpointKindModelRequestInFlight,
        'currently_executing_tools': const <String>[],
      },
    );
    runtime.upsertNotice(
      sessionId: sessionId,
      requestId: 'req-ambiguous',
      runId: 'run-ambiguous',
      status: 'blocked',
      reason: 'unknown',
      severity: 'error',
      title: 'Provider request was interrupted',
      message: 'The provider request outcome is unknown.',
      providerInstanceId: providerId,
      actions: const ['stop', 'retry', 'change_provider'],
    );
    runtime.enqueueWorkItem(
      workItemId: 'work-ambiguous-next',
      sessionId: sessionId,
      requestId: 'req-ambiguous-next',
      providerInstanceId: providerId,
      modelId: modelId,
      payload: const {
        'message': 'queued behind ambiguous',
        'eventMetadata': <String, dynamic>{},
        'runId': 'req-ambiguous-next',
      },
    );

    final restored = SessionRunOrchestrator();
    await responseSub.cancel();
    orchestrator.dispose();
    getIt.registerSingleton<SessionRunOrchestrator>(restored);
    responses = [];
    responseSub = restored.responses.listen(responses.add);
    await restored.restorePersistedState();
    await Future<void>.delayed(Duration.zero);

    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-ambiguous')?.state,
      SessionWorkState.blocked,
    );
    expect(runtime.findNotice(sessionId)?.reason, 'unknown');
    expect(failedRows(sessionId), isEmpty);
    expect(adapter.calls, 0);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-ambiguous-next')?.state,
      SessionWorkState.queued,
    );
  });
}

class TerminalFailureRecordReason {
  static String of(RuntimeFailureReason reason) {
    final name = reason.name;
    final out = StringBuffer();
    for (var i = 0; i < name.length; i++) {
      final ch = name[i];
      if (ch.toUpperCase() == ch && ch.toLowerCase() != ch && i > 0) {
        out.write('_');
      }
      out.write(ch.toLowerCase());
    }
    return out.toString();
  }
}
