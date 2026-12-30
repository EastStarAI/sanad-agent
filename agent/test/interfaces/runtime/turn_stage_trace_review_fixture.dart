// Test support for the PR #597 review acceptance tests.
//
// This file builds a real SessionRunOrchestrator/SessionManager/AgentRunner
// fixture with controlled clocks and fake MCP/plugin/DB hooks so each finding
// can be exercised through pre-existing entry points.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:mcp_client/mcp_client.dart' show Tool;
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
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
import 'package:sanad_agent/core/utils/turn_stage_trace.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';

const String reviewUserSentinel = 'SENTINEL_USER_MESSAGE_526_T2';
const String reviewPriorSentinel = 'SENTINEL_PRIOR_HISTORY_526_T2';
const String reviewInstructionSentinel = 'SENTINEL_WORKSPACE_CONTRACT_526_T2';
const String reviewSkillSentinel = 'SENTINEL_SKILL_DESCRIPTION_526_T2';
const String reviewMcpArgSentinel = 'SENTINEL_MCP_ARGUMENT_526_T2';
const String reviewMcpToolSentinel = 'SENTINEL_MCP_TOOL_DESCRIPTION_526_T2';
const String reviewAnswerSentinel = 'SENTINEL_ASSISTANT_ANSWER_526_T2';

class TurnTraceTestAdapter implements LLMAdapter {
  TurnTraceTestAdapter([this.answer = reviewAnswerSentinel])
    : traceSendBoundary = false;

  TurnTraceTestAdapter.withSendBoundary([this.answer = reviewAnswerSentinel])
    : traceSendBoundary = true;

  final String answer;
  final bool traceSendBoundary;
  int calls = 0;

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async => AgentResponse(
    message: Message(role: MessageRole.assistant, content: answer),
  );

  @override
  Stream<AgentResponse> generateStream(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    final checkpoint = traceSendBoundary
        ? AdapterSendCheckpoint.begin()
        : null;
    calls++;
    checkpoint?.finishBeforeSend();
    yield AgentResponse(
      message: Message(role: MessageRole.assistant, content: answer),
    );
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 1 << 20;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];
}

class TurnTraceFifoAdapter implements LLMAdapter {
  final Completer<void> firstCallStarted = Completer<void>();
  final Completer<void> releaseFirstCall = Completer<void>();
  int calls = 0;

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async => AgentResponse(
    message: Message(
      role: MessageRole.assistant,
      content: 'FIFO_RESPONSE_${calls++}',
    ),
  );

  @override
  Stream<AgentResponse> generateStream(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    final call = calls++;
    if (call == 0) {
      if (!firstCallStarted.isCompleted) firstCallStarted.complete();
      await releaseFirstCall.future;
      yield AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: 'FIFO_RESPONSE_0',
        ),
      );
      return;
    }
    yield AgentResponse(
      message: Message(role: MessageRole.assistant, content: 'FIFO_RESPONSE_1'),
    );
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 1 << 20;

  @override
  Future<List<ModelOption>> getAvailableModels() async => const [];
}

class TurnTraceTestMcpClient {
  TurnTraceTestMcpClient(this.serverName);
  final String serverName;
  bool disconnected = false;

  Future<List<Tool>> listTools() async => [
    Tool(
      name: 'echo_$serverName',
      description: '$reviewMcpToolSentinel $serverName',
      inputSchema: const {'type': 'object'},
    ),
  ];
}

class TurnTraceTestMcpManager extends McpRuntimeManager {
  TurnTraceTestMcpManager({required SanadSettingsStore settingsStore})
    : super(settingsStore: settingsStore);

  List<McpServerConfig> servers = const [];
  Duration connectDelay = const Duration(milliseconds: 20);
  void Function()? onConnect;
  int connectCalls = 0;

  /// Optional barrier held inside one MCP connect before the client is built.
  Future<void> Function()? beforeConnect;

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async =>
      servers;

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    await beforeConnect?.call();
    connectCalls++;
    onConnect?.call();
    if (connectDelay > Duration.zero) {
      await Future<void>.delayed(connectDelay);
    }
    return (client: TurnTraceTestMcpClient(config.name), error: null);
  }

  @override
  Future<void> disconnectClient(dynamic client) async {
    if (client is TurnTraceTestMcpClient) {
      client.disconnected = true;
    }
  }
}

class ControlledPluginManager extends PluginManager {
  ControlledPluginManager({this.onNotify});

  void Function()? onNotify;

  @override
  Future<void> notifyMessage(Message message) {
    onNotify?.call();
    return super.notifyMessage(message);
  }
}

class ControlledAgentStateDatabase extends AgentStateDatabase {
  ControlledAgentStateDatabase(super.path) : super.atPath();

  void Function()? onTraceTransaction;

  /// Count of outer SQLite transactions entered through this database.
  int topLevelTransactions = 0;
  int _transactionDepth = 0;

  @override
  T transaction<T>(T Function(AgentStateTransaction transaction) action) {
    if (TurnStageTrace.current != null) {
      onTraceTransaction?.call();
    }
    if (_transactionDepth == 0) topLevelTransactions++;
    _transactionDepth++;
    try {
      return super.transaction(action);
    } finally {
      _transactionDepth--;
    }
  }
}

class ControlledPersistedRuntimeStateRepository
    extends PersistedRuntimeStateRepository {
  ControlledPersistedRuntimeStateRepository(super.state) : super.fromState();

  void Function()? onAdmissionLookup;
  void Function()? onEnqueue;
  void Function()? onClaim;

  @override
  SessionWorkItem? findActiveWorkItem(String sessionId) {
    onAdmissionLookup?.call();
    return super.findActiveWorkItem(sessionId);
  }

  @override
  SessionWorkItem? claimNextQueuedWorkItem(
    String sessionId, {
    SessionWorkState toState = SessionWorkState.running,
    String? expectedWorkItemId,
  }) {
    onClaim?.call();
    return super.claimNextQueuedWorkItem(
      sessionId,
      toState: toState,
      expectedWorkItemId: expectedWorkItemId,
    );
  }

  @override
  SessionWorkItem admitWorkItem({
    required String workItemId,
    required String sessionId,
    String? requestId,
    String? providerInstanceId,
    String? modelId,
    String? workspaceId,
    Map<String, dynamic> payload = const {},
    int attempt = 0,
    void Function(AgentStateTransaction transaction, SessionWorkItem item)?
    onAdmittedRunning,
  }) {
    onEnqueue?.call();
    return super.admitWorkItem(
      workItemId: workItemId,
      sessionId: sessionId,
      requestId: requestId,
      providerInstanceId: providerInstanceId,
      modelId: modelId,
      workspaceId: workspaceId,
      payload: payload,
      attempt: attempt,
      onAdmittedRunning: onAdmittedRunning,
    );
  }
}

class TurnTraceTestLogCapture {
  TurnTraceTestLogCapture({Level level = Level.ALL}) {
    _previousLevel = Logger.root.level;
    Logger.root.level = level;
    _subscription = Logger.root.onRecord.listen((record) {
      if (record.loggerName == 'TurnStageTrace') {
        records.add(record);
      }
    });
  }

  final List<LogRecord> records = [];
  late final Level _previousLevel;
  late final StreamSubscription<LogRecord> _subscription;

  Future<void> dispose() async {
    await _subscription.cancel();
    Logger.root.level = _previousLevel;
  }

  List<String> get lines => records.map((record) => record.message).toList();
}

class TurnTraceTestHarness {
  TurnTraceTestHarness._({
    required this.tempDir,
    required this.workspaceDir,
    required this.state,
    required this.runtime,
    required this.controlledRuntime,
    required this.controlledDb,
    required this.sessions,
    required this.config,
    required this.workspace,
    required this.workspaceId,
    required this.mcpManager,
    required this.attachmentStore,
    required this.pluginManager,
    required this.adapter,
    required this.orchestrator,
    required this.sessionId,
  });

  final Directory tempDir;
  final Directory workspaceDir;
  final AgentStateDatabase state;
  final PersistedRuntimeStateRepository runtime;
  final ControlledPersistedRuntimeStateRepository? controlledRuntime;
  final ControlledAgentStateDatabase? controlledDb;
  final SessionManager sessions;
  final Config config;
  final LocalWorkspaceRuntimeService workspace;
  final String workspaceId;
  final TurnTraceTestMcpManager mcpManager;
  final AttachmentStore? attachmentStore;
  final PluginManager pluginManager;
  final LLMAdapter adapter;
  final SessionRunOrchestrator orchestrator;
  final String sessionId;
  bool _disposed = false;

  static Future<TurnTraceTestHarness> create({
    String prefix = 'trace_review_',
    bool traceEnabled = false,
    String? persistedEnv,
    int mcpServerCount = 2,
    Duration mcpDelay = const Duration(milliseconds: 20),
    bool controlled = false,
    bool registerAttachment = false,
    bool includeWorkspaceFiles = true,
    LLMAdapter? adapter,
    PluginManager? pluginManager,
    List<Message>? initialMessages,
    Future<void> Function()? mcpGate,
  }) async {
    final tempDir = Directory.systemTemp.createTempSync(prefix);
    final workspaceDir = Directory('${tempDir.path}/workspace')
      ..createSync(recursive: true);
    Directory('${tempDir.path}/memories').createSync(recursive: true);
    if (includeWorkspaceFiles) {
      File(
        '${workspaceDir.path}/AGENTS.md',
      ).writeAsStringSync('$reviewInstructionSentinel instructions');
      Directory(
        '${workspaceDir.path}/.sanad/skills/review',
      ).createSync(recursive: true);
      File(
        '${workspaceDir.path}/.sanad/skills/review/SKILL.md',
      ).writeAsStringSync('''---
name: review
description: $reviewSkillSentinel
---
Use the review skill.''');
    }

    setSanadHomeOverride(tempDir.path);
    await getIt.reset();
    SessionManager.resetForTesting();
    getIt.allowReassignment = true;

    final state = controlled
        ? ControlledAgentStateDatabase(tempDir.path)
        : AgentStateDatabase.atPath(tempDir.path);
    final controlledDb = state is ControlledAgentStateDatabase ? state : null;
    getIt.registerSingleton<AgentStateDatabase>(state);

    final persisted = controlled
        ? ControlledPersistedRuntimeStateRepository(state)
        : PersistedRuntimeStateRepository.fromState(state);
    final controlledRuntime = persisted is ControlledPersistedRuntimeStateRepository
        ? persisted
        : null;
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);

    final providerRepo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(providerRepo);
    providerRepo.createInstance(
      ProviderInstance(
        id: 'inst-trace',
        templateId: kCustomProviderTemplateId,
        displayName: 'Trace provider',
        protocol: ProviderProtocol.openaiCompatible,
        authMethod: ProviderAuthMethod.apiKey,
        defaultModel: 'trace-model',
        status: InstanceStatus.ready,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );

    AttachmentStore? attachmentStore;
    if (registerAttachment) {
      attachmentStore = AttachmentStore(state, stateHome: tempDir.path);
      await attachmentStore.initialize();
      getIt.registerSingleton<AttachmentStore>(attachmentStore);
    }

    final sessions = SessionManager();
    getIt.registerSingleton<SessionManager>(sessions);
    if (persistedEnv != null) {
      File('${tempDir.path}/.env').writeAsStringSync(persistedEnv);
    }
    final config = Config(
      environment: {
        'SANAD_HOME': tempDir.path,
        if (traceEnabled) 'TURN_STAGE_TRACE': 'true',
      },
    );
    getIt.registerSingleton<Config>(config);
    getIt.registerSingleton<RuntimeRecoveryService>(
      RuntimeRecoveryService(providerRepo, ProviderRateLimiter())
        ..attachPersistedState(persisted),
    );

    final workspace = LocalWorkspaceRuntimeService(
      sanadHomePath: tempDir.path,
      currentWorkingDirectory: workspaceDir.path,
    );
    getIt.registerSingleton<LocalWorkspaceRuntimeService>(workspace);
    final created = await workspace.createWorkspace(path: workspaceDir.path);
    final workspaceId = created['id'] as String;

    final mcpManager = TurnTraceTestMcpManager(
      settingsStore: SanadSettingsStore(homeDirectoryPath: tempDir.path),
    );
    mcpManager.connectDelay = mcpDelay;
    mcpManager.beforeConnect = mcpGate;
    mcpManager.servers = List<McpServerConfig>.generate(
      mcpServerCount,
      (index) => McpServerConfig(
        name: 'server_${index.toString().padLeft(3, '0')}',
        enabled: true,
        command: 'node',
        args: index == 0 ? const [reviewMcpArgSentinel] : const [],
        transport: McpTransportType.stdio,
        authType: McpAuthType.none,
      ),
      growable: false,
    );
    final catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: workspace,
      mcpRuntimeManager: mcpManager,
    );
    getIt.registerSingleton<LocalRuntimeCatalog>(catalog);
    getIt.registerSingleton<LocalRuntimeOrchestrator>(
      LocalRuntimeOrchestrator(workspace, catalog),
    );

    final resolvedAdapter = adapter ?? TurnTraceTestAdapter();
    final resolvedPluginManager = pluginManager ?? PluginManager();
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (runnerSessionId, _) => AgentRunner(
        resolvedAdapter,
        ToolsRegistry(),
        sessions,
        pluginManager: resolvedPluginManager,
        existingSessionId: runnerSessionId,
      ),
    );
    final orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);

    final sessionId = sessions
        .createSession('trace-model', providerId: 'inst-trace')
        .sessionId;
    sessions.db.replaceMessages(
      sessionId,
      initialMessages ??
          [Message(role: MessageRole.user, content: reviewPriorSentinel)],
    );

    return TurnTraceTestHarness._(
      tempDir: tempDir,
      workspaceDir: workspaceDir,
      state: state,
      runtime: persisted,
      controlledRuntime: controlledRuntime,
      controlledDb: controlledDb,
      sessions: sessions,
      config: config,
      workspace: workspace,
      workspaceId: workspaceId,
      mcpManager: mcpManager,
      attachmentStore: attachmentStore,
      pluginManager: resolvedPluginManager,
      adapter: resolvedAdapter,
      orchestrator: orchestrator,
      sessionId: sessionId,
    );
  }

  GatewayEvent buildEvent({
    required String requestId,
    String message = reviewUserSentinel,
    String? runId,
    Map<String, dynamic> turnMetadata = const {},
    Map<String, dynamic> eventMetadata = const {},
    MessageDeliveryIntent deliveryIntent = MessageDeliveryIntent.auto,
    String type = 'message',
  }) {
    return GatewayEvent(
      sessionId: sessionId,
      platformId: 'test-platform',
      type: type,
      message: Message(role: MessageRole.user, content: message),
      runId: runId ?? 'run-$requestId',
      turnRequest: AgentTurnRequest(
        sessionId: sessionId,
        message: message,
        workspaceId: workspaceId,
        providerInstanceId: 'inst-trace',
        model: 'trace-model',
        requestId: requestId,
        deliveryIntent: deliveryIntent,
        metadata: {...turnMetadata},
      ),
      metadata: {
        'command': type,
        'payload': {
          'session_id': sessionId,
          'request_id': requestId,
          'message': message,
          ...eventMetadata,
        },
      },
    );
  }

  Future<String> stageAttachment({
    required String requestId,
    required String fileName,
    required String content,
  }) async {
    final store = attachmentStore;
    if (store == null) {
      throw StateError('AttachmentStore was not registered.');
    }
    final upload = await store.create(fileName: fileName);
    await store.write(upload, utf8.encode(content));
    final attachment = await store.commit(
      upload,
      sessionId: sessionId,
      admissionId: requestId,
    );
    return attachment.id;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    SessionManager.resetForTesting();
    state.dispose();
    await getIt.reset();
    setSanadHomeOverride(null);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }
}
