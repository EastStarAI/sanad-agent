/// Plan 566 atomic pending-steer send-now and separate steer user rows:
/// drives the real `SessionRunOrchestrator`, durable DB, and runner with a
/// scripted adapter and a cooperatively cancelled gate tool.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sanad_agent/capabilities/hooks/turn_hooks.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/core/agent_runtime_service.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/user_attachment.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/base_openai_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/adapters/provider_registry.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/compaction/compaction.dart';
import 'package:sanad_agent/engine/context/compaction_summarizer.dart';
import 'package:sanad_agent/engine/context/context_compaction_engine.dart';
import 'package:sanad_agent/engine/runtime/compaction_coordinator.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/compaction/compaction_activation_service.dart';
import 'package:sanad_agent/evolution/compaction/model_projection_builder.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/compaction_boundary_repository.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_history_revision_repository.dart';
import 'package:sanad_agent/evolution/db/session_projection_revision_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/pending_steer_send_now_coordinator.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/pending_steer_send_now.dart';
import 'package:sanad_agent/evolution/models/session_execution_snapshot.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_control_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_query_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/session_turn_replay_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/notifications/session_notification_switch.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

import '../../support/in_memory_auth_manager.dart';

class _GateTool extends BaseTool {
  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();
  final Completer<void> cancellationStarted = Completer<void>();
  Completer<void>? cancellationRelease;

  @override
  ToolSchema get schema =>
      ToolSchema(name: 'gate_tool', description: 'gate', parameters: {});

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    if (!started.isCompleted) started.complete();
    final scope = context?.cancellationScope;
    final cleanup = cancellationRelease;
    if (scope != null && cleanup != null) {
      scope.register('gate_cleanup', () async {
        if (!cancellationStarted.isCompleted) {
          cancellationStarted.complete();
        }
        await cleanup.future;
      });
    }
    await Future.any<void>([
      release.future,
      if (scope != null) scope.whenCancelled,
    ]);
    if (scope != null && !scope.isPublicationOpen) {
      if (!cancellationStarted.isCompleted) {
        cancellationStarted.complete();
      }
      if (cleanup != null) await cleanup.future;
      return ToolExecutionResult.text(
        'cancelled while running',
        isError: true,
      );
    }
    return ToolExecutionResult.text('gate result');
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

class _ScriptedAdapter implements LLMAdapter {
  final List<String> lastUserByCall = [];
  final List<List<String>> userMessagesByCall = [];
  final List<List<ToolSchema>?> toolsByCall = [];
  final List<List<Message>> providerRequests = [];
  void Function(int call, List<Message> history)? onGenerate;
  int calls = 0;
  final Map<String, int> _promptCalls = {};
  final Map<String, Completer<void>> responseGates = {};
  final Map<String, Completer<void>> responseGateEntered = {};

  String? overflowOnLastUser;

  void releaseResponseGates() {
    for (final gate in responseGates.values) {
      if (!gate.isCompleted) gate.complete();
    }
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 4096;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];

  @override
  Future<AgentResponse> generateResponse(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async {
    calls++;
    providerRequests.add(List<Message>.unmodifiable(history));
    toolsByCall.add(
      tools == null ? null : List<ToolSchema>.unmodifiable(tools),
    );
    onGenerate?.call(calls, history);
    userMessagesByCall.add([
      for (final message in history)
        if (message.role == MessageRole.user) message.content ?? '',
    ]);
    final lastUser = history.reversed
        .firstWhere(
          MessageHistoryIdentity.isRootUser,
          orElse: () => Message(role: MessageRole.user, content: ''),
        )
        .content ??
        '';
    lastUserByCall.add(lastUser);
    final overflow = overflowOnLastUser;
    if (overflow != null && lastUser == overflow) {
      overflowOnLastUser = null;
      throw LlmHttpException(
        statusCode: 400,
        body: 'maximum context length exceeded',
        headers: const {},
        operation: 'chat.completions',
      );
    }
    _promptCalls[lastUser] = (_promptCalls[lastUser] ?? 0) + 1;
    final gate = responseGates[lastUser];
    if (gate != null) {
      final entered = responseGateEntered.putIfAbsent(
        lastUser,
        () => Completer<void>(),
      );
      if (!entered.isCompleted) entered.complete();
      await gate.future;
    }
    if (lastUser == 'Use gate tool' && _promptCalls[lastUser] == 1) {
      return AgentResponse(
        isToolCall: true,
        message: Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(id: 'gate-call-1', name: 'gate_tool', arguments: {}),
          ],
        ),
      );
    }
    if (lastUser == 'Initial late prompt') {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Initial late answer',
        ),
      );
    }
    if (lastUser == 'Late steer request') {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Late steer answered',
        ),
      );
    }
    if (lastUser == 'Second steer text') {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Steers answered',
        ),
      );
    }
    if (lastUser == 'Batch second steer') {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Batch steers answered',
        ),
      );
    }
    if (history.any(
          (message) =>
              message.metadata?['request_id'] == 'req-queued-file',
        )) {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Queued file answered',
        ),
      );
    }
    if (history.any(
          (message) =>
              message.metadata?['request_id'] == 'req-file-batch-2',
        )) {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'File batch answered',
        ),
      );
    }
    if (lastUser == 'Retry same steer') {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Retry same answered',
        ),
      );
    }
    if (lastUser == 'Queued old text') {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Queued old answered',
        ),
      );
    }
    if (lastUser == 'Normal after delete') {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Normal after delete answered',
        ),
      );
    }
    if (lastUser == 'Normal after stop race') {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Normal after stop race answered',
        ),
      );
    }
    if (lastUser == 'Normal after restart cleanup') {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Normal after restart cleanup answered',
        ),
      );
    }
    if (lastUser == 'Normal after delivered race') {
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'Normal after delivered race answered',
        ),
      );
    }
    return AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'ok'),
    );
  }

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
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
}

String _sseTextResponse(String content) =>
    'data: ${jsonEncode({
      'choices': [
        {
          'delta': {'content': content},
          'finish_reason': 'stop',
        },
      ],
    })}\n\ndata: [DONE]\n\n';

String _sseGateToolCallResponse() =>
    'data: ${jsonEncode({
      'choices': [
        {
          'delta': {
            'tool_calls': [
              {
                'index': 0,
                'id': 'gate-wire-call',
                'type': 'function',
                'function': {'name': 'gate_tool', 'arguments': '{}'},
              },
            ],
          },
          'finish_reason': null,
        },
      ],
    })}\n\ndata: ${jsonEncode({
      'choices': [
        {
          'delta': <String, dynamic>{},
          'finish_reason': 'tool_calls',
        },
      ],
    })}\n\ndata: [DONE]\n\n';

List<Map<String, dynamic>> _wireMessages(Map<String, dynamic> body) =>
    (body['messages'] as List<dynamic>)
        .cast<Map>()
        .map((message) => Map<String, dynamic>.from(message))
        .toList(growable: false);

List<Map<String, dynamic>> _wireContentParts(Map<String, dynamic> message) {
  final content = message['content'];
  if (content is! List) return const [];
  return content
      .cast<Map>()
      .map((part) => Map<String, dynamic>.from(part))
      .toList(growable: false);
}

List<Map<String, dynamic>> _wireImageParts(Map<String, dynamic> body) => [
  for (final message in _wireMessages(body))
    for (final part in _wireContentParts(message))
      if (part['type'] == 'image_url') part,
];

List<int> _decodeWireImagePart(Map<String, dynamic> part) {
  final imageUrl = Map<String, dynamic>.from(part['image_url'] as Map);
  final url = imageUrl['url'] as String;
  const prefix = 'data:image/png;base64,';
  expect(url, startsWith(prefix));
  return base64Decode(url.substring(prefix.length));
}

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

class _GatedSummarizer implements CompactionSummarizer {
  _GatedSummarizer({
    required this.entered,
    required this.release,
    required this.prompts,
    this.legacySummary,
  });

  final Completer<void> entered;
  final Completer<void> release;
  final List<String> prompts;

  /// Labeled legacy summary text for an engine path that parses sections
  /// instead of strict JSON; `null` keeps the JSON fixture.
  final String? legacySummary;

  @override
  Future<String> summarize({required String prompt}) async {
    prompts.add(prompt);
    if (!entered.isCompleted) entered.complete();
    await release.future;
    final legacy = legacySummary;
    if (legacy != null) return legacy;
    return '{"schemaVersion":1,"currentGoal":"gated summary",'
        '"latestUserRequest":"gated summary","successCriteria":"success",'
        '"constraints":"none","completedWork":"none","activeState":"working",'
        '"criticalContext":"gated summary","decisions":"none",'
        '"blockers":"none","filesAndPaths":"none","pendingAsks":"none",'
        '"remainingWork":"continue"}';
  }
}

class _SendNowRuntimeService extends AgentRuntimeService {
  _SendNowRuntimeService(super.config, super.repo, this.turnAdapter);

  final LLMAdapter turnAdapter;

  RouteSignature _signature({String? providerId, String? modelId}) =>
      RouteSignature(
        providerInstanceId: providerId ?? 'inst-send-now',
        templateId: kCustomProviderTemplateId,
        protocol: 'openai_compatible',
        normalizedBaseUrl: 'http://127.0.0.1:8088/v1',
        modelId: modelId ?? 'send-now-model',
        configRevision: 1,
        credentialRevision: 1,
      );

  @override
  RouteSignature resolveSignature({String? providerId, String? modelId}) =>
      _signature(providerId: providerId, modelId: modelId);

  @override
  LLMAdapter adapterForTurn(
    RouteSignature signature, {
    required String sessionId,
    String? requestId,
    String? runId,
    String? workItemId,
    int? generation,
    String? compactionId,
  }) => turnAdapter;
}

void main() {
  const providerId = 'inst-send-now';
  const modelId = 'send-now-model';
  const sessionId = 's-send-now';

  late Directory tempDir;
  late AgentStateDatabase state;
  late AttachmentStore attachmentStore;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late _ScriptedAdapter adapter;
  late LLMAdapter activeAdapter;
  late _GateTool gateTool;
  late SessionRunOrchestrator orchestrator;
  AgentRunner? lastRunner;
  late List<GatewayResponse> responses;
  late StreamSubscription<GatewayResponse> responseSub;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('send_now_');
    Directory('${tempDir.path}/memories').createSync(recursive: true);
    setSanadHomeOverride(tempDir.path);
    await getIt.reset();
    SessionManager.resetForTesting();
    getIt.allowReassignment = true;

    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    attachmentStore = AttachmentStore(state, stateHome: tempDir.path);
    await attachmentStore.initialize();
    getIt.registerSingleton<AttachmentStore>(attachmentStore);
    runtime = PersistedRuntimeStateRepository.fromState(
      state,
      attachmentStore: attachmentStore,
    );
    getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
    final repo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(repo);
    repo.createInstance(
      ProviderInstance(
        id: providerId,
        templateId: kCustomProviderTemplateId,
        displayName: 'Send now provider',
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
    getIt.registerSingleton<RuntimeRecoveryService>(
      RuntimeRecoveryService(repo, ProviderRateLimiter())
        ..attachPersistedState(runtime),
    );

    final workspace = LocalWorkspaceRuntimeService(
      sanadHomePath: tempDir.path,
      currentWorkingDirectory: tempDir.path,
    );
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(workspace);
    getIt.registerSingleton<LocalRuntimeCatalog>(
      LocalRuntimeCatalog(
        workspaceRuntimeService: workspace,
        mcpRuntimeManager: _NoopMcpRuntimeManager(),
      ),
    );
    getIt.registerSingleton<LocalRuntimeOrchestrator>(
      LocalRuntimeOrchestrator(workspace, getIt<LocalRuntimeCatalog>()),
    );

    adapter = _ScriptedAdapter();
    activeAdapter = adapter;
    gateTool = _GateTool();
    lastRunner = null;
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (runnerSessionId, _) {
        final registry = ToolsRegistry()..registerTool(gateTool);
        final runner = AgentRunner(
          activeAdapter,
          registry,
          sessions,
          existingSessionId: runnerSessionId,
          attachmentStore: attachmentStore,
        );
        lastRunner = runner;
        return runner;
      },
    );
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    responses = [];
    responseSub = orchestrator.responses.listen(responses.add);

    final now = DateTime.utc(2026, 10, 22);
    sessions.db.saveSession(
      SessionState(
        sessionId: sessionId,
        model: modelId,
        providerId: providerId,
        createdAt: now,
        updatedAt: now,
        lastUserMessageAt: now,
      ),
    );
  });

  tearDown(() async {
    adapter.releaseResponseGates();
    if (!gateTool.release.isCompleted) gateTool.release.complete();
    final cancellationRelease = gateTool.cancellationRelease;
    if (cancellationRelease != null && !cancellationRelease.isCompleted) {
      cancellationRelease.complete();
    }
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

  AgentTurnRequest turnRequest(
    String requestId, {
    required String message,
    bool queue = false,
    List<String> attachmentIds = const [],
  }) => AgentTurnRequest(
    sessionId: sessionId,
    message: message,
    providerInstanceId: providerId,
    model: modelId,
    requestId: requestId,
    deliveryIntent: queue
        ? MessageDeliveryIntent.queue
        : MessageDeliveryIntent.auto,
    metadata: {
      if (attachmentIds.isNotEmpty) 'attachment_ids': attachmentIds,
    },
  );

  GatewayEvent think(
    String requestId, {
    required String message,
    bool queue = false,
    List<String> attachmentIds = const [],
  }) => GatewayEvent(
    sessionId: sessionId,
    platformId: 'cli_client',
    type: 'think',
    message: Message(role: MessageRole.user, content: message),
    runId: requestId,
    turnRequest: turnRequest(
      requestId,
      message: message,
      queue: queue,
      attachmentIds: attachmentIds,
    ),
    metadata: {
      'command': 'think',
      'payload': {
        'session_id': sessionId,
        'request_id': requestId,
        'message': message,
        if (queue) 'delivery_intent': 'queue',
        if (attachmentIds.isNotEmpty) 'attachment_ids': attachmentIds,
      },
    },
  );

  GatewayEvent steer(String requestId, {required String message}) =>
      GatewayEvent(
        sessionId: sessionId,
        platformId: 'cli_client',
        type: 'steer',
        message: Message(role: MessageRole.user, content: message),
        runId: requestId,
        turnRequest: turnRequest(requestId, message: message),
        metadata: {
          'command': 'steer',
          'payload': {
            'session_id': sessionId,
            'request_id': requestId,
            'message': message,
          },
        },
      );

  Future<UserAttachment> stageAttachment({
    required String admissionId,
    String fileName = 'steer-file.png',
    List<int>? bytes,
  }) async {
    final upload = await attachmentStore.create(fileName: fileName);
    await attachmentStore.write(
      upload,
      bytes ?? const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
    );
    return attachmentStore.commit(
      upload,
      sessionId: sessionId,
      admissionId: admissionId,
    );
  }

  List<Map<String, dynamic>> canonical(String type) => responses
      .where(
        (response) =>
            response.message.metadata?['canonical_event_type'] == type,
      )
      .map(
        (response) => Map<String, dynamic>.from(
          response.message.metadata!['canonical_payload'] as Map,
        ),
      )
      .toList();

  Future<void> waitFor(bool Function() condition, {String? reason}) async {
    for (var i = 0; i < 600; i++) {
      if (condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
  }

  List<Message> persistedMessages() {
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

  BaseOpenAIAdapter installRealWireAdapter(
    List<Map<String, dynamic>> outgoingRequests, {
    required String finalAnswer,
  }) {
    final configFile = File('${tempDir.path}/config.yaml');
    configFile.writeAsStringSync('''
model_capabilities:
  "$modelId":
    supports_image_input: true
''');
    final wireConfig = Config(environment: {'SANAD_HOME': tempDir.path});
    getIt.registerSingleton<Config>(wireConfig);
    getIt.registerSingleton<RouteCapabilityResolver>(
      RouteCapabilityResolver(
        instances: getIt<ProviderInstanceRepository>(),
        config: wireConfig,
      ),
    );
    final wireAdapter = BaseOpenAIAdapter(
      wireConfig,
      ProviderRegistry.findByNameOrAlias(kCustomProviderTemplateId)!,
      providerInstanceId: providerId,
      defaultModelOverride: modelId,
      apiKeyOverride: 'test-api-key',
      baseUrlOverride: 'http://127.0.0.1:8088/v1',
      requestClientFactory: () => MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        outgoingRequests.add(body);
        if (outgoingRequests.length == 1) {
          return http.Response(
            _sseGateToolCallResponse(),
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }
        return http.Response(
          _sseTextResponse(finalAnswer),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }),
    );
    activeAdapter = wireAdapter;
    return wireAdapter;
  }

  Future<void> cancelPendingSteerViaHandler({
    required String targetRequestId,
    required String commandRequestId,
    String? recoveryOwnerToken,
  }) {
    final handler = SessionControlCommandHandler(
      orchestrator: orchestrator,
      persistedState: runtime,
    );
    return handler.handle(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionPendingSteerCancel,
        sessionId: sessionId,
        payload: {
          'session_id': sessionId,
          'request_id': targetRequestId,
          'command_request_id': commandRequestId,
          'recovery_owner_token': ?recoveryOwnerToken,
        },
      ),
      (_) async {},
    );
  }

  Future<void> deleteQueuedMessageViaHandler({
    required String targetRequestId,
    required String commandRequestId,
    String? recoveryOwnerToken,
  }) {
    final handler = SessionControlCommandHandler(
      orchestrator: orchestrator,
      persistedState: runtime,
    );
    return handler.handle(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionQueuedMessageDelete,
        sessionId: sessionId,
        payload: {
          'session_id': sessionId,
          'request_id': targetRequestId,
          'command_request_id': commandRequestId,
          'recovery_owner_token': ?recoveryOwnerToken,
        },
      ),
      (_) async {},
    );
  }

  Map<String, dynamic> historyPayload() {
    final envelope = SessionQueryHandler(
      sessionManager: sessions,
      bridge: _EnvelopeBridge(),
      persistedState: runtime,
    ).buildHistoryEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.getSessionHistory,
        sessionId: sessionId,
        payload: const {'request_id': 'pending-delete-history'},
      ),
    );
    return Map<String, dynamic>.from(envelope['payload'] as Map);
  }

  Future<void> queueMessage({
    required String requestId,
    required String message,
    UserAttachment? attachment,
  }) async {
    await orchestrator.handleEvent(
      think(
        requestId,
        message: message,
        queue: true,
        attachmentIds: attachment == null ? const [] : [attachment.id],
      ),
    );
    await waitFor(
      () => runtime
          .findAllWorkItems(sessionId)
          .any(
            (item) =>
                item.requestId == requestId &&
                item.state == SessionWorkState.queued,
          ),
      reason: 'queued message $requestId persisted',
    );
  }

  Future<void> cliStop(String requestId) => orchestrator
      .handleEvent(
        GatewayEvent(
          sessionId: sessionId,
          platformId: 'cli_client',
          type: 'stop',
          message: Message(role: MessageRole.user, content: ''),
          runId: requestId,
          metadata: {
            'command': 'stop',
            'payload': {
              'session_id': sessionId,
              'request_id': requestId,
            },
          },
        ),
      )
      .timeout(const Duration(seconds: 8));

  Future<Message> completeRootTurn({
    required String requestId,
    required String message,
  }) async {
    await orchestrator.handleEvent(think(requestId, message: message));
    await waitFor(
      () =>
          adapter.lastUserByCall.contains(message) &&
          !orchestrator.isSessionBusy(sessionId),
      reason: 'completed root turn',
    );
    return sessions.getMessages(sessionId).lastWhere(
      (row) =>
          row.role == MessageRole.user &&
          MessageHistoryIdentity.read(row).requestId == requestId,
    );
  }

  Future<Map<String, dynamic>> runReplayStopSource({
    required String commandRequestId,
    required Message target,
    required String action,
    String? message,
  }) async {
    final identity = MessageHistoryIdentity.read(target);
    final envelopes = <Map<String, dynamic>>[];
    final handler = SessionTurnReplayCommandHandler(
      orchestrator: orchestrator,
      sessionManager: sessions,
      persistedState: runtime,
      bridge: _EnvelopeBridge(),
      attachmentStore: attachmentStore,
      idleWaitTimeout: const Duration(seconds: 5),
      idlePollInterval: const Duration(milliseconds: 10),
    );
    await handler.handle(
      CanonicalEvent(
        type: CanonicalEventTypes.sessionTurnReplay,
        sessionId: sessionId,
        payload: {
          'session_id': sessionId,
          'request_id': commandRequestId,
          'target_request_id': identity.requestId ?? '',
          'target_message_id': identity.messageId,
          'target_turn_id': identity.turnId,
          'expected_history_revision':
              sessions.getSession(sessionId)?.historyRevision,
          'action': action,
          'message': ?message,
          'confirmed_replay_unsafe': true,
          'confirmed_drop_steers': false,
        },
      ),
      (envelope) async => envelopes.add(envelope),
    );
    return envelopes.single['payload'] as Map<String, dynamic>;
  }

  test(
    'send-now atomically interrupts the active tool, promotes pending steers '
    'ahead of older queued work, and serializes duplicate intents',
    () async {
      final settings = SanadSettingsStore(homeDirectoryPath: tempDir.path);
      await settings.saveAgentSettingsDocument({
        'hooks': {
          'UserPromptSubmit': [
            {
              'hooks': [
                {
                  'type': 'command',
                  'command':
                      r'''case "$(cat)" in *'First steer text'*) printf 'first hook';; *'Second steer text'*) printf 'second hook';; esac''',
                },
              ],
            },
          ],
        },
      });
      getIt.registerSingleton<TurnHookService>(
        TurnHookService(settingsStore: settings, userHomeDirectory: tempDir.path),
      );
      final rootTurn = orchestrator.handleEvent(
        think('req-root', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));

      await orchestrator.handleEvent(
        steer('req-steer-1', message: 'First steer text'),
      );
      await orchestrator.handleEvent(
        steer('req-steer-2', message: 'Second steer text'),
      );
      await orchestrator.handleEvent(
        think('req-queued-old', message: 'Queued old text', queue: true),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-steer-1') != null &&
            runtime.pendingInputs.find(sessionId, 'req-steer-2') != null,
        reason: 'pending steers persisted',
      );
      final pending1 = runtime.pendingInputs.find(sessionId, 'req-steer-1')!;
      final pending2 = runtime.pendingInputs.find(sessionId, 'req-steer-2')!;
      expect(pending1.messageId, isNotNull);
      expect(pending2.messageId, isNotNull);

      final first = orchestrator.sendPendingSteerNow(
        sessionId: sessionId,
        messageId: pending1.messageId!,
        requestId: 'cmd-now-1',
      );
      final second = orchestrator.sendPendingSteerNow(
        sessionId: sessionId,
        messageId: pending1.messageId!,
        requestId: 'cmd-now-2',
      );
      await Future.wait([first, second]).timeout(const Duration(seconds: 8));

      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Queued old text') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'promoted and older queued turns to finish',
      );

      final results = canonical('session.pending_steer_send_now_result');
      expect(results, hasLength(2));
      final promotedResult = results.firstWhere(
        (r) => r['outcome'] == 'promoted',
      );
      final duplicateResult = results.firstWhere(
        (r) => r['outcome'] == 'already_delivered',
      );
      expect(promotedResult['request_id'], 'cmd-now-1');
      expect(duplicateResult['request_id'], 'cmd-now-2');
      expect(promotedResult['target_message_id'], pending1.messageId);
      expect(promotedResult['interrupted_turn_id'], isNotNull);
      final promotedEntries = (promotedResult['promoted'] as List)
          .cast<Map>()
          .map((entry) => Map<String, dynamic>.from(entry))
          .toList();
      expect(promotedEntries.map((e) => e['request_id']).toList(), [
        'req-steer-1',
        'req-steer-2',
      ]);
      expect(
        promotedEntries.map((e) => e['message_id']).toList(),
        [pending1.messageId, pending2.messageId],
      );
      expect(
        promotedEntries.map((e) => e['turn_id']).toSet(),
        hasLength(1),
      );
      final sharedTurnId = promotedEntries.first['turn_id'] as String;
      for (final entry in promotedEntries) {
        expect(entry['role'], 'user');
        expect(entry['input_kind'], 'root_turn');
        expect(entry['replay_eligible'], isTrue);
      }
      expect(
        promotedResult['stopped_tool_call_ids'],
        ['gate-call-1'],
      );

      expect(canonical('stopped'), hasLength(1));
      expect(canonical('session.stop_draft_recovery'), isEmpty);

      final pendingChanges = canonical('session.pending_steer_changed');
      final deliveredChanges = pendingChanges
          .where((change) => change['state'] == 'delivered')
          .toList();
      expect(deliveredChanges, hasLength(2));
      for (final change in deliveredChanges) {
        expect(change['delivery_mode'], 'user_row');
        expect(change['send_now_request_id'], 'cmd-now-1');
      }

      // Event order: cancelled tool, stopped, pending changes, promoted user
      // rows, result, then the next turn's events.
      int indexOfResponse(bool Function(GatewayResponse) test) =>
          responses.indexWhere(test);
      final cancelledIndex = indexOfResponse(
        (r) => r.isToolCancelled && r.toolCallId == 'gate-call-1',
      );
      final stoppedIndex = indexOfResponse(
        (r) => r.message.metadata?['canonical_event_type'] == 'stopped',
      );
      final firstPendingChangeIndex = indexOfResponse(
        (r) =>
            r.message.metadata?['canonical_event_type'] ==
                'session.pending_steer_changed' &&
            (r.message.metadata?['canonical_payload'] as Map?)?['state'] ==
                'delivered',
      );
      final promotedRowIndex = indexOfResponse(
        (r) =>
            r.message.role == MessageRole.user &&
            r.message.content == 'First steer text',
      );
      final secondPromotedRowIndex = indexOfResponse(
        (r) =>
            r.message.role == MessageRole.user &&
            r.message.content == 'Second steer text',
      );
      final resultIndex = indexOfResponse(
        (r) =>
            r.message.metadata?['canonical_event_type'] ==
            'session.pending_steer_send_now_result',
      );
      final nextTurnIndex = indexOfResponse(
        (r) =>
            r.message.role == MessageRole.assistant &&
            r.message.content == 'Steers answered',
      );
      expect(cancelledIndex, greaterThanOrEqualTo(0));
      expect(stoppedIndex, greaterThan(cancelledIndex));
      expect(firstPendingChangeIndex, greaterThan(stoppedIndex));
      expect(promotedRowIndex, greaterThan(firstPendingChangeIndex));
      expect(secondPromotedRowIndex, greaterThan(promotedRowIndex));
      expect(resultIndex, greaterThan(secondPromotedRowIndex));
      expect(nextTurnIndex, greaterThan(resultIndex));

      final cancelledResponse = responses[cancelledIndex];
      expect(cancelledResponse.isToolError, isTrue);
      expect(cancelledResponse.message.metadata?['status'], 'cancelled');
      expect(cancelledResponse.message.metadata?['reason'], 'user_stop');
      final liveEnvelope =
          jsonDecode(cancelledResponse.message.content ?? '')
              as Map<String, dynamic>;
      expect(liveEnvelope.keys.toSet(), {
        'isError',
        'output',
        'duration_ms',
        'terminal_reason',
      });
      expect(liveEnvelope['isError'], isTrue);
      expect(liveEnvelope['output'], 'Command cancelled by user.');
      expect(liveEnvelope['duration_ms'], isA<int>());
      expect(liveEnvelope['terminal_reason'], 'cancelled_by_user');

      // Each promoted root is echoed once by the pre-commit event; the runner
      // must not echo it again.
      expect(
        responses
            .where(
              (r) =>
                  r.message.role == MessageRole.user &&
                  r.message.content == 'First steer text' &&
                  r.message.metadata?['queued'] != true,
            )
            .length,
        1,
      );
      expect(
        responses
            .where(
              (r) =>
                  r.message.role == MessageRole.user &&
                  r.message.content == 'Second steer text' &&
                  r.message.metadata?['queued'] != true,
            )
            .length,
        1,
      );

      // The promoted batch ran as one turn ahead of the older FIFO queued
      // message, with both promoted user rows in receipt order.
      const firstHook = '[UserPromptSubmit hook output]\nfirst hook';
      const secondHook = '[UserPromptSubmit hook output]\nsecond hook';
      expect(adapter.userMessagesByCall[1], [
        'Use gate tool',
        'First steer text',
        'Second steer text',
        firstHook,
        secondHook,
      ]);
      expect(adapter.lastUserByCall, [
        'Use gate tool',
        'Second steer text',
        'Queued old text',
      ]);
      expect(adapter.userMessagesByCall[2], [
        'Use gate tool',
        'First steer text',
        'Second steer text',
        firstHook,
        secondHook,
        'Queued old text',
      ]);
      int answerIndex(String content) => responses.indexWhere(
        (r) =>
            r.message.role == MessageRole.assistant &&
            r.message.content == content,
      );
      expect(answerIndex('Steers answered'), greaterThan(resultIndex));
      expect(
        answerIndex('Queued old answered'),
        greaterThan(answerIndex('Steers answered')),
      );

      final messages = persistedMessages();
      final cancelledTool = messages.firstWhere(
        (m) => m.role == MessageRole.tool && m.toolCallId == 'gate-call-1',
      );
      final persistedEnvelope =
          jsonDecode(cancelledTool.content ?? '') as Map<String, dynamic>;
      expect(persistedEnvelope.keys.toSet(), {
        'isError',
        'output',
        'duration_ms',
        'terminal_reason',
      });
      expect(persistedEnvelope['isError'], isTrue);
      expect(persistedEnvelope['output'], 'Command cancelled by user.');
      expect(persistedEnvelope['duration_ms'], isA<int>());
      expect(persistedEnvelope['terminal_reason'], 'cancelled_by_user');
      expect(cancelledTool.metadata?['status'], 'cancelled');
      expect(cancelledTool.metadata?['reason'], 'user_stop');
      final firstRoot = messages.firstWhere(
        (m) =>
            m.role == MessageRole.user &&
            m.metadata?['request_id'] == 'req-steer-1',
      );
      final secondRoot = messages.firstWhere(
        (m) =>
            m.role == MessageRole.user &&
            m.metadata?['request_id'] == 'req-steer-2',
      );
      for (final root in [firstRoot, secondRoot]) {
        final identity = MessageHistoryIdentity.read(root);
        expect(identity.inputKind, MessageHistoryIdentity.rootTurn);
        expect(identity.replayEligible, isTrue);
        expect(identity.messageId, isNotEmpty);
        expect(identity.turnId, sharedTurnId);
        expect(root.metadata?['steer'], isNull);
      }
      expect(firstRoot.metadata?['message_id'], pending1.messageId);
      expect(secondRoot.metadata?['message_id'], pending2.messageId);
      expect(
        messages.indexOf(cancelledTool),
        lessThan(messages.indexOf(firstRoot)),
      );
      expect(
        messages.indexOf(firstRoot),
        lessThan(messages.indexOf(secondRoot)),
      );

      final delivered1 = runtime.pendingInputs.find(sessionId, 'req-steer-1')!;
      final delivered2 = runtime.pendingInputs.find(sessionId, 'req-steer-2')!;
      expect(delivered1.state, PendingSteerState.delivered);
      expect(delivered1.deliveryMode, 'user_row');
      expect(delivered1.sendNowRequestId, 'cmd-now-1');
      expect(delivered1.turnId, sharedTurnId);
      expect(delivered2.state, PendingSteerState.delivered);
      expect(delivered2.deliveryMode, 'user_row');
      expect(delivered2.turnId, sharedTurnId);

      final workItems = runtime.findAllWorkItems(sessionId);
      final rootItem = workItems.firstWhere(
        (item) => item.requestId == 'req-root',
      );
      expect(rootItem.state, SessionWorkState.cancelled);
      final promotedWork = workItems
          .where(
            (item) =>
                item.requestId == 'req-steer-1' ||
                item.requestId == 'req-steer-2',
          )
          .toList(growable: false);
      expect(promotedWork.map((item) => item.requestId).toList(), [
        'req-steer-1',
      ]);
      expect(
        (promotedWork.single.payload['eventMetadata']
            as Map)['compaction_cancel_promoted'],
        isNull,
        reason: 'a Send now during a tool stamps no compaction marker',
      );
      final queuedOld = workItems.firstWhere(
        (item) => item.requestId == 'req-queued-old',
      );
      expect(queuedOld.sequence, greaterThan(promotedWork.single.sequence));
      expect(
        runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-now-1')
            ?.outcome,
        'promoted',
      );
      expect(
        runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-now-2'),
        isNull,
      );
      expect(
        runtime.pendingInputs.findSendNowReceipt(
          sessionId,
          'cmd-now-1',
        )!.promoted.map((e) => e.requestId).toList(),
        ['req-steer-1', 'req-steer-2'],
      );
      await rootTurn.timeout(const Duration(seconds: 5));
    },
  );

  void seedRecoveryState({
    required String workItemId,
    required SessionWorkState workState,
    required String noticeStatus,
    required String checkpointRequestId,
    DateTime? resumeAt,
  }) {
    runtime.executionState.enqueueWorkItem(
      workItemId: workItemId,
      sessionId: sessionId,
      requestId: checkpointRequestId,
      providerInstanceId: providerId,
      modelId: modelId,
      payload: const {'message': 'Recovered turn'},
      state: workState,
    );
    runtime.upsertNotice(
      sessionId: sessionId,
      requestId: checkpointRequestId,
      runId: 'run-recovered',
      status: noticeStatus,
      reason: 'upstreamRateLimit',
      severity: 'warning',
      title: 'Recovery needed',
      message: 'Recover the previous turn before continuing.',
      providerInstanceId: providerId,
      providerDisplayName: 'Send now provider',
      retryAttempt: 1,
      retryBudget: 3,
      resumeAt: resumeAt?.toUtc().toIso8601String(),
      actions: const ['stop', 'retry'],
    );
    final now = DateTime.utc(2026, 10, 22);
    sessions.saveSuspendedCheckpoint(
      SuspendedCheckpoint(
        checkpointId: 'checkpoint-$checkpointRequestId',
        sessionId: sessionId,
        requestId: checkpointRequestId,
        toolCallId: 'suspended-call-1',
        toolName: 'gate_tool',
        status: 'awaiting_permission',
        toolArguments: const {},
        permissionPayload: const {},
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  test(
    'waiting recovered session clears suspension and drains promoted turns',
    () async {
      final resumeAt = DateTime.now().toUtc().add(const Duration(hours: 1));
      seedRecoveryState(
        workItemId: 'work-waiting',
        workState: SessionWorkState.waiting,
        noticeStatus: 'waiting',
        checkpointRequestId: 'req-recovered',
        resumeAt: resumeAt,
      );
      final recovery = getIt<RuntimeRecoveryService>();
      recovery.restoreActiveNotices();
      expect(recovery.activeNotice(sessionId), isNotNull);

      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-wait-steer',
        runId: 'run-recovered',
        generation: 2,
        text: 'Waiting promoted',
        receivedAt: DateTime.utc(2026, 10, 22, 10),
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-wait-steer',
      )!;
      await orchestrator.handleEvent(
        think('req-wait-queued', message: 'Queued preserved', queue: true),
      );

      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-wait',
          )
          .timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            adapter.lastUserByCall.length >= 2 &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'waiting recovered promoted and queued turns',
      );

      expect(recovery.activeNotice(sessionId), isNull);
      expect(runtime.findNotice(sessionId), isNull);
      expect(
        sessions
            .listSuspendedCheckpoints()
            .where((checkpoint) => checkpoint.sessionId == sessionId),
        isEmpty,
      );
      expect(runtime.findWorkItem('work-waiting')!.state, SessionWorkState.cancelled);
      expect(adapter.lastUserByCall, [
        'Waiting promoted',
        'Queued preserved',
      ]);
      expect(canonical('stopped'), hasLength(1));
      final results = canonical('session.pending_steer_send_now_result');
      expect(results.single['outcome'], 'promoted');
      expect(results.single['promoted'], hasLength(1));
      final promotedRow = responses.firstWhere(
        (response) =>
            response.message.role == MessageRole.user &&
            response.message.content == 'Waiting promoted',
      );
      expect(promotedRow.message.metadata?['request_id'], 'req-wait-steer');
      expect(promotedRow.message.metadata?['input_kind'], 'root_turn');
      final stoppedIndex = responses.indexWhere(
        (response) =>
            response.message.metadata?['canonical_event_type'] == 'stopped',
      );
      final resultIndex = responses.indexWhere(
        (response) =>
            response.message.metadata?['canonical_event_type'] ==
            'session.pending_steer_send_now_result',
      );
      expect(stoppedIndex, greaterThanOrEqualTo(0));
      expect(resultIndex, greaterThan(stoppedIndex));
      final promotedIndex = responses.indexOf(promotedRow);
      expect(promotedIndex, greaterThan(stoppedIndex));
      expect(resultIndex, greaterThan(promotedIndex));
      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-wait-steer',
      )!;
      expect(delivered.state, PendingSteerState.delivered);
      expect(delivered.deliveryMode, 'user_row');
      expect(
        runtime.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.idle,
      );
    },
  );

  test(
    'blocked recovered session clears persisted notice and checkpoints',
    () async {
      seedRecoveryState(
        workItemId: 'work-blocked',
        workState: SessionWorkState.blocked,
        noticeStatus: 'blocked',
        checkpointRequestId: 'req-blocked-recovery',
      );
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-blocked-steer',
        runId: 'run-recovered',
        generation: 2,
        text: 'Blocked promoted',
        receivedAt: DateTime.utc(2026, 10, 22, 10),
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-blocked-steer',
      )!;
      await orchestrator.handleEvent(
        think('req-blocked-queued', message: 'Queued behind blocked', queue: true),
      );

      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-blocked',
          )
          .timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            adapter.lastUserByCall.length >= 2 &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'blocked recovered promoted and queued turns',
      );

      expect(runtime.findNotice(sessionId), isNull);
      expect(
        sessions
            .listSuspendedCheckpoints()
            .where((checkpoint) => checkpoint.sessionId == sessionId),
        isEmpty,
      );
      expect(
        runtime.findWorkItem('work-blocked')!.state,
        SessionWorkState.cancelled,
      );
      expect(adapter.lastUserByCall, [
        'Blocked promoted',
        'Queued behind blocked',
      ]);
      expect(canonical('stopped'), hasLength(1));
      final results = canonical('session.pending_steer_send_now_result');
      expect(results.single['outcome'], 'promoted');
      expect(results.single['promoted'], hasLength(1));
      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-blocked-steer',
      )!;
      expect(delivered.state, PendingSteerState.delivered);
      expect(delivered.deliveryMode, 'user_row');
      expect(
        runtime.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.idle,
      );
    },
  );

  test(
    'cancel racing send-now waits for promotion and never wedges the session',
    () async {
      gateTool.cancellationRelease = Completer<void>();
      final rootTurn = orchestrator.handleEvent(
        think('req-root-cancel-race', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(
        steer('req-cancel-race', message: 'Cancel race steer'),
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-cancel-race',
      )!;

      final sendNow = orchestrator.sendPendingSteerNow(
        sessionId: sessionId,
        messageId: pending.messageId!,
        requestId: 'cmd-cancel-race',
      );
      await gateTool.cancellationStarted.future.timeout(
        const Duration(seconds: 5),
      );
      final cancel = orchestrator.cancelPendingSteer(
        sessionId: sessionId,
        targetRequestId: 'req-cancel-race',
        commandRequestId: 'cmd-cancel-race',
      );
      await Future<void>.delayed(Duration.zero);
      gateTool.cancellationRelease!.complete();
      await Future.wait([sendNow, cancel]).timeout(const Duration(seconds: 8));
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Cancel race steer') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'promoted turn after cancel race',
      );

      final sendNowResults = canonical('session.pending_steer_send_now_result');
      expect(sendNowResults, hasLength(1));
      expect(sendNowResults.single['outcome'], 'promoted');
      final cancelResults = canonical('session.pending_steer_cancel_result');
      expect(
        cancelResults.single['outcome'],
        anyOf('stale_owner', 'not_found'),
      );
      expect(
        responses
            .where(
              (response) =>
                  response.message.role == MessageRole.user &&
                  response.message.content == 'Cancel race steer',
            )
            .length,
        1,
      );
      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-cancel-race',
      )!;
      expect(delivered.state, PendingSteerState.delivered);
      expect(delivered.deliveryMode, 'user_row');
      expect(
        runtime
            .findAllWorkItems(sessionId)
            .where(
              (item) =>
                  item.state == SessionWorkState.running ||
                  item.state == SessionWorkState.waiting ||
                  item.state == SessionWorkState.blocked ||
                  item.state == SessionWorkState.resuming ||
                  item.state == SessionWorkState.queued,
            ),
        isEmpty,
      );
      expect(
        runtime.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.idle,
      );
    },
  );

  test(
    'full stop racing send-now serializes after promotion with no stuck work',
    () async {
      gateTool.cancellationRelease = Completer<void>();
      final rootTurn = orchestrator.handleEvent(
        think('req-root-stop-race', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(
        steer('req-stop-race', message: 'Stop race steer'),
      );
      final pending = runtime.pendingInputs.find(sessionId, 'req-stop-race')!;

      final sendNow = orchestrator.sendPendingSteerNow(
        sessionId: sessionId,
        messageId: pending.messageId!,
        requestId: 'cmd-stop-race',
      );
      await gateTool.cancellationStarted.future.timeout(
        const Duration(seconds: 5),
      );
      final stop = orchestrator.requestStop(sessionId);
      await Future<void>.delayed(Duration.zero);
      gateTool.cancellationRelease!.complete();
      await Future.wait([sendNow, stop]).timeout(const Duration(seconds: 8));
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () => !orchestrator.isSessionBusy(sessionId),
        reason: 'session idle after concurrent full stop',
      );

      final sendNowResults = canonical('session.pending_steer_send_now_result');
      expect(sendNowResults, hasLength(1));
      expect(sendNowResults.single['outcome'], 'promoted');
      expect(canonical('stopped'), isNotEmpty);
      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-stop-race',
      )!;
      expect(delivered.state, PendingSteerState.delivered);
      expect(delivered.deliveryMode, 'user_row');
      expect(
        persistedMessages().where(
          (message) =>
              message.role == MessageRole.user &&
              message.metadata?['request_id'] == 'req-stop-race',
        ),
        hasLength(1),
      );
      expect(
        runtime
            .findAllWorkItems(sessionId)
            .where(
              (item) =>
                  item.state == SessionWorkState.running ||
                  item.state == SessionWorkState.waiting ||
                  item.state == SessionWorkState.blocked ||
                  item.state == SessionWorkState.resuming ||
                  item.state == SessionWorkState.queued,
            ),
        isEmpty,
      );
      expect(
        runtime.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.idle,
      );
    },
  );

  test(
    'promotion rollback finalizes interruption and leaves session sendable',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-rollback', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(
        steer('req-rollback-steer', message: 'Retry promoted'),
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-rollback-steer',
      )!;
      state.db.execute('''
        CREATE TRIGGER fail_send_now_receipt
        BEFORE INSERT ON session_pending_steer_send_now_receipts
        BEGIN
          SELECT RAISE(ABORT, 'receipt failure');
        END;
      ''');

      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-rollback',
          )
          .timeout(const Duration(seconds: 8));
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            canonical('session.pending_steer_send_now_result').isNotEmpty &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'session released after rollback',
      );

      final rollbackResults = canonical('session.pending_steer_send_now_result');
      expect(rollbackResults, hasLength(1));
      expect(rollbackResults.single['outcome'], 'error');
      expect(
        (rollbackResults.single['error'] as Map)['code'],
        'storage_unavailable',
      );
      expect(canonical('stopped'), hasLength(1));
      final cancelledTools = responses
          .where(
            (response) =>
                response.isToolCancelled && response.toolCallId == 'gate-call-1',
          )
          .toList();
      expect(cancelledTools, hasLength(1));
      final toolIndex = responses.indexOf(cancelledTools.single);
      final stoppedIndex = responses.indexWhere(
        (response) =>
            response.message.metadata?['canonical_event_type'] == 'stopped',
      );
      final resultIndex = responses.indexWhere(
        (response) =>
            response.message.metadata?['canonical_event_type'] ==
            'session.pending_steer_send_now_result',
      );
      expect(stoppedIndex, greaterThan(toolIndex));
      expect(resultIndex, greaterThan(stoppedIndex));

      final persistedTool = persistedMessages().firstWhere(
        (message) =>
            message.role == MessageRole.tool &&
            message.toolCallId == 'gate-call-1',
      );
      expect(persistedTool.metadata?['status'], 'cancelled');
      expect(persistedTool.metadata?['reason'], 'user_stop');
      final rootWork = runtime
          .findAllWorkItems(sessionId)
          .firstWhere((item) => item.requestId == 'req-root-rollback');
      expect(rootWork.state, SessionWorkState.cancelled);
      expect(
        runtime.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.idle,
      );
      expect(
        runtime.pendingInputs.find(sessionId, 'req-rollback-steer')!.state,
        PendingSteerState.pending,
      );
      expect(
        runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-rollback'),
        isNull,
      );

      state.db.execute('DROP TRIGGER fail_send_now_receipt');
      await orchestrator.handleEvent(
        think('req-root-after-rollback', message: 'Normal after rollback'),
      );
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Normal after rollback') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'normal send after rollback',
      );

      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-rollback',
          )
          .timeout(const Duration(seconds: 8));
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Retry promoted') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'retry promoted turn after rollback',
      );
      final retryResults = canonical('session.pending_steer_send_now_result');
      expect(retryResults, hasLength(2));
      expect(retryResults.last['outcome'], 'promoted');
      expect(retryResults.last['request_id'], 'cmd-rollback');
      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-rollback-steer',
      )!;
      expect(delivered.state, PendingSteerState.delivered);
      expect(delivered.deliveryMode, 'user_row');
      expect(
        runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-rollback'),
        isNotNull,
      );
      expect(
        persistedMessages().where(
          (message) =>
              message.role == MessageRole.user &&
              message.metadata?['request_id'] == 'req-rollback-steer',
        ),
        hasLength(1),
      );
      expect(adapter.lastUserByCall, containsAllInOrder([
        'Use gate tool',
        'Normal after rollback',
        'Retry promoted',
      ]));
    },
  );

  test(
    'normal steer delivery publishes one canonical root user row after commit',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-normal', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(
        steer('req-normal-steer', message: 'Normal steer text'),
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-normal-steer',
      )!;
      expect(pending.state, PendingSteerState.pending);
      expect(pending.messageId, isNotNull);

      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Normal steer text') &&
            !orchestrator.isSessionBusy(sessionId) &&
            runtime.pendingInputs.find(sessionId, 'req-normal-steer')?.state ==
                PendingSteerState.delivered,
        reason: 'normal steer delivery and answer',
      );

      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-normal-steer',
      )!;
      expect(delivered.deliveryMode, 'user_row');
      expect(delivered.historyRevision, isNotNull);
      expect(delivered.turnId, isNotEmpty);

      final steerRows = responses
          .where(
            (response) =>
                response.message.role == MessageRole.user &&
                response.message.content == 'Normal steer text',
          )
          .toList();
      expect(steerRows, hasLength(1));
      final row = steerRows.single;
      expect(row.isComplete, isTrue);
      expect(row.message.metadata?['request_id'], 'req-normal-steer');
      expect(row.message.metadata?['message_id'], pending.messageId);
      expect(row.message.metadata?['turn_id'], delivered.turnId);
      expect(row.message.metadata?['input_kind'], 'root_turn');
      expect(row.message.metadata?['replay_eligible'], isTrue);
      expect(
        row.message.metadata?['history_revision'],
        delivered.historyRevision,
      );
      expect(row.requestId, 'req-normal-steer');
      expect(row.turnId, delivered.turnId);

      final deliveredChanges = canonical('session.pending_steer_changed')
          .where((change) => change['state'] == 'delivered')
          .toList();
      expect(deliveredChanges, hasLength(1));
      expect(deliveredChanges.single['delivery_mode'], 'user_row');
      expect(deliveredChanges.single['history_revision'], delivered.historyRevision);

      final persistedRoot = persistedMessages().firstWhere(
        (message) =>
            message.role == MessageRole.user &&
            message.metadata?['request_id'] == 'req-normal-steer',
      );
      final identity = MessageHistoryIdentity.read(persistedRoot);
      expect(identity.messageId, pending.messageId);
      expect(identity.inputKind, MessageHistoryIdentity.rootTurn);
      expect(identity.replayEligible, isTrue);
      expect(
        persistedRoot.metadata?['history_revision'],
        delivered.historyRevision,
      );
      expect(adapter.lastUserByCall, [
        'Use gate tool',
        'Normal steer text',
      ]);
    },
  );

  test(
    'attachment steer delivers a root row with claimed attachments and projected history',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-attach', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      final attachment = await stageAttachment(
        admissionId: 'req-attach-steer',
        fileName: 'steer.png',
      );
      await orchestrator.handleEvent(
        think(
          'req-attach-steer',
          message: 'Inspect attached file',
          attachmentIds: [attachment.id],
        ),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-attach-steer') != null,
        reason: 'attachment steer pending persisted',
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-attach-steer',
      )!;
      expect(pending.attachmentIds, [attachment.id]);
      expect(pending.toPayload()['attachments'], [attachment.toPublicJson()]);
      final pendingChange = canonical('session.pending_steer_changed')
          .firstWhere(
            (change) =>
                change['request_id'] == 'req-attach-steer' &&
                change['attachment_ids'] != null,
          );
      expect(pendingChange['attachment_ids'], [attachment.id]);
      expect(pendingChange['attachments'], [attachment.toPublicJson()]);
      expect(
        (pendingChange['attachments'] as List).single as Map,
        isNot(contains('agentLocalReference')),
      );

      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            adapter.lastUserByCall.any(
              (text) => text.startsWith('Inspect attached file'),
            ) &&
            !orchestrator.isSessionBusy(sessionId) &&
            runtime.pendingInputs.find(sessionId, 'req-attach-steer')?.state ==
                PendingSteerState.delivered,
        reason: 'attachment steer delivery and answer',
      );

      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-attach-steer',
      )!;
      expect(delivered.deliveryMode, 'user_row');
      expect(delivered.attachmentIds, [attachment.id]);
      final persistedRoot = persistedMessages().firstWhere(
        (message) =>
            message.role == MessageRole.user &&
            message.metadata?['request_id'] == 'req-attach-steer',
      );
      final identity = MessageHistoryIdentity.read(persistedRoot);
      expect(identity.messageId, pending.messageId);
      expect(identity.inputKind, MessageHistoryIdentity.rootTurn);
      expect(identity.replayEligible, isTrue);
      expect(persistedRoot.attachments.map((a) => a.id), [attachment.id]);
      expect(
        persistedRoot.metadata?['history_revision'],
        delivered.historyRevision,
      );
      final attachmentRow = state.db.select(
        'SELECT status, message_id FROM user_attachments WHERE attachment_id = ?',
        [attachment.id],
      ).single;
      expect(attachmentRow['status'], 'attached');
      expect(attachmentRow['message_id'], identity.messageId);
      expect(
        state.db.select(
          "SELECT attachment_id FROM user_attachments "
          "WHERE session_id = ? AND admission_id = ? AND status = 'staged'",
          [sessionId, 'req-attach-steer'],
        ),
        isEmpty,
      );

      final steerRows = responses
          .where(
            (response) =>
                response.message.role == MessageRole.user &&
                response.message.content == 'Inspect attached file',
          )
          .toList();
      expect(steerRows, hasLength(1));
      final steerRow = steerRows.single;
      expect(steerRow.message.attachments.map((a) => a.id), [attachment.id]);
      expect(steerRow.message.metadata?['input_kind'], 'root_turn');
      expect(steerRow.message.metadata?['replay_eligible'], isTrue);
      expect(steerRow.requestId, 'req-attach-steer');

      final projected =
          (historyPayload()['messages'] as List).cast<Map>().firstWhere(
            (message) =>
                message['sender'] == 'user' &&
                message['request_id'] == 'req-attach-steer',
          );
      expect(projected['input_kind'], 'root_turn');
      expect(projected['replay_eligible'], isTrue);
      final projectedAttachments = (projected['attachments'] as List)
          .cast<Map>();
      expect(projectedAttachments.single['id'], attachment.id);
      expect(projectedAttachments.single['safeName'], 'steer.png');
      expect(projectedAttachments.single.containsKey('agentLocalReference'), isFalse);
    },
  );

  test(
    'late steer delivery commits assistant supersession before the next provider step',
    () async {
      adapter.responseGates['Initial late prompt'] = Completer<void>();
      Map<String, dynamic>? durableAssistantMetadata;
      Object? inMemorySuperseded;
      adapter.onGenerate = (call, history) {
        if (call != 2) return;
        final durableRows = persistedMessages();
        final durableAssistant = durableRows.firstWhere(
          (message) =>
              message.role == MessageRole.assistant &&
              message.content == 'Initial late answer',
        );
        durableAssistantMetadata = durableAssistant.metadata;
        final inMemoryAssistant = history.firstWhere(
          (message) =>
              message.role == MessageRole.assistant &&
              message.content == 'Initial late answer',
        );
        inMemorySuperseded =
            inMemoryAssistant.metadata?['superseded_by_steer'];
      };

      final rootTurn = orchestrator.handleEvent(
        think('req-late-root', message: 'Initial late prompt'),
      );
      await waitFor(
        () =>
            adapter.responseGateEntered['Initial late prompt']?.isCompleted ==
            true,
        reason: 'initial late prompt gated at provider',
      );
      await orchestrator.handleEvent(
        think('req-late-steer', message: 'Late steer request'),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-late-steer') != null,
        reason: 'late steer pending persisted',
      );
      adapter.responseGates['Initial late prompt']!.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Late steer request') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'late steer answered',
      );

      expect(durableAssistantMetadata?['superseded_by_steer'], isTrue);
      expect(inMemorySuperseded, isTrue);
      expect(
        runtime.pendingInputs.find(sessionId, 'req-late-steer')!.state,
        PendingSteerState.delivered,
      );
    },
  );

  test(
    'ordinary steer delivery isolates a bad attachment steer from valid text and attachment steers',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-isolate', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      final badAttachment = await stageAttachment(
        admissionId: 'req-isolate-bad',
        fileName: 'bad-isolate.txt',
        bytes: utf8.encode('bad isolated bytes'),
      );
      final goodAttachment = await stageAttachment(
        admissionId: 'req-isolate-good',
        fileName: 'good-isolate.txt',
        bytes: utf8.encode('good isolated bytes'),
      );
      state.db.execute(
        'UPDATE user_attachments SET admission_id = ? WHERE attachment_id = ?',
        ['req-foreign-admission', badAttachment.id],
      );
      await orchestrator.handleEvent(
        think(
          'req-isolate-bad',
          message: 'Bad isolated file',
          attachmentIds: [badAttachment.id],
        ),
      );
      await orchestrator.handleEvent(
        steer('req-isolate-text', message: 'Valid isolated text'),
      );
      await orchestrator.handleEvent(
        think(
          'req-isolate-good',
          message: 'Valid isolated file',
          attachmentIds: [goodAttachment.id],
        ),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-isolate-bad') != null &&
            runtime.pendingInputs.find(sessionId, 'req-isolate-text') != null &&
            runtime.pendingInputs.find(sessionId, 'req-isolate-good') != null,
        reason: 'isolated pending steers persisted',
      );

      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Valid isolated file') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'valid steers delivered after bad attachment refusal',
      );

      expect(
        runtime.pendingInputs.find(sessionId, 'req-isolate-bad')!.state,
        PendingSteerState.pending,
      );
      expect(
        runtime.pendingInputs.find(sessionId, 'req-isolate-text')!.state,
        PendingSteerState.delivered,
      );
      expect(
        runtime.pendingInputs.find(sessionId, 'req-isolate-good')!.state,
        PendingSteerState.delivered,
      );
      expect(
        runtime.pendingInputs.find(sessionId, 'req-isolate-good')!.attachmentIds,
        [goodAttachment.id],
      );
      final persisted = persistedMessages();
      expect(
        persisted.where(
          (message) => message.metadata?['request_id'] == 'req-isolate-bad',
        ),
        isEmpty,
      );
      final deliveredRows = persisted
          .where(
            (message) =>
                message.metadata?['request_id'] == 'req-isolate-text' ||
                message.metadata?['request_id'] == 'req-isolate-good',
          )
          .toList(growable: false);
      expect(deliveredRows.map((message) => message.content).toList(), [
        'Valid isolated text',
        'Valid isolated file',
      ]);
      expect(
        deliveredRows.last.attachments.map((attachment) => attachment.id),
        [goodAttachment.id],
      );
      expect(
        state.db.select(
          'SELECT status FROM user_attachments WHERE attachment_id = ?',
          [badAttachment.id],
        ).single['status'],
        'staged',
      );
      expect(
        state.db.select(
          'SELECT status FROM user_attachments WHERE attachment_id = ?',
          [goodAttachment.id],
        ).single['status'],
        'attached',
      );
      final providerUsers = adapter.providerRequests.last
          .where((message) => message.role == MessageRole.user)
          .map((message) => message.content)
          .toList(growable: false);
      expect(providerUsers, isNot(contains('Bad isolated file')));
      expect(providerUsers, contains('Valid isolated text'));
      expect(providerUsers, contains('Valid isolated file'));
    },
  );

  test(
    'queued file promoted through text-only Steer action serializes once on the provider wire',
    () async {
      final outgoingRequests = <Map<String, dynamic>>[];
      final queuedBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC',
      );
      installRealWireAdapter(
        outgoingRequests,
        finalAnswer: 'Queued file answered',
      );

      final rootTurn = orchestrator.handleEvent(
        think('req-root-queued-file', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      final queuedFile = await stageAttachment(
        admissionId: 'req-queued-file',
        fileName: 'queued-file.png',
        bytes: queuedBytes,
      );
      await orchestrator.handleEvent(
        think(
          'req-queued-file',
          message: 'Queued file prompt',
          queue: true,
          attachmentIds: [queuedFile.id],
        ),
      );
      await waitFor(
        () => runtime.workItems.findByRequestId(
              sessionId,
              'req-queued-file',
            ) !=
            null,
        reason: 'queued file work item persisted',
      );
      expect(outgoingRequests, hasLength(1));
      expect(_wireImageParts(outgoingRequests.single), isEmpty);

      await orchestrator.handleEvent(
        GatewayEvent(
          sessionId: sessionId,
          platformId: 'cli_client',
          type: 'steer',
          message: Message(role: MessageRole.user, content: 'Queued file prompt'),
          runId: 'cmd-promote-queued-file',
          turnRequest: AgentTurnRequest(
            sessionId: sessionId,
            message: 'Queued file prompt',
            providerInstanceId: providerId,
            model: modelId,
            requestId: 'req-queued-file',
          ),
          metadata: const {
            'command': 'steer',
            'payload': {
              'session_id': 's-send-now',
              'request_id': 'req-queued-file',
              'message': 'Queued file prompt',
              'command_request_id': 'cmd-promote-queued-file',
            },
          },
        ),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-queued-file') != null &&
            canonical('session.queued_message_steer_result').any(
              (payload) => payload['outcome'] == 'promoted',
            ),
        reason: 'queued file promoted to pending steer',
      );
      final queuedPending = runtime.pendingInputs.find(
        sessionId,
        'req-queued-file',
      )!;
      expect(queuedPending.attachmentIds, [queuedFile.id]);
      expect(outgoingRequests, hasLength(1));

      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            outgoingRequests.length >= 2 &&
            runtime.pendingInputs.find(
                  sessionId,
                  'req-queued-file',
                )?.state ==
                PendingSteerState.delivered &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'queued file steer delivered and answered',
      );

      expect(outgoingRequests, hasLength(2));
      final initialWire = outgoingRequests[0];
      expect(_wireImageParts(initialWire), isEmpty);
      expect(
        jsonEncode(initialWire),
        isNot(contains(base64Encode(queuedBytes))),
      );
      final deliveredWire = outgoingRequests[1];
      expect(
        outgoingRequests.where((body) => _wireImageParts(body).isNotEmpty).length,
        1,
      );
      final deliveredRows = [
        for (final message in _wireMessages(deliveredWire))
          if (message['role'] == 'user' &&
              _wireContentParts(message).any(
                (part) => part['type'] == 'image_url',
              ))
            message,
      ];
      expect(deliveredRows, hasLength(1));
      final deliveredParts = _wireContentParts(deliveredRows.single);
      expect(
        deliveredParts
            .where((part) => part['type'] == 'text')
            .map((part) => part['text'] as String)
            .join('\n'),
        contains('Queued file prompt'),
      );
      final deliveredImages = deliveredParts
          .where((part) => part['type'] == 'image_url')
          .toList(growable: false);
      expect(deliveredImages, hasLength(1));
      expect(_decodeWireImagePart(deliveredImages.single), equals(queuedBytes));
      final allDeliveredImages = _wireImageParts(deliveredWire);
      expect(allDeliveredImages, hasLength(1));
      expect(
        _decodeWireImagePart(allDeliveredImages.single),
        equals(queuedBytes),
      );
      final persistedFinalAnswers = persistedMessages()
          .where(
            (message) =>
                message.role == MessageRole.assistant &&
                message.content == 'Queued file answered',
          )
          .toList(growable: false);
      expect(persistedFinalAnswers, hasLength(1));
    },
  );

  test(
    'marked queued request promoted to steer keeps its own marker on send now',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-marked-queue', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));

      await orchestrator.handleEvent(
        GatewayEvent(
          sessionId: sessionId,
          platformId: 'cli_client',
          type: 'think',
          message: Message(
            role: MessageRole.user,
            content: 'Marked queued prompt',
          ),
          runId: 'req-marked-queued',
          turnRequest: AgentTurnRequest(
            sessionId: sessionId,
            message: 'Marked queued prompt',
            providerInstanceId: providerId,
            model: modelId,
            requestId: 'req-marked-queued',
            deliveryIntent: MessageDeliveryIntent.queue,
            metadata: {runCommandTurnMetadataKey: true},
          ),
          metadata: {
            'command': 'think',
            'payload': {
              'session_id': sessionId,
              'request_id': 'req-marked-queued',
              'message': 'Marked queued prompt',
              'delivery_intent': 'queue',
              'session_metadata': {runCommandTurnMetadataKey: true},
            },
          },
        ),
      );
      await waitFor(
        () => runtime.workItems.findByRequestId(
              sessionId,
              'req-marked-queued',
            ) !=
            null,
        reason: 'marked queued work item persisted',
      );

      await orchestrator.handleEvent(
        GatewayEvent(
          sessionId: sessionId,
          platformId: 'cli_client',
          type: 'steer',
          message: Message(
            role: MessageRole.user,
            content: 'Marked queued prompt',
          ),
          runId: 'cmd-promote-marked',
          turnRequest: AgentTurnRequest(
            sessionId: sessionId,
            message: 'Marked queued prompt',
            providerInstanceId: providerId,
            model: modelId,
            requestId: 'req-marked-queued',
          ),
          metadata: const {
            'command': 'steer',
            'payload': {
              'session_id': 's-send-now',
              'request_id': 'req-marked-queued',
              'message': 'Marked queued prompt',
              'command_request_id': 'cmd-promote-marked',
            },
          },
        ),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-marked-queued') != null &&
            canonical('session.queued_message_steer_result').any(
              (payload) => payload['outcome'] == 'promoted',
            ),
        reason: 'marked queued request promoted to steer',
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-marked-queued',
      )!;
      expect(pending.runCommandTurn, isTrue);

      final restarted = PersistedRuntimeStateRepository.fromState(
        state,
        attachmentStore: attachmentStore,
      );
      expect(
        restarted.pendingInputs
            .find(sessionId, 'req-marked-queued')!
            .runCommandTurn,
        isTrue,
        reason: 'pending steer keeps its own marker across restart',
      );

      final sendNow = orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-send-marked',
          )
          .timeout(const Duration(seconds: 8));
      await waitFor(
        () =>
            adapter.userMessagesByCall.isNotEmpty &&
            adapter.userMessagesByCall.last.contains('Marked queued prompt') &&
            !orchestrator.isSessionBusy(sessionId) &&
            runtime.findActiveWorkItem(sessionId) == null,
        reason: 'marked promoted turn completed',
      );
      await sendNow;
      await rootTurn.timeout(const Duration(seconds: 5));

      final freshTools = adapter.toolsByCall.last!;
      final freshAsk = freshTools.singleWhere(
        (schema) => schema.name == 'system_ask_user',
      );
      final freshProperties =
          freshAsk.parameters['properties'] as Map<String, dynamic>;
      expect(freshProperties.keys, isNot(contains('background')));
      expect(freshProperties.keys, isNot(contains('background_after_ms')));
      expect(freshProperties.keys, contains('timeout_ms'));
      expect(
        freshTools.map((schema) => schema.name),
        isNot(contains('background_task')),
      );

      await orchestrator.handleEvent(
        think('req-unmarked-app', message: 'Unmarked app turn'),
      );
      await waitFor(
        () =>
            adapter.lastUserByCall.last == 'Unmarked app turn' &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'unmarked app turn completed',
      );
      final appTools = adapter.toolsByCall.last!;
      final appAsk = appTools.singleWhere(
        (schema) => schema.name == 'system_ask_user',
      );
      final appProperties =
          appAsk.parameters['properties'] as Map<String, dynamic>;
      expect(appProperties.keys, contains('background'));
      expect(appProperties.keys, contains('background_after_ms'));
      expect(appProperties.keys, contains('timeout_ms'));
      expect(appTools.map((schema) => schema.name), contains('background_task'));
    },
  );

  test(
    'send-now two-root file batch serializes file parts once each in one provider wire request',
    () async {
      final outgoingRequests = <Map<String, dynamic>>[];
      final firstBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNg+M8AAAICAQB7CYF4AAAAAElFTkSuQmCC',
      );
      final secondBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC',
      );
      installRealWireAdapter(
        outgoingRequests,
        finalAnswer: 'File batch answered',
      );

      final rootTurn = orchestrator.handleEvent(
        think('req-root-file-batch', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      final firstFile = await stageAttachment(
        admissionId: 'req-file-batch-1',
        fileName: 'batch-first.png',
        bytes: firstBytes,
      );
      final secondFile = await stageAttachment(
        admissionId: 'req-file-batch-2',
        fileName: 'batch-second.png',
        bytes: secondBytes,
      );
      await orchestrator.handleEvent(
        think(
          'req-file-batch-1',
          message: 'Batch file first',
          attachmentIds: [firstFile.id],
        ),
      );
      await orchestrator.handleEvent(
        think(
          'req-file-batch-2',
          message: '',
          attachmentIds: [secondFile.id],
        ),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-file-batch-1') != null &&
            runtime.pendingInputs.find(sessionId, 'req-file-batch-2') != null,
        reason: 'file batch pending rows persisted',
      );
      expect(outgoingRequests, hasLength(1));
      expect(_wireImageParts(outgoingRequests.single), isEmpty);

      final target = runtime.pendingInputs.find(
        sessionId,
        'req-file-batch-2',
      )!;
      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: target.messageId!,
            requestId: 'cmd-file-batch',
          )
          .timeout(const Duration(seconds: 8));
      await waitFor(
        () =>
            outgoingRequests.length >= 2 &&
            !orchestrator.isSessionBusy(sessionId) &&
            runtime.pendingInputs.find(
                  sessionId,
                  'req-file-batch-2',
                )?.state ==
                PendingSteerState.delivered,
        reason: 'file batch delivered and answered',
      );
      await rootTurn.timeout(const Duration(seconds: 5));

      expect(outgoingRequests, hasLength(2));
      final initialWire = outgoingRequests[0];
      expect(_wireImageParts(initialWire), isEmpty);
      expect(
        jsonEncode(initialWire),
        isNot(contains(base64Encode(firstBytes))),
      );
      expect(
        jsonEncode(initialWire),
        isNot(contains(base64Encode(secondBytes))),
      );
      final batchWire = outgoingRequests[1];
      expect(
        outgoingRequests.where((body) => _wireImageParts(body).isNotEmpty).length,
        1,
      );
      final fileRows = [
        for (final message in _wireMessages(batchWire))
          if (message['role'] == 'user' &&
              _wireContentParts(message).any(
                (part) => part['type'] == 'image_url',
              ))
            message,
      ];
      expect(fileRows, hasLength(2));
      final firstParts = _wireContentParts(fileRows[0]);
      expect(
        firstParts
            .where((part) => part['type'] == 'text')
            .map((part) => part['text'] as String)
            .join('\n'),
        contains('Batch file first'),
      );
      final firstRowImages = firstParts
          .where((part) => part['type'] == 'image_url')
          .toList(growable: false);
      expect(firstRowImages, hasLength(1));
      expect(_decodeWireImagePart(firstRowImages.single), equals(firstBytes));
      final secondParts = _wireContentParts(fileRows[1]);
      final secondText = secondParts.singleWhere(
        (part) => part['type'] == 'text',
      );
      final secondPath = attachmentStore.resolveAttachmentPath(secondFile)!;
      expect(
        (secondText['text'] as String).split('\n').first,
        '[batch-second.png](${Uri.file(secondPath)})',
      );
      final secondRowImages = secondParts
          .where((part) => part['type'] == 'image_url')
          .toList(growable: false);
      expect(secondRowImages, hasLength(1));
      expect(_decodeWireImagePart(secondRowImages.single), equals(secondBytes));
      final allImages = _wireImageParts(batchWire);
      expect(allImages, hasLength(2));
      expect(
        allImages.map(_decodeWireImagePart).toList(growable: false),
        [firstBytes, secondBytes],
      );
      final finalAnswers = persistedMessages()
          .where(
            (message) =>
                message.role == MessageRole.assistant &&
                message.content == 'File batch answered',
          )
          .toList(growable: false);
      expect(finalAnswers, hasLength(1));
      final results = canonical('session.pending_steer_send_now_result');
      expect(results.single['outcome'], 'promoted');
      final promotedEntries = (results.single['promoted'] as List)
          .cast<Map>()
          .map((entry) => Map<String, dynamic>.from(entry))
          .toList(growable: false);
      expect(promotedEntries.map((entry) => entry['request_id']).toList(), [
        'req-file-batch-1',
        'req-file-batch-2',
      ]);
    },
  );

  test(
    'same-request retries with reordered or short attachment ids are rejected and durable ids buffer',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-retry-conflict', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      final first = await stageAttachment(
        admissionId: 'req-retry-conflict',
        fileName: 'retry-a.txt',
        bytes: utf8.encode('retry file a'),
      );
      final second = await stageAttachment(
        admissionId: 'req-retry-conflict',
        fileName: 'retry-b.txt',
        bytes: utf8.encode('retry file b'),
      );
      await orchestrator.handleEvent(
        think(
          'req-retry-conflict',
          message: 'Retry conflict steer',
          attachmentIds: [first.id, second.id],
        ),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-retry-conflict') != null,
        reason: 'retry conflict pending persisted',
      );
      final runner = lastRunner!;
      runner.removeBufferedPendingSteers(['req-retry-conflict']);
      expect(
        runner.history.where(
          (message) =>
              message.metadata?['request_id'] == 'req-retry-conflict',
        ),
        isEmpty,
      );

      await orchestrator.handleEvent(
        think(
          'req-retry-conflict',
          message: 'Retry conflict steer',
          attachmentIds: [second.id, first.id],
        ),
      );
      await waitFor(
        () => canonical(
          'error',
        ).where((payload) => payload['request_id'] == 'req-retry-conflict')
            .isNotEmpty,
        reason: 'reordered retry rejected',
      );
      await orchestrator.handleEvent(
        think(
          'req-retry-conflict',
          message: 'Retry conflict steer',
          attachmentIds: [first.id],
        ),
      );
      await waitFor(
        () => canonical(
          'error',
        ).where((payload) => payload['request_id'] == 'req-retry-conflict')
            .length >=
            2,
        reason: 'short retry rejected',
      );
      final conflictErrors = canonical(
        'error',
      ).where((payload) => payload['request_id'] == 'req-retry-conflict');
      expect(
        conflictErrors.map((payload) => payload['code']).toList(),
        ['request_conflict', 'request_conflict'],
      );
      expect(
        runner.history.where(
          (message) =>
              message.metadata?['request_id'] == 'req-retry-conflict',
        ),
        isEmpty,
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-retry-conflict',
      )!;
      expect(pending.state, PendingSteerState.pending);
      expect(pending.attachmentIds, [first.id, second.id]);

      await orchestrator.handleEvent(
        think(
          'req-retry-conflict',
          message: 'Retry conflict steer',
          attachmentIds: [first.id, second.id],
        ),
      );
      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            runtime.pendingInputs.find(
              sessionId,
              'req-retry-conflict',
            )?.state ==
                PendingSteerState.delivered &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'durable attachment ids delivered despite conflicting retries',
      );

      final deliveredRoot = persistedMessages().firstWhere(
        (message) => message.metadata?['request_id'] == 'req-retry-conflict',
      );
      expect(
        deliveredRoot.attachments.map((attachment) => attachment.id).toList(),
        [first.id, second.id],
      );
      for (final id in [first.id, second.id]) {
        final row = state.db.select(
          'SELECT status, message_id FROM user_attachments WHERE attachment_id = ?',
          [id],
        ).single;
        expect(row['status'], 'attached');
        expect(row['message_id'], isNotNull);
      }
      final providerUser = adapter.providerRequests.last.firstWhere(
        (message) =>
            message.role == MessageRole.user &&
            message.metadata?['request_id'] == 'req-retry-conflict',
      );
      expect(
        providerUser.attachments.map((attachment) => attachment.id).toList(),
        [first.id, second.id],
      );
    },
  );

  test(
    'delivery commit rejects a buffered attachment list that differs from the durable admission',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-durable-mismatch', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      final first = await stageAttachment(
        admissionId: 'req-durable-mismatch',
        fileName: 'durable-a.txt',
        bytes: utf8.encode('durable file a'),
      );
      final second = await stageAttachment(
        admissionId: 'req-durable-mismatch',
        fileName: 'durable-b.txt',
        bytes: utf8.encode('durable file b'),
      );
      await orchestrator.handleEvent(
        think(
          'req-durable-mismatch',
          message: 'Durable mismatch steer',
          attachmentIds: [first.id, second.id],
        ),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-durable-mismatch') != null,
        reason: 'durable mismatch pending persisted',
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-durable-mismatch',
      )!;
      final runner = lastRunner!;
      runner.removeBufferedPendingSteers(['req-durable-mismatch']);
      runner.steerEvent(
        'Durable mismatch steer',
        requestId: 'req-durable-mismatch',
        receivedAt: DateTime.now().toUtc(),
        messageId: pending.messageId,
        turnId: pending.turnId,
        attachmentIds: [first.id],
      );

      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () => !orchestrator.isSessionBusy(sessionId) && adapter.calls >= 2,
        reason: 'turn answered after durable mismatch refusal',
      );

      expect(
        runtime.pendingInputs.find(sessionId, 'req-durable-mismatch')!.state,
        PendingSteerState.pending,
      );
      expect(
        persistedMessages().where(
          (message) =>
              message.metadata?['request_id'] == 'req-durable-mismatch',
        ),
        isEmpty,
      );
      for (final id in [first.id, second.id]) {
        final row = state.db.select(
          'SELECT status, message_id FROM user_attachments WHERE attachment_id = ?',
          [id],
        ).single;
        expect(row['status'], 'staged');
        expect(row['message_id'], isNull);
      }
    },
  );

  test(
    'attachment steer claim mismatch keeps the steer pending while the turn answers',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-attach-mismatch', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      final attachment = await stageAttachment(
        admissionId: 'req-attach-mismatch',
        fileName: 'mismatch.png',
      );
      await orchestrator.handleEvent(
        think(
          'req-attach-mismatch',
          message: 'Mismatched attached file',
          attachmentIds: [attachment.id],
        ),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-attach-mismatch') != null,
        reason: 'attachment steer pending persisted',
      );
      state.db.execute(
        'UPDATE user_attachments SET admission_id = ? WHERE attachment_id = ?',
        ['req-foreign-admission', attachment.id],
      );

      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () => !orchestrator.isSessionBusy(sessionId) && adapter.calls >= 2,
        reason: 'active turn answered after steer claim refusal',
      );

      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-attach-mismatch',
      )!;
      expect(pending.state, PendingSteerState.pending);
      expect(pending.messageId, isNotNull);
      expect(
        persistedMessages().where(
          (message) => message.metadata?['request_id'] == 'req-attach-mismatch',
        ),
        isEmpty,
      );
      final attachmentRow = state.db.select(
        'SELECT status, message_id FROM user_attachments WHERE attachment_id = ?',
        [attachment.id],
      ).single;
      expect(attachmentRow['status'], 'staged');
      expect(attachmentRow['message_id'], isNull);
      expect(
        responses.any(
          (response) =>
              response.message.role == MessageRole.assistant &&
              response.message.content == 'ok',
        ),
        isTrue,
      );
    },
  );

  test(
    'send-now promotes an attachment pending steer with claimed root row',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-send-now-attach', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      final attachment = await stageAttachment(
        admissionId: 'req-send-now-attach',
        fileName: 'send-now.png',
      );
      await orchestrator.handleEvent(
        think(
          'req-send-now-attach',
          message: 'Send attachment now',
          attachmentIds: [attachment.id],
        ),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-send-now-attach') != null,
        reason: 'send-now attachment pending persisted',
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-send-now-attach',
      )!;
      expect(pending.attachmentIds, [attachment.id]);

      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-send-now-attach',
          )
          .timeout(const Duration(seconds: 8));
      await waitFor(
        () =>
            adapter.lastUserByCall.any(
              (text) => text.startsWith('Send attachment now'),
            ) &&
            !orchestrator.isSessionBusy(sessionId) &&
            runtime.pendingInputs.find(sessionId, 'req-send-now-attach')?.state ==
                PendingSteerState.delivered,
        reason: 'attachment send-now promoted and answered',
      );
      await rootTurn.timeout(const Duration(seconds: 5));

      final results = canonical('session.pending_steer_send_now_result');
      expect(results.single['outcome'], 'promoted');
      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-send-now-attach',
      )!;
      expect(delivered.deliveryMode, 'user_row');
      final persistedRoot = persistedMessages().firstWhere(
        (message) =>
            message.role == MessageRole.user &&
            message.metadata?['request_id'] == 'req-send-now-attach',
      );
      final identity = MessageHistoryIdentity.read(persistedRoot);
      expect(identity.inputKind, MessageHistoryIdentity.rootTurn);
      expect(identity.replayEligible, isTrue);
      expect(persistedRoot.attachments.map((a) => a.id), [attachment.id]);
      final attachmentRow = state.db.select(
        'SELECT status, message_id FROM user_attachments WHERE attachment_id = ?',
        [attachment.id],
      ).single;
      expect(attachmentRow['status'], 'attached');
      expect(attachmentRow['message_id'], identity.messageId);
      expect(
        state.db.select(
          "SELECT attachment_id FROM user_attachments "
          "WHERE session_id = ? AND admission_id = ? AND status = 'staged'",
          [sessionId, 'req-send-now-attach'],
        ),
        isEmpty,
      );
      final anchor = runtime.findAllWorkItems(sessionId).firstWhere(
        (item) => item.requestId == 'req-send-now-attach',
      );
      final metadata = Map<String, dynamic>.from(
        anchor.payload['eventMetadata'] as Map,
      );
      expect((metadata['payload'] as Map)['attachment_ids'], [attachment.id]);
      final projected =
          (historyPayload()['messages'] as List).cast<Map>().firstWhere(
            (message) =>
                message['sender'] == 'user' &&
                message['request_id'] == 'req-send-now-attach',
          );
      expect(
        ((projected['attachments'] as List).cast<Map>()).single['id'],
        attachment.id,
      );
    },
  );

  test(
    'exact same request_id retry reuses the receipt without another interruption',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-retry-same', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(
        steer('req-retry-same', message: 'Retry same steer'),
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-retry-same',
      )!;

      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-retry-same',
          )
          .timeout(const Duration(seconds: 8));
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Retry same steer') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'initial promoted turn before exact retry',
      );
      final callsBeforeRetry = adapter.calls;
      final responsesBeforeRetry = responses.length;
      final persistedBeforeRetry = persistedMessages().length;
      final workItemsBeforeRetry = runtime.findAllWorkItems(sessionId).length;

      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-retry-same',
          )
          .timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            canonical('session.pending_steer_send_now_result').length == 2,
        reason: 'stored exact receipt retry result',
      );

      final results = canonical('session.pending_steer_send_now_result');
      expect(results, hasLength(2));
      expect(results.first['outcome'], 'promoted');
      expect(results.last['outcome'], 'promoted');
      expect(
        results.last['promoted'],
        results.first['promoted'],
      );
      expect(responses.sublist(responsesBeforeRetry).where(
        (response) =>
            response.message.metadata?['canonical_event_type'] == 'stopped',
      ), isEmpty);
      expect(
        responses.sublist(responsesBeforeRetry).where(
          (response) =>
              response.message.role == MessageRole.user &&
              response.message.content == 'Retry same steer',
        ),
        isEmpty,
      );
      expect(adapter.calls, callsBeforeRetry);
      expect(adapter.lastUserByCall.where((text) => text == 'Retry same steer'), hasLength(1));
      expect(persistedMessages(), hasLength(persistedBeforeRetry));
      expect(runtime.findAllWorkItems(sessionId), hasLength(workItemsBeforeRetry));
      expect(canonical('stopped'), hasLength(1));
      expect(runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-retry-same'), isNotNull);
    },
  );

  test(
    'same request_id for another pending target conflicts at orchestration layer',
    () async {
      final now = DateTime.utc(2026, 10, 22, 10);
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-conflict-first',
        runId: 'run-gone',
        generation: 1,
        text: 'Conflict first',
        receivedAt: now,
      );
      final first = runtime.pendingInputs.find(
        sessionId,
        'req-conflict-first',
      )!;
      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: first.messageId!,
            requestId: 'cmd-conflict',
          )
          .timeout(const Duration(seconds: 8));
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Conflict first') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'initial conflict promotion',
      );

      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-conflict-second',
        runId: 'run-gone',
        generation: 1,
        text: 'Conflict second',
        receivedAt: now.add(const Duration(minutes: 1)),
      );
      final second = runtime.pendingInputs.find(
        sessionId,
        'req-conflict-second',
      )!;
      final responsesBefore = responses.length;
      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: second.messageId!,
            requestId: 'cmd-conflict',
          )
          .timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            canonical('session.pending_steer_send_now_result').length == 2,
        reason: 'conflict result event',
      );

      final results = canonical('session.pending_steer_send_now_result');
      expect(results, hasLength(2));
      expect(results.last['outcome'], 'error');
      expect(results.last['target_message_id'], second.messageId);
      expect(
        (results.last['error'] as Map)['code'],
        'request_conflict',
      );
      final added = responses.sublist(responsesBefore);
      expect(added, hasLength(1));
      expect(
        added.single.message.metadata?['canonical_event_type'],
        'session.pending_steer_send_now_result',
      );
      expect(canonical('stopped'), isEmpty);
      expect(
        runtime.pendingInputs.find(sessionId, 'req-conflict-second')!.state,
        PendingSteerState.pending,
      );
      expect(
        persistedMessages().where(
          (message) =>
              message.role == MessageRole.user &&
              message.metadata?['request_id'] == 'req-conflict-second',
        ),
        isEmpty,
      );
      expect(adapter.lastUserByCall, isNot(contains('Conflict second')));
    },
  );

  test('idle session promotes pending steers without a stopped event', () async {
    final now = DateTime.utc(2026, 7, 15, 10);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-idle-steer',
      runId: 'run-gone',
      generation: 1,
      text: 'Promoted while idle',
      receivedAt: now,
    );
    final pending = runtime.pendingInputs.find(sessionId, 'req-idle-steer')!;

    await orchestrator
        .sendPendingSteerNow(
          sessionId: sessionId,
          messageId: pending.messageId!,
          requestId: 'cmd-idle',
        )
        .timeout(const Duration(seconds: 5));
    await waitFor(
      () => adapter.lastUserByCall.contains('Promoted while idle'),
      reason: 'promoted turn to run',
    );

    expect(canonical('stopped'), isEmpty);
    final results = canonical('session.pending_steer_send_now_result');
    expect(results.single['outcome'], 'promoted');
    expect(results.single.containsKey('interrupted_turn_id'), isFalse);
    expect(results.single['stopped_tool_call_ids'], isEmpty);
  });

  test('not_found and no-op intents emit only the result event', () async {
    final now = DateTime.utc(2026, 7, 15, 10);
    runtime.pendingInputs.insertPending(
      sessionId: sessionId,
      requestId: 'req-cancelled',
      runId: 'run-gone',
      generation: 1,
      text: 'Cancelled earlier',
      receivedAt: now,
    );
    runtime.pendingInputs.cancel(
      sessionId: sessionId,
      requestId: 'req-cancelled',
      runId: 'run-gone',
      generation: 1,
    );
    final cancelled = runtime.pendingInputs.find(sessionId, 'req-cancelled')!;

    final before = responses.length;
    await orchestrator.sendPendingSteerNow(
      sessionId: sessionId,
      messageId: 'missing-message-id',
      requestId: 'cmd-not-found',
    );
    await orchestrator.sendPendingSteerNow(
      sessionId: sessionId,
      messageId: cancelled.messageId!,
      requestId: 'cmd-cancelled',
    );

    final newResponses = responses.sublist(before);
    expect(newResponses, hasLength(2));
    for (final response in newResponses) {
      expect(
        response.message.metadata?['canonical_event_type'],
        'session.pending_steer_send_now_result',
      );
    }
    final results = newResponses
        .map(
          (r) => Map<String, dynamic>.from(
            r.message.metadata!['canonical_payload'] as Map,
          ),
        )
        .toList();
    expect(results[0]['outcome'], 'not_found');
    expect(results[0]['error']['code'], 'pending_steer_not_found');
    expect(results[1]['outcome'], 'already_cancelled');
    expect(persistedMessages(), isEmpty);
    expect(adapter.calls, 0);
  });

  test(
    'stop after promotion interrupts the promoted batch and next turn includes both roots',
    () async {
      adapter.responseGates['Stop second promoted'] = Completer<void>();
      final rootTurn = orchestrator.handleEvent(
        think('req-root-b3-stop', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(
        steer('req-b3-stop-1', message: 'Stop first promoted'),
      );
      await orchestrator.handleEvent(
        steer('req-b3-stop-2', message: 'Stop second promoted'),
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-b3-stop-1',
      )!;

      final sendNow = orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-b3-stop',
          )
          .timeout(const Duration(seconds: 8));
      await waitFor(
        () =>
            adapter.responseGateEntered['Stop second promoted']?.isCompleted ==
            true,
        reason: 'promoted batch turn active',
      );

      final stop = orchestrator.requestStop(sessionId);
      await Future<void>.delayed(Duration.zero);
      adapter.releaseResponseGates();
      await Future.wait([sendNow, stop]).timeout(const Duration(seconds: 8));
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            !orchestrator.isSessionBusy(sessionId) &&
            runtime.findActiveWorkItem(sessionId) == null,
        reason: 'session idle after stop following promotion',
      );

      final promotedRoots = persistedMessages()
          .where(
            (message) =>
                message.role == MessageRole.user &&
                (message.metadata?['request_id'] == 'req-b3-stop-1' ||
                    message.metadata?['request_id'] == 'req-b3-stop-2'),
          )
          .toList(growable: false);
      expect(promotedRoots, hasLength(2));
      for (final root in promotedRoots) {
        expect(root.metadata?['root_precommitted'], isNot(true));
      }
      expect(
        runtime
            .findAllWorkItems(sessionId)
            .where(
              (item) =>
                  item.state != SessionWorkState.completed &&
                  item.state != SessionWorkState.cancelled,
            ),
        isEmpty,
      );

      await orchestrator.handleEvent(
        think('req-normal-after-stop', message: 'Normal after stop race'),
      );
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Normal after stop race') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'normal turn after stop',
      );
      expect(adapter.lastUserByCall.last, 'Normal after stop race');
      expect(adapter.userMessagesByCall.last, [
        'Use gate tool',
        'Stop first promoted',
        'Stop second promoted',
        'Normal after stop race',
      ]);
      expect(
        responses.any(
          (response) =>
              response.message.role == MessageRole.assistant &&
              response.message.content == 'Normal after stop race answered',
        ),
        isTrue,
      );
    },
  );

  test(
    'deleting the queued promoted batch clears both flags and next turn includes both roots',
    () async {
      final receivedAt = DateTime.utc(2026, 10, 22, 10);
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-b3-delete-1',
        runId: 'run-gone',
        generation: 1,
        text: 'Delete first promoted',
        receivedAt: receivedAt,
      );
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-b3-delete-2',
        runId: 'run-gone',
        generation: 1,
        text: 'Delete second promoted',
        receivedAt: receivedAt.add(const Duration(minutes: 1)),
      );
      final target = runtime.pendingInputs.find(
        sessionId,
        'req-b3-delete-1',
      )!;
      final dbCoordinator = PendingSteerSendNowCoordinator(
        state: state,
        pendingInputs: runtime.pendingInputs,
        workItems: runtime.workItems,
        executionState: runtime.executionState,
      );
      final commit = dbCoordinator.promote(
        sessionId: sessionId,
        messageId: target.messageId!,
        commandRequestId: 'cmd-b3-delete',
        activeWorkItemIds: const [],
      );
      expect(commit.result.outcome, PendingSteerSendNowOutcome.promoted);
      final batchWork = runtime
          .findAllWorkItems(sessionId)
          .where((item) => item.state == SessionWorkState.queued)
          .toList(growable: false);
      expect(batchWork.map((item) => item.requestId).toList(), [
        'req-b3-delete-1',
      ]);

      orchestrator.deleteQueuedMessage(
        sessionId: sessionId,
        targetRequestId: 'req-b3-delete-1',
        commandRequestId: 'cmd-b3-delete-queued',
      );
      await waitFor(
        () => canonical('session.queued_message_delete_result').any(
          (result) => result['outcome'] == 'deleted',
        ),
        reason: 'queued promoted batch delete result',
      );
      final deletedRoots = persistedMessages()
          .where(
            (message) =>
                message.role == MessageRole.user &&
                (message.metadata?['request_id'] == 'req-b3-delete-1' ||
                    message.metadata?['request_id'] == 'req-b3-delete-2'),
          )
          .toList(growable: false);
      expect(deletedRoots, hasLength(2));
      for (final root in deletedRoots) {
        expect(root.metadata?['root_precommitted'], isFalse);
      }
      expect(
        runtime.findWorkItem(batchWork.single.workItemId)!.state,
        SessionWorkState.cancelled,
      );

      await orchestrator.handleEvent(
        think('req-normal-after-delete', message: 'Normal after delete'),
      );
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Normal after delete') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'normal turn after queued delete',
      );
      expect(adapter.lastUserByCall.last, 'Normal after delete');
      expect(adapter.userMessagesByCall.last, [
        'Delete first promoted',
        'Delete second promoted',
        'Normal after delete',
      ]);
      expect(
        responses.any(
          (response) =>
              response.message.role == MessageRole.assistant &&
              response.message.content == 'Normal after delete answered',
        ),
        isTrue,
      );
    },
  );

  test(
    'restart cleanup dropping queued promoted work clears flag and context is visible',
    () async {
      final receivedAt = DateTime.utc(2026, 10, 22, 10);
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-b3-restart-1',
        runId: 'run-restart',
        generation: 1,
        text: 'Restart promoted one',
        receivedAt: receivedAt,
      );
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-b3-restart-2',
        runId: 'run-restart',
        generation: 1,
        text: 'Restart promoted two',
        receivedAt: receivedAt.add(const Duration(minutes: 1)),
      );
      final target = runtime.pendingInputs.find(
        sessionId,
        'req-b3-restart-1',
      )!;
      final dbCoordinator = PendingSteerSendNowCoordinator(
        state: state,
        pendingInputs: runtime.pendingInputs,
        workItems: runtime.workItems,
        executionState: runtime.executionState,
      );
      final commit = dbCoordinator.promote(
        sessionId: sessionId,
        messageId: target.messageId!,
        commandRequestId: 'cmd-b3-restart',
        activeWorkItemIds: const [],
      );
      expect(commit.result.outcome, PendingSteerSendNowOutcome.promoted);
      expect(
        runtime
            .findAllWorkItems(sessionId)
            .map((item) => item.requestId)
            .toList(),
        ['req-b3-restart-1'],
      );
      expect(
        persistedMessages()
            .where(
              (message) =>
                  message.role == MessageRole.user &&
                  message.metadata?['request_id']?.toString().startsWith(
                    'req-b3-restart-',
                  ) ==
                      true,
            )
            .every(
              (message) => message.metadata?['root_precommitted'] == true,
            ),
        isTrue,
      );

      // Recovery/stop cleanup after a restart drops the queued promoted work.
      runtime.clearAllForSession(sessionId);
      runtime.pendingInputs.reconcileAfterRestart();
      final roots = persistedMessages()
          .where(
            (message) =>
                message.role == MessageRole.user &&
                message.metadata?['request_id']?.toString().startsWith(
                  'req-b3-restart-',
                ) ==
                    true,
          )
          .toList(growable: false);
      expect(roots, hasLength(2));
      for (final root in roots) {
        expect(root.metadata?['root_precommitted'], isFalse);
      }
      expect(
        runtime
            .findAllWorkItems(sessionId)
            .where(
              (item) =>
                  item.state != SessionWorkState.completed &&
                  item.state != SessionWorkState.cancelled,
            ),
        isEmpty,
      );

      await orchestrator.handleEvent(
        think(
          'req-normal-after-restart',
          message: 'Normal after restart cleanup',
        ),
      );
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Normal after restart cleanup') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'normal turn after restart cleanup',
      );
      expect(adapter.lastUserByCall.last, 'Normal after restart cleanup');
      expect(adapter.userMessagesByCall.last, [
        'Restart promoted one',
        'Restart promoted two',
        'Normal after restart cleanup',
      ]);
      expect(
        responses.any(
          (response) =>
              response.message.role == MessageRole.assistant &&
              response.message.content ==
                  'Normal after restart cleanup answered',
        ),
        isTrue,
      );
    },
  );

  test(
    'already_delivered target racing send-now finalizes interruption without promotion',
    () async {
      gateTool.cancellationRelease = Completer<void>();
      final rootTurn = orchestrator.handleEvent(
        think('req-root-b3-delivered', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(
        steer('req-b3-delivered', message: 'Delivered race steer'),
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-b3-delivered',
      )!;

      final sendNow = orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-b3-delivered',
          )
          .timeout(const Duration(seconds: 8));
      await gateTool.cancellationStarted.future.timeout(
        const Duration(seconds: 5),
      );

      final reserved = runtime.pendingInputs.reserve(
        sessionId: sessionId,
        requestId: pending.requestId,
        runId: pending.runId,
        generation: pending.generation,
      );
      expect(reserved.outcome, PendingSteerReserveOutcome.reserved);
      final delivered = runtime.pendingInputs.markDelivered(
        sessionId: sessionId,
        requestId: pending.requestId,
        runId: pending.runId,
        generation: pending.generation,
        messageId: pending.messageId,
        turnId: 'turn-b3-delivered',
        deliveryMode: 'user_row',
      );
      expect(delivered?.state, PendingSteerState.delivered);

      gateTool.cancellationRelease!.complete();
      await sendNow;
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () =>
            !orchestrator.isSessionBusy(sessionId) &&
            runtime.findActiveWorkItem(sessionId) == null &&
            canonical('session.pending_steer_send_now_result').isNotEmpty,
        reason: 'guards released after already_delivered race',
      );

      final results = canonical('session.pending_steer_send_now_result');
      expect(results, hasLength(1));
      expect(results.single['outcome'], 'already_delivered');
      expect(canonical('stopped'), hasLength(1));
      expect(
        runtime.pendingInputs.findSendNowReceipt(
          sessionId,
          'cmd-b3-delivered',
        ),
        isNull,
      );
      expect(
        responses
            .where(
              (response) =>
                  response.isToolCancelled && response.toolCallId == 'gate-call-1',
            )
            .length,
        1,
      );
      expect(
        runtime
            .findAllWorkItems(sessionId)
            .firstWhere((item) => item.requestId == 'req-root-b3-delivered')
            .state,
        SessionWorkState.cancelled,
      );
      expect(
        runtime.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.idle,
      );

      await orchestrator.handleEvent(
        think('req-normal-after-delivered', message: 'Normal after delivered race'),
      );
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Normal after delivered race') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'normal turn after already_delivered race',
      );
      expect(adapter.lastUserByCall.last, 'Normal after delivered race');
      expect(
        responses.any(
          (response) =>
              response.message.role == MessageRole.assistant &&
              response.message.content == 'Normal after delivered race answered',
        ),
        isTrue,
      );
    },
  );

  test(
    'stop recovers only genuinely pending and queued drafts while queued '
    'promoted batch stays history',
    () async {
      final receivedAt = DateTime.utc(2026, 10, 22, 10);
      runtime.executionState.enqueueWorkItem(
        workItemId: 'queued-ordinary',
        sessionId: sessionId,
        requestId: 'req-queued-ordinary',
        payload: const {'message': 'Ordinary queued text'},
      );
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-promoted-stop-1',
        runId: 'run-gone',
        generation: 1,
        text: 'Promoted anchor text',
        receivedAt: receivedAt,
      );
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-promoted-stop-2',
        runId: 'run-gone',
        generation: 1,
        text: 'Promoted sibling text',
        receivedAt: receivedAt.add(const Duration(minutes: 1)),
      );
      final sibling = runtime.pendingInputs.find(
        sessionId,
        'req-promoted-stop-2',
      )!;
      final dbCoordinator = PendingSteerSendNowCoordinator(
        state: state,
        pendingInputs: runtime.pendingInputs,
        workItems: runtime.workItems,
        executionState: runtime.executionState,
      );
      final commit = dbCoordinator.promote(
        sessionId: sessionId,
        messageId: sibling.messageId!,
        commandRequestId: 'cmd-stop-promote',
        activeWorkItemIds: const [],
      );
      expect(commit.result.outcome, PendingSteerSendNowOutcome.promoted);
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-fresh-stop',
        runId: 'run-gone',
        generation: 1,
        text: 'Fresh pending text',
        receivedAt: receivedAt.add(const Duration(minutes: 2)),
      );

      await orchestrator
          .requestStop(
            sessionId,
            stopRequestId: 'stop-promoted-batch',
            recoveryOwnerToken: 'owner-stop-promoted',
          )
          .timeout(const Duration(seconds: 8));

      final recovery = canonical('session.stop_draft_recovery');
      expect(recovery, hasLength(1));
      final items = (recovery.single['items'] as List)
          .cast<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      expect(items.map((item) => item['text']).toList(), [
        'Fresh pending text',
        'Ordinary queued text',
      ]);
      expect(items.map((item) => item['source']).toList(), [
        'pending_steer',
        'queued',
      ]);

      final roots = persistedMessages()
          .where(
            (message) =>
                message.role == MessageRole.user &&
                (message.metadata?['request_id'] == 'req-promoted-stop-1' ||
                    message.metadata?['request_id'] == 'req-promoted-stop-2'),
          )
          .toList(growable: false);
      expect(roots, hasLength(2));
      for (final root in roots) {
        expect(root.metadata?['root_precommitted'], isFalse);
      }
      final workItems = runtime.findAllWorkItems(sessionId);
      for (final requestId in ['req-promoted-stop-1', 'req-queued-ordinary']) {
        expect(
          workItems.firstWhere((item) => item.requestId == requestId).state,
          SessionWorkState.cancelled,
        );
      }
      expect(
        runtime.pendingInputs.find(sessionId, 'req-fresh-stop')!.state,
        PendingSteerState.recovered,
      );
      expect(
        runtime.pendingInputs.find(sessionId, 'req-promoted-stop-1')!.state,
        PendingSteerState.delivered,
      );
      expect(
        runtime.pendingInputs.find(sessionId, 'req-promoted-stop-2')!.state,
        PendingSteerState.delivered,
      );
    },
  );

  test(
    'two pending steers dispatch as one batch turn with one provider call and '
    'one answer',
    () async {
      final receivedAt = DateTime.utc(2026, 7, 15, 10);
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-batch-1',
        runId: 'run-gone',
        generation: 1,
        text: 'Batch first steer',
        receivedAt: receivedAt,
      );
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-batch-2',
        runId: 'run-gone',
        generation: 1,
        text: 'Batch second steer',
        receivedAt: receivedAt.add(const Duration(minutes: 1)),
      );
      final second = runtime.pendingInputs.find(sessionId, 'req-batch-2')!;

      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: second.messageId!,
            requestId: 'cmd-batch',
          )
          .timeout(const Duration(seconds: 8));
      await waitFor(
        () =>
            adapter.lastUserByCall.contains('Batch second steer') &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'batch promoted turn to finish',
      );

      expect(adapter.calls, 1);
      expect(adapter.userMessagesByCall, [
        ['Batch first steer', 'Batch second steer'],
      ]);
      final results = canonical('session.pending_steer_send_now_result');
      expect(results, hasLength(1));
      expect(results.single['outcome'], 'promoted');
      final promotedEntries = (results.single['promoted'] as List)
          .cast<Map>()
          .map((entry) => Map<String, dynamic>.from(entry))
          .toList();
      expect(promotedEntries.map((e) => e['request_id']).toList(), [
        'req-batch-1',
        'req-batch-2',
      ]);
      expect(
        promotedEntries.map((e) => e['turn_id']).toSet(),
        hasLength(1),
      );
      final sharedTurnId = promotedEntries.first['turn_id'] as String;

      final persisted = persistedMessages();
      final userRows = persisted
          .where((message) => message.role == MessageRole.user)
          .toList(growable: false);
      expect(userRows.map((message) => message.content).toList(), [
        'Batch first steer',
        'Batch second steer',
      ]);
      for (final row in userRows) {
        expect(MessageHistoryIdentity.read(row).turnId, sharedTurnId);
      }
      final assistantRows = persisted
          .where((message) => message.role == MessageRole.assistant)
          .toList(growable: false);
      expect(assistantRows, hasLength(1));
      expect(assistantRows.single.content, 'Batch steers answered');

      final batchWork = runtime
          .findAllWorkItems(sessionId)
          .where(
            (item) =>
                item.requestId == 'req-batch-1' ||
                item.requestId == 'req-batch-2',
          )
          .toList(growable: false);
      expect(batchWork.map((item) => item.requestId).toList(), [
        'req-batch-1',
      ]);
      expect(batchWork.single.state, SessionWorkState.completed);
    },
  );

  test(
    'pending delete cancel with owner token persists and publishes durable recovery until token ack',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-pending-delete', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(
        steer('req-pending-delete', message: 'Pending delete text'),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-pending-delete') != null,
        reason: 'pending steer persisted',
      );

      await cancelPendingSteerViaHandler(
        targetRequestId: 'req-pending-delete',
        commandRequestId: 'cmd-pending-delete',
        recoveryOwnerToken: 'owner-pending-delete',
      );
      await Future<void>.delayed(Duration.zero);

      final cancelled = runtime.pendingInputs.find(
        sessionId,
        'req-pending-delete',
      )!;
      expect(cancelled.state, PendingSteerState.cancelled);
      expect(
        canonical('session.pending_steer_cancel_result').single['outcome'],
        'cancelled',
      );
      final outcome = runtime.pendingInputs.findStopOutcome(
        'cmd-pending-delete',
      );
      expect(outcome, isNotNull);
      expect(outcome!.recoveryReason, 'pending_delete');
      expect(outcome.stopRequestId, 'cmd-pending-delete');
      expect(outcome.claimRequired, isFalse);
      expect(outcome.items, hasLength(1));
      expect(outcome.items.single.requestId, 'req-pending-delete');
      expect(outcome.items.single.source, 'pending_steer');
      expect(outcome.items.single.text, 'Pending delete text');

      final payload = outcome.toPayload();
      expect(payload['recovery_reason'], 'pending_delete');
      expect(payload['stop_request_id'], 'cmd-pending-delete');
      expect(payload['items'], [
        {
          'request_id': 'req-pending-delete',
          'source': 'pending_steer',
          'text': 'Pending delete text',
          'received_at': outcome.items.single.receivedAt.toIso8601String(),
        },
      ]);
      expect(payload, isNot(contains('claimed_by')));

      final liveEvents = canonical('session.stop_draft_recovery');
      expect(liveEvents, hasLength(1));
      expect(liveEvents.single, outcome.toPayload());

      final historyBeforeAck = historyPayload();
      expect(historyBeforeAck['stop_draft_recovery'], outcome.toPayload());

      expect(
        runtime.pendingInputs.acknowledgeStopOutcome(
          sessionId,
          'cmd-pending-delete',
          claimantId: 'claimant',
        ),
        isFalse,
      );
      expect(
        runtime.pendingInputs.acknowledgeStopOutcome(
          sessionId,
          'cmd-pending-delete',
          recoveryOwnerToken: 'wrong-owner',
        ),
        isFalse,
      );
      expect(runtime.pendingInputs.findUnacknowledgedForSession(sessionId), isNotNull);
      expect(
        orchestrator.acknowledgeStopRecovery(
          sessionId,
          'cmd-pending-delete',
          recoveryOwnerToken: 'owner-pending-delete',
        ),
        isTrue,
      );
      expect(runtime.pendingInputs.findUnacknowledgedForSession(sessionId), isNull);
      expect(historyPayload().containsKey('stop_draft_recovery'), isFalse);

      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () => !orchestrator.isSessionBusy(sessionId),
        reason: 'session idle after pending delete',
      );
    },
  );

  test(
    'queued delete with owner token captures draft recovery with its staged file, once, and never sends it',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-queued-delete', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      final staged = await stageAttachment(
        admissionId: 'req-queued-delete',
        fileName: 'queued-delete.pdf',
      );
      await orchestrator.handleEvent(
        think(
          'req-queued-delete',
          message: 'Queued delete text',
          queue: true,
          attachmentIds: [staged.id],
        ),
      );
      await waitFor(
        () => runtime
            .findAllWorkItems(sessionId)
            .any(
              (item) =>
                  item.requestId == 'req-queued-delete' &&
                  item.state == SessionWorkState.queued,
            ),
        reason: 'queued work persisted',
      );

      await deleteQueuedMessageViaHandler(
        targetRequestId: 'req-queued-delete',
        commandRequestId: 'cmd-queued-delete',
        recoveryOwnerToken: 'owner-queued-delete',
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        canonical(
          'session.queued_message_delete_result',
        ).map((r) => r['outcome']).toList(),
        ['deleted'],
      );
      final outcome = runtime.pendingInputs.findStopOutcome(
        'cmd-queued-delete',
      );
      expect(outcome, isNotNull);
      expect(outcome!.recoveryReason, 'pending_delete');
      expect(outcome.items, hasLength(1));
      expect(outcome.items.single.requestId, 'req-queued-delete');
      expect(outcome.items.single.source, 'queued');
      expect(outcome.items.single.text, 'Queued delete text');
      expect(outcome.items.single.attachments.single.safeName, 'queued-delete.pdf');
      final liveEvents = canonical('session.stop_draft_recovery');
      expect(liveEvents, hasLength(1));
      expect(liveEvents.single, outcome.toPayload());
      expect(historyPayload()['stop_draft_recovery'], outcome.toPayload());

      // A second delete answers already_removed and captures nothing again.
      await deleteQueuedMessageViaHandler(
        targetRequestId: 'req-queued-delete',
        commandRequestId: 'cmd-queued-delete-again',
        recoveryOwnerToken: 'owner-queued-delete-again',
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        canonical(
          'session.queued_message_delete_result',
        ).map((r) => r['outcome']).toList(),
        ['deleted', 'already_removed'],
      );
      expect(canonical('session.stop_draft_recovery'), hasLength(1));
      expect(
        runtime.pendingInputs.findStopOutcome('cmd-queued-delete-again'),
        isNull,
      );

      // A token-less delete (older Client) deletes as before, with no outcome.
      await orchestrator.handleEvent(
        think('req-queued-no-token', message: 'No token queued text', queue: true),
      );
      await waitFor(
        () => runtime
            .findAllWorkItems(sessionId)
            .any(
              (item) =>
                  item.requestId == 'req-queued-no-token' &&
                  item.state == SessionWorkState.queued,
            ),
        reason: 'token-less queued work persisted',
      );
      await deleteQueuedMessageViaHandler(
        targetRequestId: 'req-queued-no-token',
        commandRequestId: 'cmd-queued-no-token',
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        runtime.pendingInputs.findStopOutcome('cmd-queued-no-token'),
        isNull,
      );
      expect(canonical('session.stop_draft_recovery'), hasLength(1));

      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () => !orchestrator.isSessionBusy(sessionId),
        reason: 'session idle after queued delete',
      );
      final sentTexts = adapter.userMessagesByCall.expand((call) => call).toList();
      expect(sentTexts, isNot(contains('Queued delete text')));
      expect(sentTexts, isNot(contains('No token queued text')));
    },
  );

  test(
    'queued delete of a message that began running restores no draft',
    () async {
      runtime.executionState.enqueueWorkItem(
        workItemId: 'work-running-delete',
        sessionId: sessionId,
        requestId: 'req-running-delete',
        payload: const {'message': 'Running text'},
      );
      runtime.executionState.claimNext(sessionId);
      expect(
        runtime.findWorkItem('work-running-delete')!.state,
        SessionWorkState.running,
      );

      await deleteQueuedMessageViaHandler(
        targetRequestId: 'req-running-delete',
        commandRequestId: 'cmd-running-delete',
        recoveryOwnerToken: 'owner-running-delete',
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        canonical(
          'session.queued_message_delete_result',
        ).map((r) => r['outcome']).toList(),
        ['already_processed'],
      );
      expect(canonical('session.stop_draft_recovery'), isEmpty);
      expect(
        runtime.pendingInputs.findStopOutcome('cmd-running-delete'),
        isNull,
      );
      expect(
        runtime.findWorkItem('work-running-delete')!.state,
        SessionWorkState.running,
      );
    },
  );

  test(
    'pending delete recovery requires cancellation and an owner token',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-pending-delete-negative', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(
        steer('req-pending-delete-seed', message: 'Seed pending text'),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-pending-delete-seed') != null,
        reason: 'seed pending steer persisted',
      );
      final seed = runtime.pendingInputs.find(sessionId, 'req-pending-delete-seed')!;
      final receivedAt = DateTime.utc(2026, 10, 22, 12);
      void seedPending(
        String requestId, {
        String? runId,
        int? generation,
        String text = 'seed',
      }) {
        runtime.pendingInputs.insertPending(
          sessionId: sessionId,
          requestId: requestId,
          runId: runId ?? seed.runId,
          generation: generation ?? seed.generation,
          text: text,
          receivedAt: receivedAt,
        );
      }

      seedPending('req-no-token', text: 'No token text');
      await cancelPendingSteerViaHandler(
        targetRequestId: 'req-no-token',
        commandRequestId: 'cmd-no-token',
      );

      seedPending('req-already-cancelled', text: 'Already cancelled text');
      runtime.pendingInputs.cancel(
        sessionId: sessionId,
        requestId: 'req-already-cancelled',
        runId: seed.runId,
        generation: seed.generation,
      );
      await cancelPendingSteerViaHandler(
        targetRequestId: 'req-already-cancelled',
        commandRequestId: 'cmd-already-cancelled',
        recoveryOwnerToken: 'owner-already-cancelled',
      );

      seedPending('req-delivered', text: 'Delivered text');
      runtime.pendingInputs.reserve(
        sessionId: sessionId,
        requestId: 'req-delivered',
        runId: seed.runId,
        generation: seed.generation,
      );
      runtime.pendingInputs.markDelivered(
        sessionId: sessionId,
        requestId: 'req-delivered',
        runId: seed.runId,
        generation: seed.generation,
        messageId: 'message-delivered',
      );
      await cancelPendingSteerViaHandler(
        targetRequestId: 'req-delivered',
        commandRequestId: 'cmd-delivered',
        recoveryOwnerToken: 'owner-delivered',
      );

      seedPending('req-delivery-progress', text: 'Delivery progress text');
      runtime.pendingInputs.reserve(
        sessionId: sessionId,
        requestId: 'req-delivery-progress',
        runId: seed.runId,
        generation: seed.generation,
      );
      await cancelPendingSteerViaHandler(
        targetRequestId: 'req-delivery-progress',
        commandRequestId: 'cmd-delivery-progress',
        recoveryOwnerToken: 'owner-delivery-progress',
      );

      seedPending(
        'req-stale-owner',
        runId: 'stale-run',
        generation: seed.generation + 10,
        text: 'Stale owner text',
      );
      await cancelPendingSteerViaHandler(
        targetRequestId: 'req-stale-owner',
        commandRequestId: 'cmd-stale-owner',
        recoveryOwnerToken: 'owner-stale-owner',
      );

      await cancelPendingSteerViaHandler(
        targetRequestId: 'req-missing',
        commandRequestId: 'cmd-missing',
        recoveryOwnerToken: 'owner-missing',
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        canonical(
          'session.pending_steer_cancel_result',
        ).map((result) => result['outcome']).toList(),
        [
          'cancelled',
          'already_cancelled',
          'already_delivered',
          'delivery_in_progress',
          'stale_owner',
          'not_found',
        ],
      );
      for (final commandRequestId in const [
        'cmd-no-token',
        'cmd-already-cancelled',
        'cmd-delivered',
        'cmd-delivery-progress',
        'cmd-stale-owner',
        'cmd-missing',
      ]) {
        expect(
          runtime.pendingInputs.findStopOutcome(commandRequestId),
          isNull,
          reason: 'non-cancelled or unowned outcome $commandRequestId',
        );
      }
      expect(canonical('session.stop_draft_recovery'), isEmpty);

      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () => !orchestrator.isSessionBusy(sessionId),
        reason: 'session idle after non-cancelled pending deletes',
      );
    },
  );

  test(
    'pending delete recovery commits atomically with cancel',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-pending-delete-atomic', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(
        steer('req-pending-delete-atomic', message: 'Rollback pending text'),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-pending-delete-atomic') != null,
        reason: 'atomic pending steer persisted',
      );
      state.db.execute('''
        CREATE TRIGGER fail_pending_delete_recovery
        BEFORE INSERT ON session_stop_recovery_outcomes
        BEGIN
          SELECT RAISE(ABORT, 'pending delete recovery failure');
        END;
      ''');

      await expectLater(
        cancelPendingSteerViaHandler(
          targetRequestId: 'req-pending-delete-atomic',
          commandRequestId: 'cmd-pending-delete-atomic',
          recoveryOwnerToken: 'owner-pending-delete-atomic',
        ),
        throwsA(anything),
      );
      await Future<void>.delayed(Duration.zero);

      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-pending-delete-atomic',
      )!;
      expect(pending.state, PendingSteerState.pending);
      expect(pending.text, 'Rollback pending text');
      expect(
        runtime.pendingInputs.findStopOutcome('cmd-pending-delete-atomic'),
        isNull,
      );
      expect(canonical('session.stop_draft_recovery'), isEmpty);
      expect(canonical('session.pending_steer_cancel_result'), isEmpty);

      state.db.execute('DROP TRIGGER fail_pending_delete_recovery');
      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-pending-delete-atomic')?.state != PendingSteerState.pending && !orchestrator.isSessionBusy(sessionId),
        reason: 'session settles after transactional rollback',
      );
    },
  );

  test(
    'auto-intent attachment input steers with ordered ids, including attachment-only text',
    () async {
      final rootTurn = orchestrator.handleEvent(
        think('req-root-attachment', message: 'Use gate tool'),
      );
      await gateTool.started.future.timeout(const Duration(seconds: 5));

      await orchestrator.handleEvent(
        think(
          'req-steer-files',
          message: 'check this file',
          attachmentIds: const ['attachment-1', 'attachment-2'],
        ),
      );
      await orchestrator.handleEvent(
        think(
          'req-steer-files-only',
          message: '',
          attachmentIds: const ['attachment-3'],
        ),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-steer-files') != null &&
            runtime.pendingInputs.find(sessionId, 'req-steer-files-only') !=
                null,
        reason: 'attachment steer pending rows',
      );
      final withText = runtime.pendingInputs.find(sessionId, 'req-steer-files')!;
      final onlyFile = runtime.pendingInputs.find(
        sessionId,
        'req-steer-files-only',
      )!;
      expect(withText.attachmentIds, ['attachment-1', 'attachment-2']);
      expect(withText.toPayload()['attachment_ids'], [
        'attachment-1',
        'attachment-2',
      ]);
      expect(onlyFile.text, isEmpty);
      expect(onlyFile.attachmentIds, ['attachment-3']);
      expect(
        canonical('session.message_classified')
            .where((payload) => payload['request_id'] == 'req-steer-files')
            .map((payload) => payload['classification']),
        contains('steer'),
      );

      gateTool.release.complete();
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () => !orchestrator.isSessionBusy(sessionId),
        reason: 'gated turn settles',
      );
    },
  );

  ({
    CompactionBoundaryRepository boundaries,
    Completer<void> entered,
    Completer<void> release,
    List<CompactionStatus> statuses,
    List<String> summaryPrompts,
  })
  installGatedCompaction({String? legacySummary}) {
    final boundaries = CompactionBoundaryRepository(
      state,
      SessionHistoryRevisionRepository(state),
    );
    final projectionBuilder = ModelProjectionBuilder(
      sessions: sessions.db,
      boundaries: boundaries,
    );
    final entered = Completer<void>();
    final release = Completer<void>();
    final statuses = <CompactionStatus>[];
    final summaryPrompts = <String>[];
    getIt.registerSingleton<CompactionCoordinator>(
      CompactionCoordinator(
        engine: ContextCompactionEngine(
          summarizer: _GatedSummarizer(
            entered: entered,
            release: release,
            prompts: summaryPrompts,
            legacySummary: legacySummary,
          ),
        ),
        boundaries: boundaries,
        activation: CompactionActivationService(
          boundaries: boundaries,
          projectionRevisions: SessionProjectionRevisionRepository(state),
        ),
        projectionBuilder: projectionBuilder,
        onLifecycleEvent: (event) => statuses.add(event.status),
      ),
    );
    getIt.registerSingleton<CompactionBoundaryRepository>(boundaries);
    getIt.registerSingleton<ModelProjectionBuilder>(projectionBuilder);
    getIt.registerSingleton<SessionHistoryRevisionRepository>(
      SessionHistoryRevisionRepository(state),
    );
    getIt.registerSingleton<SessionProjectionRevisionRepository>(
      SessionProjectionRevisionRepository(state),
    );
    getIt.registerSingleton<ContextCompactionEngine>(
      ContextCompactionEngine(summarizer: StructuredCompactionSummarizer()),
    );
    getIt.registerSingleton<AgentRuntimeService>(
      _SendNowRuntimeService(
        Config(),
        getIt<ProviderInstanceRepository>(),
        adapter,
      ),
    );
    return (
      boundaries: boundaries,
      entered: entered,
      release: release,
      statuses: statuses,
      summaryPrompts: summaryPrompts,
    );
  }

  test(
    'Send now during preflight interrupts the compaction turn and promotes',
    () async {
      final harness = installGatedCompaction();
      final entered = harness.entered;
      final release = harness.release;
      sessions.db.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'goal: preflight'),
        for (var i = 0; i < 60; i++)
          Message(role: MessageRole.user, content: 'filler $i ${'x' * 500}'),
      ]);

      final rootTurn = orchestrator.handleEvent(
        think('req-root-preflight', message: 'Use gate tool'),
      );
      await entered.future.timeout(const Duration(seconds: 10));

      await orchestrator.handleEvent(
        steer('req-steer-preflight', message: 'Preflight steer text'),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-steer-preflight') !=
            null,
        reason: 'preflight steer persisted',
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-steer-preflight',
      )!;
      expect(pending.messageId, isNotNull);

      final sendNow = orchestrator.sendPendingSteerNow(
        sessionId: sessionId,
        messageId: pending.messageId!,
        requestId: 'cmd-now-preflight',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      release.complete();
      await sendNow.timeout(const Duration(seconds: 10));

      await waitFor(
        () =>
            !orchestrator.isSessionBusy(sessionId) &&
            adapter.lastUserByCall.contains('Preflight steer text'),
        reason: 'promoted preflight batch finishes',
      );

      expect(harness.statuses, contains(CompactionStatus.cancelled));
      expect(
        adapter.lastUserByCall,
        isNot(contains('Use gate tool')),
        reason: 'the interrupted turn never dispatches after its compaction',
      );
      final result = canonical('session.pending_steer_send_now_result').single;
      expect(result['outcome'], 'promoted');
      expect(result['interrupted_turn_id'], isNotNull);
      expect(
        (result['promoted'] as List)
            .cast<Map>()
            .map((entry) => entry['request_id'])
            .toList(),
        ['req-steer-preflight'],
      );
      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-steer-preflight',
      )!;
      expect(delivered.state, PendingSteerState.delivered);
      expect(
        runtime.pendingInputs.findSendNowReceipt(sessionId, 'cmd-now-preflight')
            ?.outcome,
        'promoted',
      );
      final promotedWork = runtime
          .findAllWorkItems(sessionId)
          .firstWhere((item) => item.requestId == 'req-steer-preflight');
      expect(
        (promotedWork.payload['eventMetadata'] as Map)['compaction_cancel_promoted'],
        isTrue,
        reason: 'the cancelled compaction marks the promoted payload once',
      );
      await rootTurn.timeout(const Duration(seconds: 10));
    },
  );

  test(
    'Stop during preflight cancels the whole turn without another dispatch',
    () async {
      final harness = installGatedCompaction();
      addTearDown(() {
        if (!harness.release.isCompleted) harness.release.complete();
      });
      sessions.db.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'goal: stop preflight'),
        for (var i = 0; i < 60; i++)
          Message(role: MessageRole.user, content: 'filler $i ${'x' * 500}'),
      ]);

      final rootTurn = orchestrator.handleEvent(
        think('req-root-stop-preflight', message: 'Use gate tool'),
      );
      await harness.entered.future.timeout(const Duration(seconds: 10));
      final callsAtStop = adapter.calls;

      final stop = orchestrator.requestStop(sessionId);
      harness.release.complete();
      await stop.timeout(const Duration(seconds: 10));
      await rootTurn.timeout(const Duration(seconds: 10));

      expect(harness.statuses, contains(CompactionStatus.cancelled));
      expect(
        adapter.calls,
        callsAtStop,
        reason: 'Stop prevents every further provider dispatch',
      );
      expect(adapter.lastUserByCall, isNot(contains('Use gate tool')));
      expect(
        runtime.executionSnapshots.getSnapshot(sessionId).state,
        SessionExecutionState.idle,
      );
      expect(runtime.findActiveWorkItem(sessionId), isNull);
    },
  );

  test(
    'a steer and its hook output enter the first request after preflight compaction',
    () async {
      final settings = SanadSettingsStore(homeDirectoryPath: tempDir.path);
      await settings.saveAgentSettingsDocument({
        'hooks': {
          'UserPromptSubmit': [
            {
              'hooks': [
                {
                  'type': 'command',
                  'command':
                      r'''case "$(cat)" in *'Normal preflight steer'*) printf 'preflight steer hook context';; esac''',
                },
              ],
            },
          ],
        },
      });
      getIt.registerSingleton<TurnHookService>(
        TurnHookService(settingsStore: settings, userHomeDirectory: tempDir.path),
      );
      final harness = installGatedCompaction(
        legacySummary:
            'Goal: answer the preflight request\n'
            'Current State and In-Progress Work: working\n'
            'Remaining Work: continue',
      );
      addTearDown(() {
        if (!harness.release.isCompleted) harness.release.complete();
      });
      sessions.db.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'preflight steer request'),
        for (var i = 0; i < 60; i++)
          Message(role: MessageRole.user, content: 'filler $i ${'x' * 500}'),
      ]);

      final rootTurn = orchestrator.handleEvent(
        think('req-root-normal-preflight', message: 'Answer the goal'),
      );
      await harness.entered.future.timeout(const Duration(seconds: 10));

      await orchestrator.handleEvent(
        steer(
          'req-steer-normal-preflight',
          message: 'Normal preflight steer',
        ),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(
              sessionId,
              'req-steer-normal-preflight',
            ) !=
            null,
        reason: 'normal preflight steer persisted',
      );

      harness.release.complete();
      await rootTurn.timeout(const Duration(seconds: 10));
      await waitFor(
        () => !orchestrator.isSessionBusy(sessionId),
        reason: 'the turn after the preflight compaction settles',
      );

      expect(
        adapter.calls,
        1,
        reason:
            'the steer rides the first request after the compaction instead '
            'of forcing an extra request after the answer',
      );
      expect(
        adapter.userMessagesByCall.single
            .where((text) => text == 'Normal preflight steer'),
        hasLength(1),
        reason: 'the steer is delivered exactly once',
      );
      expect(
        adapter.userMessagesByCall.single.last,
        contains('preflight steer hook context'),
        reason: 'the steer hook output follows its user row on that request',
      );
      expect(
        harness.summaryPrompts.any(
          (prompt) => prompt.contains('Normal preflight steer'),
        ),
        isFalse,
        reason: 'a steer that arrives during the compaction is not summarized',
      );
      expect(
        runtime.pendingInputs
            .find(sessionId, 'req-steer-normal-preflight')
            ?.state,
        PendingSteerState.delivered,
      );
    },
  );

  test(
    'a hard overflow on the promoted first step stops honestly without re-compacting',
    () async {
      final harness = installGatedCompaction();
      addTearDown(() {
        if (!harness.release.isCompleted) harness.release.complete();
      });
      sessions.db.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'preflight overflow request'),
        for (var i = 0; i < 60; i++)
          Message(role: MessageRole.user, content: 'filler $i ${'x' * 500}'),
      ]);
      adapter.overflowOnLastUser = 'Promoted overflow steer';

      final rootTurn = orchestrator.handleEvent(
        think('req-root-promoted-overflow', message: 'Answer the goal'),
      );
      await harness.entered.future.timeout(const Duration(seconds: 10));

      await orchestrator.handleEvent(
        steer(
          'req-steer-promoted-overflow',
          message: 'Promoted overflow steer',
        ),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(
              sessionId,
              'req-steer-promoted-overflow',
            ) !=
            null,
        reason: 'promoted overflow steer persisted',
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-steer-promoted-overflow',
      )!;

      final sendNow = orchestrator.sendPendingSteerNow(
        sessionId: sessionId,
        messageId: pending.messageId!,
        requestId: 'cmd-now-promoted-overflow',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      harness.release.complete();
      await sendNow.timeout(const Duration(seconds: 10));
      await rootTurn.timeout(const Duration(seconds: 10));

      expect(
        adapter.calls,
        1,
        reason: 'the interrupted turn never dispatches; only the promoted one',
      );
      expect(
        harness.statuses.where((status) => status == CompactionStatus.started),
        hasLength(1),
        reason: 'the promoted step never re-enters compaction',
      );
      expect(
        harness.statuses,
        isNot(contains(CompactionStatus.completed)),
        reason: 'no summary is started for the promoted attempt',
      );
      final notice = getIt<RuntimeRecoveryService>().activeNotice(sessionId);
      expect(notice?.reason.name, 'contextOverflow');
      expect(notice?.status.name, 'fatal');
      expect(
        sessions
            .getSession(sessionId)!
            .messages
            .any((message) => message.content == 'Promoted overflow steer'),
        isTrue,
        reason: 'the promoted content stays in history',
      );
    },
  );

  test(
    'Send now during overflow cancels recovery and never retries the parent',
    () async {
      final harness = installGatedCompaction();
      addTearDown(() {
        if (!harness.release.isCompleted) harness.release.complete();
      });
      adapter.overflowOnLastUser = 'Trigger overflow';
      sessions.db.replaceMessages(sessionId, [
        Message(role: MessageRole.user, content: 'earlier question'),
        Message(role: MessageRole.assistant, content: 'earlier answer'),
      ]);

      final rootTurn = orchestrator.handleEvent(
        think('req-root-overflow', message: 'Trigger overflow'),
      );
      await harness.entered.future.timeout(const Duration(seconds: 10));

      await orchestrator.handleEvent(
        steer('req-steer-overflow', message: 'Overflow steer text'),
      );
      await waitFor(
        () =>
            runtime.pendingInputs.find(sessionId, 'req-steer-overflow') != null,
        reason: 'overflow steer persisted',
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-steer-overflow',
      )!;

      final sendNow = orchestrator.sendPendingSteerNow(
        sessionId: sessionId,
        messageId: pending.messageId!,
        requestId: 'cmd-now-overflow',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      harness.release.complete();
      await sendNow.timeout(const Duration(seconds: 10));

      await waitFor(
        () =>
            !orchestrator.isSessionBusy(sessionId) &&
            adapter.lastUserByCall.contains('Overflow steer text'),
        reason: 'promoted overflow batch finishes',
      );

      expect(harness.statuses, contains(CompactionStatus.cancelled));
      expect(
        adapter.lastUserByCall.where((text) => text == 'Trigger overflow'),
        hasLength(1),
        reason: 'the cancelled overflow parent is never retried',
      );
      final result = canonical('session.pending_steer_send_now_result').single;
      expect(result['outcome'], 'promoted');
      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-steer-overflow',
      )!;
      expect(delivered.state, PendingSteerState.delivered);
      await rootTurn.timeout(const Duration(seconds: 10));
    },
  );

  Future<String> startManualCompaction(
    ({
      CompactionBoundaryRepository boundaries,
      Completer<void> entered,
      Completer<void> release,
      List<CompactionStatus> statuses,
      List<String> summaryPrompts,
    })
    harness,
  ) async {
    sessions.db.replaceMessages(sessionId, [
      Message(role: MessageRole.user, content: 'goal: manual'),
      for (var i = 0; i < 20; i++)
        Message(role: MessageRole.user, content: 'filler $i ${'x' * 200}'),
    ]);
    final reply = await orchestrator
        .handleCompactCommand(sessionId: sessionId, requestId: 'req-manual')
        .timeout(const Duration(seconds: 10));
    expect(reply['outcome'], 'accepted', reason: '$reply');
    await harness.entered.future.timeout(const Duration(seconds: 10));
    return reply['compaction_id'] as String;
  }

  test(
    'Send now cancels only the manual reservation and promotes its rows',
    () async {
      final harness = installGatedCompaction();
      addTearDown(() {
        if (!harness.release.isCompleted) harness.release.complete();
      });
      final compactionId = await startManualCompaction(harness);

      await orchestrator.handleEvent(
        steer('req-steer-manual', message: 'Manual steer text'),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-steer-manual') != null,
        reason: 'manual steer persisted',
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-steer-manual',
      )!;
      expect(pending.runId, compactionId);
      expect(pending.generation, 0);

      final sendNow = orchestrator.sendPendingSteerNow(
        sessionId: sessionId,
        messageId: pending.messageId!,
        requestId: 'cmd-now-manual',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      harness.release.complete();
      await sendNow.timeout(const Duration(seconds: 10));

      await waitFor(
        () =>
            !orchestrator.isSessionBusy(sessionId) &&
            adapter.lastUserByCall.contains('Manual steer text'),
        reason: 'promoted manual batch finishes',
      );
      final result = canonical('session.pending_steer_send_now_result').single;
      expect(result['outcome'], 'promoted');
      expect(result['interrupted_turn_id'], isNull);
      expect(harness.statuses, contains(CompactionStatus.cancelled));
      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-steer-manual',
      )!;
      expect(delivered.state, PendingSteerState.delivered);
      expect(delivered.sendNowRequestId, 'cmd-now-manual');
      final promotedWork = runtime
          .findAllWorkItems(sessionId)
          .firstWhere((item) => item.requestId == 'req-steer-manual');
      expect(
        (promotedWork.payload['eventMetadata'] as Map)['compaction_cancel_promoted'],
        isTrue,
      );
    },
  );

  test(
    'Send now cancels the claimed manual row before it reports promotion',
    () async {
      final harness = installGatedCompaction();
      addTearDown(() {
        if (!harness.release.isCompleted) harness.release.complete();
      });
      final compactionId = await startManualCompaction(harness);

      await orchestrator.handleEvent(
        steer('req-steer-held', message: 'Held manual text'),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-steer-held') != null,
        reason: 'manual steer persisted',
      );
      final pending = runtime.pendingInputs.find(
        sessionId,
        'req-steer-held',
      )!;

      // The summary stays held until Send now has returned: its commit cannot
      // land before the cancellation, and a late commit must lose the fence.
      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-now-manual-held',
          )
          .timeout(const Duration(seconds: 10));

      expect(
        harness.boundaries.findById(compactionId)?.status,
        CompactionStatus.cancelled,
      );
      expect(
        harness.statuses.where((s) => s == CompactionStatus.cancelled),
        hasLength(1),
      );
      expect(harness.statuses, isNot(contains(CompactionStatus.completed)));

      harness.release.complete();
      await waitFor(
        () =>
            !orchestrator.isSessionBusy(sessionId) &&
            adapter.lastUserByCall.contains('Held manual text'),
        reason: 'promoted manual batch finishes',
      );
      expect(
        harness.boundaries.findById(compactionId)?.status,
        CompactionStatus.cancelled,
      );
      expect(
        harness.statuses.where((s) => s == CompactionStatus.cancelled),
        hasLength(1),
      );
      expect(harness.statuses, isNot(contains(CompactionStatus.completed)));
    },
  );

  test(
    'an ordinary Auto message reserves under a live manual compaction',
    () async {
      final harness = installGatedCompaction();
      addTearDown(() {
        if (!harness.release.isCompleted) harness.release.complete();
      });
      final compactionId = await startManualCompaction(harness);

      await orchestrator.handleEvent(
        think('req-auto-manual', message: 'Auto manual text'),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-auto-manual') != null,
        reason: 'auto message reserved under the manual owner',
      );
      final pending = runtime.pendingInputs.find(sessionId, 'req-auto-manual')!;
      expect(pending.runId, compactionId);
      expect(pending.generation, 0);
      expect(pending.state, PendingSteerState.pending);

      final sendNow = orchestrator.sendPendingSteerNow(
        sessionId: sessionId,
        messageId: pending.messageId!,
        requestId: 'cmd-now-auto-manual',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      harness.release.complete();
      await sendNow.timeout(const Duration(seconds: 10));

      await waitFor(
        () =>
            !orchestrator.isSessionBusy(sessionId) &&
            adapter.lastUserByCall.contains('Auto manual text'),
        reason: 'promoted auto manual batch finishes',
      );
      expect(harness.statuses, contains(CompactionStatus.cancelled));
      expect(
        runtime.pendingInputs.find(sessionId, 'req-auto-manual')!.state,
        PendingSteerState.delivered,
      );
    },
  );

  test(
    'a manual terminal hands its pending rows off at the normal FIFO position',
    () async {
      final harness = installGatedCompaction();
      addTearDown(() {
        if (!harness.release.isCompleted) harness.release.complete();
      });
      await startManualCompaction(harness);

      await orchestrator.handleEvent(
        think('req-old-fifo', message: 'Queued old text', queue: true),
      );
      await orchestrator.handleEvent(
        steer('req-steer-passive', message: 'Manual steer text'),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-steer-passive') != null,
        reason: 'passive steer persisted',
      );

      harness.release.complete();
      await waitFor(
        () =>
            !orchestrator.isSessionBusy(sessionId) &&
            adapter.lastUserByCall.contains('Manual steer text'),
        reason: 'handed-off batch finishes',
      );

      expect(
        adapter.lastUserByCall.indexOf('Queued old text'),
        lessThan(adapter.lastUserByCall.indexOf('Manual steer text')),
        reason: 'the handoff keeps its normal FIFO position',
      );
      expect(
        state.db.select(
          'SELECT * FROM session_pending_steer_send_now_receipts',
        ),
        isEmpty,
        reason: 'a passive handoff is not a Send now command',
      );
      final delivered = runtime.pendingInputs.find(
        sessionId,
        'req-steer-passive',
      )!;
      expect(delivered.state, PendingSteerState.delivered);
      expect(delivered.sendNowRequestId, isNull);
    },
  );

  test(
    'Stop during a manual compaction never hands off its pending rows',
    () async {
      final harness = installGatedCompaction();
      addTearDown(() {
        if (!harness.release.isCompleted) harness.release.complete();
      });
      await startManualCompaction(harness);

      await orchestrator.handleEvent(
        steer('req-steer-stop', message: 'Manual steer text'),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-steer-stop') != null,
        reason: 'stop-race steer persisted',
      );

      await orchestrator.requestStop(sessionId);
      harness.release.complete();
      await waitFor(
        () => !orchestrator.isSessionBusy(sessionId),
        reason: 'stop settles the manual compaction',
      );

      expect(adapter.lastUserByCall, isNot(contains('Manual steer text')));
      final record = runtime.pendingInputs.find(
        sessionId,
        'req-steer-stop',
      )!;
      expect(
        record.state,
        isNot(PendingSteerState.delivered),
        reason: 'Stop captures the rows instead of a passive handoff',
      );
    },
  );

  test(
    'a winning passive handoff delivers once and Send now reports it',
    () async {
      final harness = installGatedCompaction();
      addTearDown(() {
        if (!harness.release.isCompleted) harness.release.complete();
      });
      await startManualCompaction(harness);
      await orchestrator.handleEvent(
        steer('req-steer-race', message: 'Manual steer text'),
      );
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-steer-race') != null,
        reason: 'race steer persisted',
      );
      final pending = runtime.pendingInputs.find(sessionId, 'req-steer-race')!;

      harness.release.complete();
      await waitFor(
        () => adapter.lastUserByCall.contains('Manual steer text'),
        reason: 'passive handoff won',
      );
      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-now-race',
          )
          .timeout(const Duration(seconds: 10));

      final results = canonical('session.pending_steer_send_now_result');
      expect(results.last['outcome'], 'already_delivered');
      expect(
        adapter.lastUserByCall.where((text) => text == 'Manual steer text'),
        hasLength(1),
        reason: 'the losing click dispatches nothing a second time',
      );
    },
  );

  // Owner decision 715: a waiting message returns to the composer with its
  // text and files on every stop without a known client owner (CLI stop,
  // turn-replay Retry and Edit), exactly as after the app's own Stop, through
  // the first-writer claim recovery the restart path already uses.
  group('outside stop returns waiting messages to the composer', () {
    Future<({Future<void> turn})> startGatedToolTurn(
      String rootRequestId,
    ) async {
      final turn = orchestrator
          .handleEvent(think(rootRequestId, message: 'Use gate tool'))
          .catchError((Object _) {});
      await gateTool.started.future.timeout(const Duration(seconds: 5));
      return (turn: turn);
    }

    Future<List<Map<String, dynamic>>> sendStopRecoveryCommand({
      required String type,
      required Map<String, dynamic> payload,
    }) async {
      final envelopes = <Map<String, dynamic>>[];
      await SessionControlCommandHandler(
        orchestrator: orchestrator,
        persistedState: runtime,
      ).handle(
        CanonicalEvent(
          type: type,
          sessionId: sessionId,
          payload: {'session_id': sessionId, ...payload},
        ),
        (envelope) async => envelopes.add(envelope),
      );
      return envelopes;
    }

    test(
      'CLI stop returns one queued message with its file as a claimable recovery',
      () async {
        final rootTurn = (await startGatedToolTurn('req-root-cli-file')).turn;
        final file = await stageAttachment(
          admissionId: 'req-cli-file',
          fileName: 'cli-file.png',
        );
        await queueMessage(
          requestId: 'req-cli-file',
          message: 'Queued with file',
          attachment: file,
        );

        await cliStop('stop-cli-file');
        await rootTurn.timeout(const Duration(seconds: 8));

        expect(
          adapter.lastUserByCall,
          isNot(contains('Queued with file')),
          reason: 'the stop never sends the waiting message itself',
        );
        expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
        final recovery = canonical('session.stop_draft_recovery');
        expect(recovery, hasLength(1));
        expect(recovery.single['recovery_reason'], 'daemon_restart');
        expect(recovery.single['claim_required'], isTrue);
        expect(recovery.single['item_count'], 1);
        expect(recovery.single['items'], isEmpty);
        expect(recovery.single, isNot(contains('claimed_by')));

        final outcome = runtime.pendingInputs.findUnacknowledgedForSession(
          sessionId,
        )!;
        expect(outcome.stopRequestId, 'stop-cli-file');
        expect(outcome.claimRequired, isTrue);
        expect(outcome.items.map((item) => item.text).toList(), [
          'Queued with file',
        ]);
        expect(outcome.items.single.source, 'queued');
        final attachment = outcome.items.single.attachments.single;
        expect(attachment.id, file.id);
        expect(attachment.safeName, 'cli-file.png');
        expect(attachment.mediaId, isNotEmpty);
        expect(
          runtime.workItems
              .findByRequestId(sessionId, 'req-cli-file')!
              .state,
          SessionWorkState.cancelled,
        );

        final claimed = runtime.pendingInputs.claimStopOutcome(
          sessionId: sessionId,
          stopRequestId: 'stop-cli-file',
          claimantId: 'claim-cli-file',
        )!;
        final claimedItems = (claimed.toPayload()['items'] as List)
            .cast<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
        expect(claimedItems.single['text'], 'Queued with file');
        expect(
          (claimedItems.single['attachments'] as List).single['attachment_id'],
          file.id,
        );
        expect(
          runtime.pendingInputs.acknowledgeStopOutcome(
            sessionId,
            'stop-cli-file',
            claimantId: 'claim-cli-file',
          ),
          isTrue,
        );
        expect(historyPayload().containsKey('stop_draft_recovery'), isFalse);
      },
    );

    test(
      'CLI stop restores an earlier queued message before a later steer',
      () async {
        final rootTurn = (await startGatedToolTurn('req-root-cli-mixed')).turn;
        await queueMessage(
          requestId: 'req-cli-queued',
          message: 'Queued first',
        );
        await orchestrator.handleEvent(
          steer('req-cli-steer', message: 'Steered second'),
        );
        expect(
          runtime.pendingInputs.find(sessionId, 'req-cli-steer')?.state,
          PendingSteerState.pending,
        );

        await cliStop('stop-cli-mixed');
        await rootTurn.timeout(const Duration(seconds: 8));
        registerInMemoryAuthManager();

        final reply = await sendStopRecoveryCommand(
          type: CanonicalEventTypes.sessionStopRecoveryClaim,
          payload: {
            'stop_request_id': 'stop-cli-mixed',
            'command_request_id': 'claim-cli-mixed',
          },
        );
        final items = reply.single['payload']['items'] as List;
        expect(items.map((item) => item['text']), [
          'Queued first',
          'Steered second',
        ]);
      },
    );

    test('CLI stop returns two queued messages in order', () async {
      final rootTurn = (await startGatedToolTurn('req-root-cli-two')).turn;
      final firstFile = await stageAttachment(
        admissionId: 'req-cli-two-1',
        fileName: 'first.png',
      );
      await queueMessage(
        requestId: 'req-cli-two-1',
        message: 'First queued',
        attachment: firstFile,
      );
      await queueMessage(
        requestId: 'req-cli-two-2',
        message: 'Second queued',
      );

      await cliStop('stop-cli-two');
      await rootTurn.timeout(const Duration(seconds: 8));

      for (final text in ['First queued', 'Second queued']) {
        expect(adapter.lastUserByCall, isNot(contains(text)));
      }
      final recovery = canonical('session.stop_draft_recovery');
      expect(recovery, hasLength(1));
      expect(recovery.single['claim_required'], isTrue);
      expect(recovery.single['item_count'], 2);
      expect(recovery.single['items'], isEmpty);

      final outcome = runtime.pendingInputs.findUnacknowledgedForSession(
        sessionId,
      )!;
      expect(outcome.items.map((item) => item.text).toList(), [
        'First queued',
        'Second queued',
      ]);
      expect(outcome.items.map((item) => item.source).toSet(), {'queued'});
      expect(
        outcome.items.first.attachments.single.id,
        firstFile.id,
      );
      expect(outcome.items.last.attachments, isEmpty);

      final claimed = runtime.pendingInputs.claimStopOutcome(
        sessionId: sessionId,
        stopRequestId: 'stop-cli-two',
        claimantId: 'claim-cli-two',
      )!;
      final claimedItems = (claimed.toPayload()['items'] as List)
          .cast<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      expect(claimedItems.map((item) => item['text']).toList(), [
        'First queued',
        'Second queued',
      ]);
      expect(
        runtime.pendingInputs.acknowledgeStopOutcome(
          sessionId,
          'stop-cli-two',
          claimantId: 'claim-cli-two',
        ),
        isTrue,
      );
    });

    test(
      'CLI stop returns pending and queued messages in order with their files',
      () async {
        final rootTurn = (await startGatedToolTurn('req-root-cli-pending')).turn;
        final pendingFile = await stageAttachment(
          admissionId: 'req-cli-pending',
          fileName: 'pending.png',
        );
        final queuedFile = await stageAttachment(
          admissionId: 'req-cli-queued',
          fileName: 'queued.png',
        );
        runtime.pendingInputs.insertPending(
          sessionId: sessionId,
          requestId: 'req-cli-pending',
          runId: 'run-gated-cli',
          generation: 1,
          text: 'Pending first',
          receivedAt: DateTime.utc(2026, 12, 1, 9),
          attachmentIds: [pendingFile.id],
        );
        await queueMessage(
          requestId: 'req-cli-queued',
          message: 'Queued second',
          attachment: queuedFile,
        );

        await cliStop('stop-cli-pending-queued');
        await rootTurn.timeout(const Duration(seconds: 8));

        final outcome = runtime.pendingInputs.findUnacknowledgedForSession(
          sessionId,
        )!;
        expect(outcome.items.map((item) => item.text).toList(), [
          'Pending first',
          'Queued second',
        ]);
        expect(outcome.items.map((item) => item.source).toList(), [
          'pending_steer',
          'queued',
        ]);
        expect(
          outcome.items.first.attachments.single.id,
          pendingFile.id,
        );
        expect(
          outcome.items.last.attachments.single.id,
          queuedFile.id,
        );
        expect(
          runtime.pendingInputs.find(sessionId, 'req-cli-pending')!.state,
          PendingSteerState.recovered,
        );
        expect(
          runtime
              .findAllWorkItems(sessionId)
              .firstWhere((item) => item.requestId == 'req-cli-queued')
              .state,
          SessionWorkState.cancelled,
        );
        expect(adapter.lastUserByCall, isNot(contains('Pending first')));
        expect(adapter.lastUserByCall, isNot(contains('Queued second')));
      },
    );

    test('two Clients claim an outside-stop recovery once', () async {
      final rootTurn = (await startGatedToolTurn('req-root-two-clients')).turn;
      final file = await stageAttachment(
        admissionId: 'req-two-clients',
        fileName: 'two-clients.png',
      );
      await queueMessage(
        requestId: 'req-two-clients',
        message: 'Claimed queued text',
        attachment: file,
      );
      await cliStop('stop-cli-two-clients');
      await rootTurn.timeout(const Duration(seconds: 8));
      registerInMemoryAuthManager();

      final firstClient = await sendStopRecoveryCommand(
        type: CanonicalEventTypes.sessionStopRecoveryClaim,
        payload: const {
          'stop_request_id': 'stop-cli-two-clients',
          'command_request_id': 'client-a-claim',
        },
      );
      final secondClient = await sendStopRecoveryCommand(
        type: CanonicalEventTypes.sessionStopRecoveryClaim,
        payload: const {
          'stop_request_id': 'stop-cli-two-clients',
          'command_request_id': 'client-b-claim',
        },
      );

      expect(firstClient, hasLength(1));
      expect(secondClient, isEmpty);
      final payload = Map<String, dynamic>.from(
        firstClient.single['payload'] as Map,
      );
      expect(payload['claim_required'], isFalse);
      expect(payload['claimed_by'], 'client-a-claim');
      final items = (payload['items'] as List)
          .cast<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      expect(items.single['text'], 'Claimed queued text');
      expect(
        (items.single['attachments'] as List).single['attachment_id'],
        file.id,
      );

      await sendStopRecoveryCommand(
        type: CanonicalEventTypes.sessionStopRecoveryAck,
        payload: const {
          'stop_request_id': 'stop-cli-two-clients',
          'claimant_id': 'client-b-claim',
        },
      );
      expect(
        runtime.pendingInputs
            .findStopOutcome('stop-cli-two-clients')!
            .isAcknowledged,
        isFalse,
      );
      await sendStopRecoveryCommand(
        type: CanonicalEventTypes.sessionStopRecoveryAck,
        payload: const {
          'stop_request_id': 'stop-cli-two-clients',
          'claimant_id': 'client-a-claim',
        },
      );
      expect(
        runtime.pendingInputs
            .findStopOutcome('stop-cli-two-clients')!
            .isAcknowledged,
        isTrue,
      );
      expect(
        runtime.pendingInputs.findUnacknowledgedForSession(sessionId),
        isNull,
      );
    });

    test(
      'a closed Client claims an outside-stop recovery after an Agent restart',
      () async {
        final rootTurn = (await startGatedToolTurn('req-root-restart-open')).turn;
        final file = await stageAttachment(
          admissionId: 'req-restart-open',
          fileName: 'restart-open.png',
        );
        await queueMessage(
          requestId: 'req-restart-open',
          message: 'Reopened queued text',
          attachment: file,
        );
        await cliStop('stop-cli-restart-open');
        await rootTurn.timeout(const Duration(seconds: 8));

        final restarted = PersistedRuntimeStateRepository.fromState(
          state,
          attachmentStore: attachmentStore,
        );
        expect(
          restarted.pendingInputs.reconcileAfterRestart(),
          isEmpty,
          reason: 'restart must not lose or duplicate the outside-stop outcome',
        );
        final history = SessionQueryHandler(
          sessionManager: sessions,
          bridge: _EnvelopeBridge(),
          persistedState: restarted,
        ).buildHistoryEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getSessionHistory,
            sessionId: sessionId,
            payload: const {'request_id': 'reopen-after-restart'},
          ),
        );
        final historyPayloadMap = Map<String, dynamic>.from(
          history['payload'] as Map,
        );
        final marker = Map<String, dynamic>.from(
          historyPayloadMap['stop_draft_recovery'] as Map,
        );
        expect(marker['stop_request_id'], 'stop-cli-restart-open');
        expect(marker['claim_required'], isTrue);
        expect(marker['item_count'], 1);
        expect(marker['items'], isEmpty);
        expect(marker, isNot(contains('claimed_by')));

        final claimed = restarted.pendingInputs.claimStopOutcome(
          sessionId: sessionId,
          stopRequestId: 'stop-cli-restart-open',
          claimantId: 'reopened-client-claim',
        )!;
        final claimedItem = Map<String, dynamic>.from(
          (claimed.toPayload()['items'] as List).single as Map,
        );
        expect(claimedItem['text'], 'Reopened queued text');
        expect(
          (claimedItem['attachments'] as List).single['attachment_id'],
          file.id,
        );
        expect(
          restarted.pendingInputs.claimStopOutcome(
            sessionId: sessionId,
            stopRequestId: 'stop-cli-restart-open',
            claimantId: 'other-client-claim',
          ),
          isNull,
        );
        expect(
          restarted.pendingInputs.acknowledgeStopOutcome(
            sessionId,
            'stop-cli-restart-open',
            claimantId: 'reopened-client-claim',
          ),
          isTrue,
        );
        final afterAck = SessionQueryHandler(
          sessionManager: sessions,
          bridge: _EnvelopeBridge(),
          persistedState: restarted,
        ).buildHistoryEnvelope(
          CanonicalEvent(
            type: CanonicalEventTypes.getSessionHistory,
            sessionId: sessionId,
            payload: const {'request_id': 'reopen-after-ack'},
          ),
        );
        expect(
          Map<String, dynamic>.from(afterAck['payload'] as Map)
              .containsKey('stop_draft_recovery'),
          isFalse,
        );
      },
    );

    test(
      "the app's own Stop keeps its owner-token recovery and never claims",
      () async {
        final rootTurn = (await startGatedToolTurn('req-root-app-stop')).turn;
        final file = await stageAttachment(
          admissionId: 'req-app-stop',
          fileName: 'app-stop.png',
        );
        await queueMessage(
          requestId: 'req-app-stop',
          message: 'App stop queued',
          attachment: file,
        );

        await orchestrator
            .handleEvent(
              GatewayEvent(
                sessionId: sessionId,
                platformId: 'app_client',
                type: 'stop',
                message: Message(role: MessageRole.user, content: ''),
                runId: 'stop-app-owner',
                metadata: {
                  'command': 'stop',
                  'payload': {
                    'session_id': sessionId,
                    'request_id': 'stop-app-owner',
                    'recovery_owner_token': 'owner-app-stop',
                  },
                },
              ),
            )
            .timeout(const Duration(seconds: 8));
        await rootTurn.timeout(const Duration(seconds: 8));

        final recovery = canonical('session.stop_draft_recovery');
        expect(recovery, hasLength(1));
        expect(recovery.single['recovery_reason'], 'user_stop');
        expect(recovery.single['claim_required'], isFalse);
        expect(recovery.single, isNot(contains('claimed_by')));
        expect(
          jsonEncode(recovery.single),
          isNot(contains('owner-app-stop')),
          reason: 'the owner token never leaves the daemon',
        );
        final items = (recovery.single['items'] as List)
            .cast<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
        expect(items.single['text'], 'App stop queued');
        expect(
          (items.single['attachments'] as List).single['attachment_id'],
          file.id,
        );

        expect(
          runtime.pendingInputs.claimStopOutcome(
            sessionId: sessionId,
            stopRequestId: 'stop-app-owner',
            claimantId: 'not-owner-claim',
          ),
          isNull,
          reason: 'the app Stop is not a claim-required recovery',
        );
        expect(
          orchestrator.acknowledgeStopRecovery(
            sessionId,
            'stop-app-owner',
            recoveryOwnerToken: 'wrong-owner',
          ),
          isFalse,
        );
        expect(
          orchestrator.acknowledgeStopRecovery(
            sessionId,
            'stop-app-owner',
            recoveryOwnerToken: 'owner-app-stop',
          ),
          isTrue,
        );
        expect(historyPayload().containsKey('stop_draft_recovery'), isFalse);
      },
    );

    for (final action in ['retry', 'edit']) {
      for (final shape in ['one_file', 'two']) {
        test(
          '$action replay returns ${shape == 'one_file' ? 'one queued message with its file' : 'two queued messages'} to the composer',
          () async {
            final earlier = await completeRootTurn(
              requestId: 'req-earlier-$action-$shape',
              message: 'Earlier $action $shape',
            );
            final prompt = 'Gated replay $action $shape';
            adapter.responseGates[prompt] = Completer<void>();
            final rootTurn = orchestrator
                .handleEvent(
                  think('req-gated-$action-$shape', message: prompt),
                )
                .catchError((Object _) {});
            await waitFor(
              () => adapter.responseGateEntered[prompt]?.isCompleted == true,
              reason: 'provider call gated',
            );
            final file = await stageAttachment(
              admissionId: 'req-$action-$shape-q1',
              fileName: '$action-$shape.png',
            );
            await queueMessage(
              requestId: 'req-$action-$shape-q1',
              message: 'First $action $shape',
              attachment: file,
            );
            if (shape == 'two') {
              await queueMessage(
                requestId: 'req-$action-$shape-q2',
                message: 'Second $action $shape',
              );
            }
            final queuedTexts = shape == 'one_file'
                ? ['First $action $shape']
                : ['First $action $shape', 'Second $action $shape'];
            final replacementText = action == 'edit'
                ? 'Edited $action $shape'
                : 'Earlier $action $shape';
            final commandRequestId = 'cmd-$action-$shape';
            final release = Future<void>.delayed(
              const Duration(milliseconds: 25),
              adapter.releaseResponseGates,
            );
            final result = await runReplayStopSource(
              commandRequestId: commandRequestId,
              target: earlier,
              action: action,
              message: action == 'edit' ? replacementText : null,
            );
            await release;
            expect(result['outcome'], 'accepted');
            await rootTurn.timeout(const Duration(seconds: 8));
            await waitFor(
              () =>
                  adapter.lastUserByCall.last == replacementText &&
                  !orchestrator.isSessionBusy(sessionId),
              reason: 'replacement turn ran',
            );
            for (final text in queuedTexts) {
              expect(
                adapter.lastUserByCall,
                isNot(contains(text)),
                reason: 'the recovered text never joins the replacement',
              );
            }

            final recovery = canonical('session.stop_draft_recovery');
            expect(recovery, hasLength(1));
            expect(recovery.single['recovery_reason'], 'daemon_restart');
            expect(recovery.single['claim_required'], isTrue);
            expect(recovery.single['item_count'], queuedTexts.length);
            expect(recovery.single['items'], isEmpty);
            final outcome = runtime.pendingInputs
                .findUnacknowledgedForSession(sessionId)!;
            expect(outcome.stopRequestId, commandRequestId);
            expect(
              outcome.items.map((item) => item.text).toList(),
              queuedTexts,
            );
            expect(
              outcome.items.map((item) => item.source).toSet(),
              {'queued'},
            );
            expect(outcome.items.first.attachments.single.id, file.id);

            final claimed = runtime.pendingInputs.claimStopOutcome(
              sessionId: sessionId,
              stopRequestId: commandRequestId,
              claimantId: 'claim-$action-$shape',
            );
            expect(claimed, isNotNull);
            expect(
              claimed!.items.map((item) => item.text).toList(),
              queuedTexts,
            );
            expect(
              runtime.pendingInputs.acknowledgeStopOutcome(
                sessionId,
                commandRequestId,
                claimantId: 'claim-$action-$shape',
              ),
              isTrue,
            );
          },
        );
      }
    }

    test('a waiting row without a live run can still be deleted once', () async {
      runtime.pendingInputs.insertPending(
        sessionId: sessionId,
        requestId: 'req-idle-waiting',
        runId: 'run-gone',
        generation: 2,
        text: 'Idle waiting text',
        receivedAt: DateTime.utc(2026, 12, 1, 10),
      );
      await orchestrator
          .cancelPendingSteer(
            sessionId: sessionId,
            targetRequestId: 'req-idle-waiting',
            commandRequestId: 'cmd-idle-waiting-delete',
          )
          .timeout(const Duration(seconds: 8));
      await waitFor(
        () => canonical(
          'session.pending_steer_cancel_result',
        ).any((result) => result['outcome'] == 'cancelled'),
        reason: 'waiting row cancelled without a live run',
      );
      expect(
        runtime.pendingInputs.find(sessionId, 'req-idle-waiting')!.state,
        PendingSteerState.cancelled,
      );
    });
  });
}

/// Minimal bridge so the history projection is read through the same payload
/// shape the local transport publishes.
class _EnvelopeBridge extends SanadProtocolBridge {
  @override
  Map<String, dynamic> buildAgentEventEnvelope(CanonicalEvent canonicalEvent) {
    return {
      'event': canonicalEvent.type,
      'payload': canonicalEvent.payload,
      'session_id': canonicalEvent.sessionId,
    };
  }
}
