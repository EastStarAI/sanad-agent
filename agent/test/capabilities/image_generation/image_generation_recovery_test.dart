import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/tool_builders/generate_image_tool.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/provider_runtime/image_generation/image_generation_binding.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/adapters/tool_result_wire_codec.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/history_healer.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/engine/runtime/tool_terminal_record.dart';
import 'package:sanad_agent/engine/runtime/tool_terminalization_service.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/media/tool_result_media_store.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/interrupted_tool_resolver.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:test/test.dart';

import '../../support/image_generation_test_support.dart';
import '../../support/isolated_sanad_test_home.dart';
import '../../support/memory_workspace_policy_store.dart';

class _AllowBridge extends PlatformRuntimeBridge {
  int requestCount = 0;

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    requestCount++;
    return const {'allowed': true, 'scope': 'once'};
  }
}

class _ScriptedAdapter implements LLMAdapter {
  _ScriptedAdapter(this._steps);

  final List<Future<AgentResponse> Function()> _steps;
  int calls = 0;
  final List<List<Message>> histories = [];

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) {
    final step = _steps[calls < _steps.length ? calls : _steps.length - 1];
    calls++;
    histories.add(history.cast<Message>().toList());
    return step();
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

class _FakeImageBinding implements ImageGenerationBinding {
  _FakeImageBinding(this._outcome);

  final ImageGenerationOutcome Function() _outcome;
  final List<ImageGenerationRequest> requests = [];

  @override
  bool get acceptsSourcePicture => false;

  @override
  ImageGenerationSourcePictureLimits? get sourcePictureLimits => null;

  @override
  Future<ImageGenerationOutcome> generateImage(
    ImageGenerationRequest request, {
    Future<void>? cancelSignal,
    bool Function()? isCancelled,
    void Function()? onRequestSent,
  }) async {
    requests.add(request);
    onRequestSent?.call();
    return _outcome();
  }
}

class _RecordingCallbacks extends ToolExecutionCallbacks {
  final Map<String, String> results = {};

  @override
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  }) async {
    results[toolCall.id] = result;
  }

  @override
  void applyPendingSteerToToolResults(int numToolCalls) {}

  @override
  int currentHistoryLength() => results.length;

  @override
  RouteImageSupport currentImageSupport() => RouteImageSupport.unknown;

  @override
  bool isToolMessagePresent(String toolCallId) =>
      results.containsKey(toolCallId);

  @override
  void saveHistory() {}
}

void main() {
  useIsolatedSanadTestHome();

  const sessionId = 'session-fake-recovery-1';
  const workItemId = 'work-fake-recovery-1';
  const toolCallId = 'call-fake-recovery-1';

  ImageGenerationSuccess pngSuccess() => ImageGenerationSuccess(
    bytes: base64.decode(fakeGeneratedPngBase64),
    statusCode: 200,
    reportedQuality: 'low',
    reportedSize: '1024x1024',
  );

  PermissionManager allowAll(MemoryWorkspacePolicyStore policyStore) =>
      PermissionManager(
        policyStore: policyStore,
        platformRuntimeBridge: _AllowBridge(),
        checkpointStore: NoopSuspendedCheckpointStore(),
      );

  ToolExecutionCoordinator coordinatorFor(ToolsRegistry registry) =>
      ToolExecutionCoordinator(
        sessionId: sessionId,
        registry: registry,
        sessionManager: SessionManager(),
        pluginManager: PluginManager(),
        checkpointCoordinator: ContinuationCheckpointCoordinator(
          sessionId: sessionId,
        ),
      );

  ToolsRegistry registryFor(
    _FakeImageBinding binding,
    MemoryWorkspacePolicyStore policyStore, {
    String mediaHome = '/unused',
  }) => ToolsRegistry()
    ..registerTool(
      buildGenerateImageTool(
        binding: binding,
        permissionManager: allowAll(policyStore),
        mediaStore: ToolResultMediaStore(
          stateHome: mediaHome,
          enforcePermissions: false,
        ),
      ),
    );

  test('crash interrupted generate_image reports unknown, may have been generated', () async {
    final resolver = const InterruptedToolResolver();
    final assistant = Message(
      role: MessageRole.assistant,
      content: 'Generate a picture',
      toolCalls: [
        ToolCall(
          id: toolCallId,
          name: 'generate_image',
          arguments: const {'prompt': 'A red circle'},
        ),
      ],
    );
    final startedAt = DateTime.utc(2026, 12, 31, 12).toIso8601String();

    final prepared = await resolver.prepare(
      sessionId: sessionId,
      continuationMetadata: {
        'currently_executing_tools': [toolCallId],
        'tool_started_at': {toolCallId: startedAt},
        'executing_tool_progress': {
          toolCallId: {'tool_name': 'generate_image', 'request_sent': true},
        },
      },
      history: [assistant],
      runId: 'run-fake-recovery',
      generation: 1,
    );

    expect(prepared.records, hasLength(1));
    expect(prepared.records.single.toolName, 'generate_image');
    expect(prepared.records.single.status, ToolTerminalStatus.interrupted);
    expect(
      prepared.records.single.message,
      contains('unknown, may have been generated'),
    );
    expect(
      prepared.historyMessages[toolCallId]!.content,
      contains('unknown, may have been generated'),
    );
  });

  test('crash interrupted other tool keeps the generic unknown wording', () async {
    final resolver = const InterruptedToolResolver();
    final assistant = Message(
      role: MessageRole.assistant,
      content: 'Read a file',
      toolCalls: [
        ToolCall(id: 'call-other', name: 'file_read', arguments: const {}),
      ],
    );
    final prepared = await resolver.prepare(
      sessionId: sessionId,
      continuationMetadata: {
        'currently_executing_tools': ['call-other'],
      },
      history: [assistant],
      runId: 'run-other',
      generation: 1,
    );
    expect(prepared.records.single.message, contains('outcome is unknown'));
    expect(
      prepared.records.single.message,
      isNot(contains('may have been generated')),
    );
  });

  test('history heal marks unanswered generate_image with unknown wording', () {
    final sessionManager = SessionManager();
    final session = sessionManager.createSession('test-model');
    final history = [
      Message(
        role: MessageRole.assistant,
        toolCalls: [
          ToolCall(
            id: 'call-gen-heal',
            name: 'generate_image',
            arguments: const {},
          ),
          ToolCall(id: 'call-file-heal', name: 'file_read', arguments: const {}),
        ],
      ),
    ];

    HistoryHealer.healHistory(
      history: history,
      sessionManager: sessionManager,
      sessionId: session.sessionId,
    );

    final healed = {
      for (final message in history.where((m) => m.role == MessageRole.tool))
        message.toolCallId!: message.content,
    };
    expect(
      healed['call-gen-heal'],
      contains('unknown, may have been generated'),
    );
    expect(healed['call-file-heal'], contains('agent stopped unexpectedly'));
    expect(
      healed['call-file-heal'],
      isNot(contains('may have been generated')),
    );
  });

  test('Stop terminalization after send says unknown until attempt progress', () async {
    final state = AgentStateDatabase.inMemory();
    addTearDown(state.dispose);
    final repo = PersistedRuntimeStateRepository.fromState(state);
    state.db.execute(
      "INSERT INTO sessions (session_id, model, created_at, updated_at) "
      "VALUES ('$sessionId', 'gpt-4o', '2026-12-31', '2026-12-31')",
    );
    repo.executionState.enqueueWorkItem(
      workItemId: workItemId,
      sessionId: sessionId,
      state: SessionWorkState.running,
      continuationMetadata: {
        'currently_executing_tools': ['call-sent', 'call-before-send'],
        'executing_tool_progress': {
          'call-sent': {'tool_name': 'generate_image', 'request_sent': true},
          'call-before-send': {'tool_name': 'generate_image'},
        },
      },
    );
    final assistant = Message(
      role: MessageRole.assistant,
      toolCalls: [
        ToolCall(
          id: 'call-sent',
          name: 'generate_image',
          arguments: const {'prompt': 'a'},
        ),
        ToolCall(
          id: 'call-before-send',
          name: 'generate_image',
          arguments: const {'prompt': 'b'},
        ),
      ],
    );
    final service = ToolTerminalizationService(repository: repo);
    final prepared = service.prepareExecutingTools(
      sessionId: sessionId,
      history: [assistant],
      workItemId: workItemId,
      runId: 'run-stop',
      generation: 1,
    );

    final sent = prepared.recordFor('call-sent')!;
    expect(sent.status, ToolTerminalStatus.cancelled);
    expect(sent.message, contains('unknown, may have been generated'));
    final beforeSend = prepared.recordFor('call-before-send')!;
    expect(beforeSend.status, ToolTerminalStatus.cancelled);
    expect(beforeSend.message, isNot(contains('may have been generated')));
  });

  test('restart mid-call skips non-replay-safe generate_image without a second request', () async {
    final state = AgentStateDatabase.inMemory();
    addTearDown(state.dispose);
    final persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    state.db.execute(
      "INSERT INTO sessions (session_id, model, created_at, updated_at) "
      "VALUES ('$sessionId', 'gpt-4o', '2026-12-31', '2026-12-31')",
    );
    persisted.executionState.enqueueWorkItem(
      workItemId: workItemId,
      sessionId: sessionId,
      state: SessionWorkState.running,
      continuationMetadata: {
        'currently_executing_tools': [toolCallId],
        'executing_tool_progress': {
          toolCallId: {'tool_name': 'generate_image', 'request_sent': true},
        },
      },
    );

    final binding = _FakeImageBinding(pngSuccess);
    final policyStore = MemoryWorkspacePolicyStore();
    addTearDown(policyStore.dispose);
    final registry = registryFor(binding, policyStore);
    expect(registry.getTool('generate_image')!.restartReplaySafe, isFalse);
    final callbacks = _RecordingCallbacks();
    await coordinatorFor(registry).executeToolCalls(
      [
        ToolCall(
          id: toolCallId,
          name: 'generate_image',
          arguments: const {'prompt': 'A red circle'},
        ),
      ],
      parallel: false,
      callbacks: callbacks,
      ctx: (
        currentTurnStartIndex: 0,
        currentModelStepId: 'step-fake-restart',
      ),
    );

    expect(binding.requests, isEmpty);
    expect(
      callbacks.results[toolCallId],
      contains('unknown, may have been generated'),
    );
  });

  test('duplicate generate_image call id in one batch sends one paid request', () async {
    final state = AgentStateDatabase.inMemory();
    addTearDown(state.dispose);
    final persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    state.db.execute(
      "INSERT INTO sessions (session_id, model, created_at, updated_at) "
      "VALUES ('$sessionId', 'gpt-4o', '2026-12-31', '2026-12-31')",
    );
    persisted.executionState.enqueueWorkItem(
      workItemId: workItemId,
      sessionId: sessionId,
      state: SessionWorkState.running,
      continuationMetadata: const {},
    );
    final temp = Directory.systemTemp.createTempSync('image-dup-media-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final binding = _FakeImageBinding(pngSuccess);
    final policyStore = MemoryWorkspacePolicyStore();
    addTearDown(policyStore.dispose);
    final callbacks = _RecordingCallbacks();
    final call = ToolCall(
      id: toolCallId,
      name: 'generate_image',
      arguments: const {'prompt': 'A red circle'},
    );
    await coordinatorFor(
      registryFor(binding, policyStore, mediaHome: temp.path),
    ).executeToolCalls(
      [call, call],
      parallel: false,
      callbacks: callbacks,
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-duplicate'),
    );
    expect(binding.requests, hasLength(1));
    expect(callbacks.results, hasLength(1));
    expect(callbacks.results[toolCallId], contains('Generated image'));
  });

  AgentResponse imageCalls(int copies, {String prompt = 'A red circle'}) =>
      AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          toolCalls: List.filled(
            copies,
            ToolCall(
              id: toolCallId,
              name: 'generate_image',
              arguments: {'prompt': prompt},
            ),
          ),
        ),
      );

  AgentResponse reply(String content) => AgentResponse(
    message: Message(role: MessageRole.assistant, content: content),
  );

  /// Every assistant call is answered by exactly its own tool result.
  void expectPairedHistory(List<Message> history, {required int rounds}) {
    var seen = 0;
    for (var i = 0; i < history.length; i++) {
      final calls = history[i].toolCalls;
      if (calls == null || calls.isEmpty) continue;
      seen++;
      final results = history
          .skip(i + 1)
          .takeWhile((m) => m.role == MessageRole.tool)
          .toList();
      expect(calls, hasLength(1));
      expect(results.map((m) => m.toolCallId), [toolCallId]);
      expect(results.single.content, contains('Generated image'));
    }
    expect(seen, rounds);
    // Throws on duplicate or unpaired ids in an image result batch.
    ToolResultWireCodec.ollamaMessages(
      history,
      messageToWire: (m) => {'role': m.role.name},
      supportsImageInput: true,
    );
  }

  for (final streaming in [false, true]) {
    final path = streaming ? 'stream' : 'non-stream';
    test(
      'same id with different image arguments is not a repeat ($path)',
      () async {
        final temp = Directory.systemTemp.createTempSync(
          'image-distinct-media-',
        );
        addTearDown(() => temp.deleteSync(recursive: true));
        final binding = _FakeImageBinding(pngSuccess);
        final policyStore = MemoryWorkspacePolicyStore();
        addTearDown(policyStore.dispose);
        final red = imageCalls(1).message;
        final blue = imageCalls(1, prompt: 'A blue square').message;
        final adapter = _ScriptedAdapter([
          () async => AgentResponse(
            message: red.copyWith(
              toolCalls: [
                ...red.toolCalls!,
                ...blue.toolCalls!,
                ...imageCalls(1, prompt: 'A blue square').message.toolCalls!,
              ],
            ),
          ),
          () async => reply('done'),
        ]);
        final manager = SessionManager();
        final runner = AgentRunner(
          adapter,
          registryFor(binding, policyStore, mediaHome: temp.path),
          manager,
          existingSessionId: manager.createSession('model-a').sessionId,
        );
        if (streaming) {
          await runner.streamMessage('Draw both').drain<void>();
        } else {
          await runner.sendMessage('Draw both');
        }

        expect(binding.requests.map((request) => request.prompt), [
          'A red circle',
          'A blue square',
        ]);
        expect(
          runner.history
              .expand((message) => message.toolCalls ?? const <ToolCall>[])
              .map((call) => call.arguments['prompt']),
          ['A red circle', 'A blue square'],
        );
      },
    );

    test('a repeated call in one batch stays projectable ($path)', () async {
      final temp = Directory.systemTemp.createTempSync('image-batch-media-');
      addTearDown(() => temp.deleteSync(recursive: true));
      final binding = _FakeImageBinding(pngSuccess);
      final policyStore = MemoryWorkspacePolicyStore();
      addTearDown(policyStore.dispose);
      final adapter = _ScriptedAdapter([
        () async => imageCalls(2),
        () async => reply('done'),
        () async => imageCalls(1),
        () async => reply('done again'),
      ]);
      final sessionManager = SessionManager();
      final runner = AgentRunner(
        adapter,
        registryFor(binding, policyStore, mediaHome: temp.path),
        sessionManager,
        existingSessionId: sessionManager.createSession('model-a').sessionId,
      );
      Future<void> turn(String text) async => streaming
          ? await runner.streamMessage(text).drain<void>()
          : await runner.sendMessage(text);

      await turn('Draw a red circle');

      expect(binding.requests, hasLength(1));
      expect(adapter.calls, 2);
      expectPairedHistory(adapter.histories.last, rounds: 1);

      // A new user turn is a fresh call, even with the same id and arguments.
      await turn('Draw it again');

      expect(binding.requests, hasLength(2));
    });
  }

  test('real provider failover resumes after image result with one send', () async {
    final state = AgentStateDatabase.inMemory();
    addTearDown(state.dispose);
    final persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    final repo = ProviderInstanceRepository.fromDatabase(state.db);
    final now = DateTime.utc(2026, 12, 31, 12);
    for (final id in ['provider-old', 'provider-new']) {
      repo.createInstance(
        ProviderInstance(
          id: id,
          templateId: 'openai',
          displayName: id,
          protocol: ProviderProtocol.openaiCompatible,
          authMethod: ProviderAuthMethod.apiKey,
          defaultModel: 'model-a',
          status: InstanceStatus.ready,
          createdAt: now,
          updatedAt: now,
        ),
      );
    }
    final recovery = RuntimeRecoveryService(
      repo,
      ProviderRateLimiter(),
      autoFailoverEnabled: true,
    );
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);
    final oldAdapter = _ScriptedAdapter([
      () async => AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(
              id: toolCallId,
              name: 'generate_image',
              arguments: const {'prompt': 'A red circle'},
            ),
          ],
        ),
      ),
      () async => throw const LlmHttpException(
        statusCode: 429,
        body: '{"error":{"message":"rate limit"}}',
        headers: {},
        operation: 'chat.completions',
      ),
    ]);
    // The fallback provider repeats the paid call before it answers.
    final newAdapter = _ScriptedAdapter([
      () async => imageCalls(1),
      () async => reply('Recovered on new provider'),
    ]);
    getIt.registerSingleton<AgentRuntimeService>(
      AgentRuntimeService(
        Config(),
        repo,
        rateLimiter: ProviderRateLimiter(),
        recoveryService: recovery,
        adapterFactory: (signature) =>
            signature.providerInstanceId == 'provider-old'
            ? oldAdapter
            : newAdapter,
      ),
    );
    final temp = Directory.systemTemp.createTempSync('image-failover-media-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final binding = _FakeImageBinding(pngSuccess);
    final policyStore = MemoryWorkspacePolicyStore();
    addTearDown(policyStore.dispose);
    final registry = registryFor(binding, policyStore, mediaHome: temp.path);
    final sessionManager = SessionManager();
    final session = sessionManager.createSession('model-a');
    sessionManager.updateSessionProviderId(session.sessionId, 'provider-old');
    persisted.executionState.enqueueWorkItem(
      workItemId: workItemId,
      sessionId: session.sessionId,
      state: SessionWorkState.running,
      continuationMetadata: const {
        'owner_run_id': 'run-failover',
        'owner_generation': 1,
      },
    );
    final runner = AgentRunner(
      oldAdapter,
      registry,
      sessionManager,
      existingSessionId: session.sessionId,
    );

    final response = await runner.sendMessage('Draw a red circle');

    expect(binding.requests, hasLength(1));
    expect(oldAdapter.calls, 2);
    expect(newAdapter.calls, 2);
    expectPairedHistory(newAdapter.histories.last, rounds: 2);
    expectPairedHistory(
      sessionManager.getSession(session.sessionId)!.messages,
      rounds: 2,
    );
    expect(response.content, 'Recovered on new provider');
    expect(
      sessionManager.getSession(session.sessionId)?.providerId,
      'provider-new',
    );
  });
}
