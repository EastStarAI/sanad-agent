/// Task 1004 (card 680): a command the model started in the foreground and the
/// user moved to the background must leave the session in the same admission
/// state as a command the model started in the background from the start.
///
/// These drive the real `SessionRunOrchestrator`, `SessionTurnExecutor`,
/// `AgentRunner`, `ToolBackgroundRegistry` and SQLite-backed durable state with
/// a scripted adapter and a real background-capable tool, so the difference is
/// observed on the live path, not on a mock.
library;

import 'dart:async';
import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

/// A background-capable command that keeps running until the test releases it.
class _GatedCommandTool extends BaseTool {
  @override
  ToolSchema get schema => ToolSchema(
    name: 'long_command',
    description: 'runs a long command',
    parameters: {},
  );

  @override
  bool get backgroundCapable => true;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    if (!started.isCompleted) started.complete();
    final scope = context?.cancellationScope;
    await Future.any<void>([
      release.future,
      if (scope != null) scope.whenCancelled,
    ]);
    if (scope != null && !scope.isPublicationOpen) {
      return ToolExecutionResult.text('cancelled while running', isError: true);
    }
    return ToolExecutionResult.text('long command done');
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;

  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();
}

class _ScriptedAdapter implements LLMAdapter {
  final List<List<Message>> providerRequests = [];
  int calls = 0;

  /// Runs inside the provider call that answers a tool result.
  void Function()? onAfterTool;

  /// Pauses the provider call that answers a tool result.
  Completer<void>? holdAfterTool;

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
    final lastNonSystem = history.lastWhere(
      (message) => message.role != MessageRole.system,
      orElse: () => Message(role: MessageRole.user, content: ''),
    );
    if (lastNonSystem.role == MessageRole.tool) {
      onAfterTool?.call();
      final hold = holdAfterTool;
      if (hold != null) await hold.future;
      return AgentResponse(
        message: Message(role: MessageRole.assistant, content: 'first answer'),
      );
    }
    final lastUser =
        history.reversed
            .firstWhere(
              (message) => message.role == MessageRole.user,
              orElse: () => Message(role: MessageRole.user, content: ''),
            )
            .content ??
        '';
    if (lastUser == 'run tool in background') {
      return AgentResponse(
        isToolCall: true,
        message: Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(
              id: 'call-long',
              name: 'long_command',
              arguments: const {'background': true},
            ),
          ],
        ),
      );
    }
    if (lastUser == 'run tool in foreground') {
      return AgentResponse(
        isToolCall: true,
        message: Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(
              id: 'call-long',
              name: 'long_command',
              arguments: const {},
            ),
          ],
        ),
      );
    }
    if (lastUser == 'second question') {
      return AgentResponse(
        message: Message(role: MessageRole.assistant, content: 'second answer'),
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

void main() {
  const providerId = 'inst-1004';
  const modelId = 'model-1004';
  const sessionId = 's-1004';

  late Directory tempDir;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late _ScriptedAdapter adapter;
  late _GatedCommandTool tool;
  late ToolBackgroundRegistry registry;
  late SessionRunOrchestrator orchestrator;
  late StreamSubscription<GatewayResponse> responseSub;
  late List<GatewayResponse> responses;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('task1004_');
    Directory('${tempDir.path}/memories').createSync(recursive: true);
    setSanadHomeOverride(tempDir.path);
    await getIt.reset();
    SessionManager.resetForTesting();
    getIt.allowReassignment = true;

    state = AgentStateDatabase.inMemory();
    getIt.registerSingleton<AgentStateDatabase>(state);
    final attachmentStore = AttachmentStore(state, stateHome: tempDir.path);
    await attachmentStore.initialize();
    getIt.registerSingleton<AttachmentStore>(attachmentStore);
    runtime = PersistedRuntimeStateRepository.fromState(
      state,
      attachmentStore: attachmentStore,
    );
    getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
    final providerRepo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(providerRepo);
    providerRepo.createInstance(
      ProviderInstance(
        id: providerId,
        templateId: kCustomProviderTemplateId,
        displayName: 'Task 1004 provider',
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
      RuntimeRecoveryService(providerRepo, ProviderRateLimiter())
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
    tool = _GatedCommandTool();
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (runnerSessionId, _) => AgentRunner(
        adapter,
        ToolsRegistry()..registerTool(tool),
        sessions,
        existingSessionId: runnerSessionId,
        attachmentStore: attachmentStore,
      ),
    );
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    registry = ToolBackgroundRegistry(
      repository: runtime.backgroundTasks,
      busySessions: orchestrator.busySessions,
    );
    getIt.registerSingleton<ToolBackgroundRegistry>(registry);
    responses = [];
    responseSub = orchestrator.responses.listen(responses.add);

    final now = DateTime.utc(2026, 12, 30);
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

  GatewayEvent message(
    String requestId,
    String text, {
    MessageDeliveryIntent intent = MessageDeliveryIntent.auto,
  }) => GatewayEvent(
    sessionId: sessionId,
    platformId: 'client',
    type: 'think',
    message: Message(role: MessageRole.user, content: text),
    runId: requestId,
    turnRequest: AgentTurnRequest(
      sessionId: sessionId,
      message: text,
      providerInstanceId: providerId,
      model: modelId,
      requestId: requestId,
      deliveryIntent: intent,
    ),
    metadata: {
      'command': 'think',
      'payload': {
        'session_id': sessionId,
        'request_id': requestId,
        'message': text,
      },
    },
  );

  Future<void> waitFor(bool Function() condition, {String? reason}) async {
    for (var i = 0; i < 800; i++) {
      if (condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
  }

  List<String> classifications() => [
    for (final response in responses)
      if (response.message.metadata?['canonical_event_type'] ==
          'session.message_classified')
        (response.message.metadata!['canonical_payload']
                as Map)['classification']
            .toString(),
  ];

  /// Starts a turn whose foreground command blocks and returns the admission
  /// future, which settles only when that turn ends.
  Future<void> runForegroundTurn(
    String requestId,
    String text, {
    required Future<void> Function(Future<void> turn) whileRunning,
  }) async {
    final turn = orchestrator.handleEvent(message(requestId, text));
    await waitFor(
      () => tool.started.isCompleted,
      reason: 'the command to start in the foreground',
    );
    await whileRunning(turn);
    await turn;
  }

  /// Waits until the turn that owned [requestId] has fully retired.
  Future<void> waitForTurnRetired() => waitFor(
    () =>
        runtime.findActiveWorkItem(sessionId) == null &&
        orchestrator.activeRunnerFor(sessionId) == null,
    reason: 'the turn to retire while its command still runs',
  );

  test(
    'a command started in the background leaves the session free after the turn',
    () async {
      await orchestrator.handleEvent(
        message('req-bg', 'run tool in background'),
      );
      await waitFor(
        () => adapter.providerRequests.length >= 2,
        reason: 'the turn to continue past the background start',
      );
      await waitForTurnRetired();

      expect(orchestrator.isSessionBusy(sessionId), isFalse);
      expect(
        registry.hasRunningTasksFor(sessionId),
        isTrue,
        reason: 'the queue is free (card 680) but the command still runs',
      );
      expect(tool.release.isCompleted, isFalse);

      await orchestrator.handleEvent(message('req-next', 'second question'));
      await waitFor(
        () => adapter.calls >= 3,
        reason: 'the idle session to start the next turn at once',
      );
      expect(classifications(), contains('think'));
      expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
      tool.release.complete();
    },
  );

  test(
    'a command moved from the foreground to the background leaves the session '
    'free after the turn, exactly like a background start',
    () async {
      await runForegroundTurn(
        'req-moved',
        'run tool in foreground',
        whileRunning: (turn) async {
          expect(orchestrator.isSessionBusy(sessionId), isTrue);

          // The user's "Send to background" button on the tool row.
          expect(registry.requestMove(sessionId, 'call-long'), isTrue);
          await waitFor(
            () => adapter.providerRequests.length >= 2,
            reason: 'the turn to continue past the move',
          );
          // The command is still running in the background.
          expect(tool.release.isCompleted, isFalse);
          expect(
            registry.taskForToolCall(sessionId, 'call-long')?.isMoved,
            isTrue,
          );
          await waitForTurnRetired();

          expect(
            orchestrator.isSessionBusy(sessionId),
            isFalse,
            reason:
                'a moved command must not keep the session busy after its '
                'turn ended, the same as a command started in the background',
          );

          await orchestrator.handleEvent(
            message('req-next', 'second question'),
          );
          await waitFor(
            () => adapter.calls >= 3,
            reason: 'the idle session to start the next turn at once',
          );
          expect(classifications(), contains('think'));
          expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
          tool.release.complete();
        },
      );
    },
  );

  test(
    'a move drains already queued messages once and in FIFO order',
    () async {
      const queued = ['first queued', 'second queued'];
      await runForegroundTurn(
        'req-moved',
        'run tool in foreground',
        whileRunning: (_) async {
          for (var i = 0; i < queued.length; i++) {
            await orchestrator.handleEvent(
              message(
                'req-queued-$i',
                queued[i],
                intent: MessageDeliveryIntent.queue,
              ),
            );
          }
          expect(
            orchestrator
                .getQueuedEvents(sessionId)
                .map((event) => event.message.content),
            queued,
          );
          expect(registry.requestMove(sessionId, 'call-long'), isTrue);
        },
      );
      await waitFor(
        () =>
            adapter.providerRequests.length >= 4 &&
            !orchestrator.isSessionBusy(sessionId),
        reason: 'both queued messages to finish before the command does',
      );
      expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
      expect(tool.release.isCompleted, isFalse);
      expect(
        adapter.providerRequests
            .skip(2)
            .map(
              (history) => history
                  .lastWhere((entry) => entry.role == MessageRole.user)
                  .content,
            ),
        queued,
      );
      tool.release.complete();
    },
  );

  test(
    'a message sent while the moved command still runs and the turn continues '
    'steers the turn',
    () async {
      final hold = Completer<void>();
      adapter.holdAfterTool = hold;
      await runForegroundTurn(
        'req-moved',
        'run tool in foreground',
        whileRunning: (_) async {
          expect(registry.requestMove(sessionId, 'call-long'), isTrue);
          await waitFor(
            () => adapter.providerRequests.length >= 2,
            reason: 'the turn to continue past the move',
          );

          await orchestrator.handleEvent(
            message('req-steer', 'steer question'),
          );
          await waitFor(
            () => classifications().contains('steer'),
            reason: 'the message to steer the running turn',
          );
          expect(orchestrator.getQueuedEvents(sessionId), isEmpty);

          hold.complete();
          await waitForTurnRetired();
          tool.release.complete();
        },
      );
    },
  );
}
