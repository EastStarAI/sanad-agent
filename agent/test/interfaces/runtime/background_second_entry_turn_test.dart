/// Plan 252cd repair: the background second entry is a real turn, and a
/// running turn only takes it at a safe point.
///
/// These drive the real `SessionRunOrchestrator`, `SessionTurnExecutor`, and
/// `AgentRunner` with a scripted adapter and a real tool, so the wake and the
/// running-turn delivery are exercised end to end instead of mocked.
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
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_http_exception.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/evolution/attachments/attachment_store.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/background_result_delivery.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/resume_suspended_result.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

/// A foreground tool that settles a background task while it is executing.
class _SettlingTool extends BaseTool {
  _SettlingTool(this.onExecute, {this.release});

  final void Function() onExecute;

  /// When set, the call blocks until the test releases it or the run cancels.
  final Completer<void>? release;
  final Completer<void> started = Completer<void>();

  @override
  ToolSchema get schema =>
      ToolSchema(name: 'settling_tool', description: 'settles', parameters: {});

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    onExecute();
    if (!started.isCompleted) started.complete();
    final gate = release;
    if (gate != null) {
      final scope = context?.cancellationScope;
      await Future.any<void>([
        gate.future,
        if (scope != null) scope.whenCancelled,
      ]);
      if (scope != null && !scope.isPublicationOpen) {
        return ToolExecutionResult.text('cancelled while running', isError: true);
      }
    }
    return ToolExecutionResult.text('tool result');
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

class _ScriptedAdapter implements LLMAdapter {
  final List<List<Message>> providerRequests = [];
  final List<String> answers = [];
  final List<LlmHttpException> streamFailures = [];

  /// Runs before a response is produced, during the provider call.
  void Function(int call, List<Message> history)? onGenerate;

  /// Runs inside each context-limit lookup.
  void Function()? onContextLimit;

  int calls = 0;
  int toolCallsIssued = 0;

  @override
  Future<int> getContextLimit([String? modelOverride]) async {
    onContextLimit?.call();
    return 4096;
  }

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
    onGenerate?.call(calls, history);
    final lastUser = history.reversed
        .firstWhere(
          (message) => message.role == MessageRole.user,
          orElse: () => Message(role: MessageRole.user, content: ''),
        )
        .content ??
        '';
    if (lastUser == 'Use settling tool' && toolCallsIssued++ == 0) {
      return AgentResponse(
        isToolCall: true,
        message: Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(id: 'settling-call-1', name: 'settling_tool', arguments: {}),
          ],
        ),
      );
    }
    final answer = lastUser.contains(MessageHistoryIdentity.machineEntryOpen) ||
            lastUser.contains('Background task')
        ? 'background result handled'
        : lastUser == 'next question'
        ? 'next answer'
        : 'first answer';
    answers.add(answer);
    return AgentResponse(
      message: Message(role: MessageRole.assistant, content: answer),
    );
  }

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    if (streamFailures.isNotEmpty) throw streamFailures.removeAt(0);
    yield await generateResponse(
      history,
      tools: tools,
      modelOverride: modelOverride,
      options: options,
    );
  }
}

Future<T> _direct<T>(String sessionId, Future<T> Function() action) =>
    action();

void main() {
  const providerId = 'inst-second-entry';
  const modelId = 'second-entry-model';
  const sessionId = 's-second-entry';

  late Directory tempDir;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late ProviderInstanceRepository providerRepo;
  late RuntimeRecoveryService recovery;
  late _ScriptedAdapter adapter;
  late SessionRunOrchestrator orchestrator;
  late StreamSubscription<GatewayResponse> responseSub;
  late List<GatewayResponse> responses;
  late _SettlingTool settlingTool;
  late List<CanonicalEvent> published;
  BackgroundResultDeliveryService? delivery;

  BackgroundToolTask task(String taskId) => BackgroundToolTask(
    taskId: taskId,
    sessionId: sessionId,
    toolCallId: 'call-$taskId',
    toolName: 'shell',
    runId: 'run-1',
    generation: 1,
    cancellationScope: RunCancellationScope(
      sessionId: sessionId,
      runId: 'run-1',
      workItemId: 'work-1',
      generation: 1,
    ),
    startedAt: DateTime.utc(2026, 12, 23),
    arguments: const {'command': 'echo hi'},
  );

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('second_entry_');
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
    providerRepo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(providerRepo);
    providerRepo.createInstance(
      ProviderInstance(
        id: providerId,
        templateId: kCustomProviderTemplateId,
        displayName: 'Second entry provider',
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
    recovery = RuntimeRecoveryService(providerRepo, ProviderRateLimiter())
      ..attachPersistedState(runtime);
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);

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
    settlingTool = _SettlingTool(
      () => delivery?.onTaskSettled(
        task('task-1'),
        ToolExecutionResult.text('server ready'),
        BackgroundToolTaskStatus.done,
      ),
    );
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (runnerSessionId, _) => AgentRunner(
        adapter,
        ToolsRegistry()..registerTool(settlingTool),
        sessions,
        existingSessionId: runnerSessionId,
        attachmentStore: attachmentStore,
      ),
    );
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    responses = [];
    published = [];
    responseSub = orchestrator.responses.listen(responses.add);

    final now = DateTime.utc(2026, 12, 23);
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

  void insertTask(
    String taskId, {
    BackgroundToolTaskStatus status = BackgroundToolTaskStatus.done,
  }) {
    runtime.backgroundTasks.insertTask(
      BackgroundToolTaskRecord(
        taskId: taskId,
        sessionId: sessionId,
        toolCallId: 'call-$taskId',
        toolName: 'shell',
        runId: 'run-1',
        generation: 1,
        status: status,
        movedAt: DateTime.utc(2026, 12, 23),
        createdAt: DateTime.utc(2026, 12, 23),
        updatedAt: DateTime.utc(2026, 12, 23),
      ),
    );
  }

  BackgroundResultDeliveryService deliveryFor({bool wake = false}) =>
      BackgroundResultDeliveryService(
        repository: () => runtime.backgroundTasks,
        serializeOperation: _direct,
        runnerFor: (_) => getIt<AgentRunner>(param1: sessionId),
        activeRunnerFor: orchestrator.activeRunnerFor,
    isSessionBusy: (_) => orchestrator.isSessionBusy(sessionId),
    isCompacting: (_) => orchestrator.isSessionCompacting(sessionId),
    hasQueued: (_) => orchestrator.hasQueuedEvents(sessionId),
    drainQueue: orchestrator.drainNextQueuedEvent,
    startWake: wake
        ? orchestrator.startBackgroundWake
        : (_, _, _) async => fail('an active turn must not start a wake'),
    retryAfterCompaction: (_, _) {},
    publishFamilyEvent: published.add,
  );

  AgentTurnRequest request(String requestId, String message) =>
      AgentTurnRequest(
        sessionId: sessionId,
        message: message,
        providerInstanceId: providerId,
        model: modelId,
        requestId: requestId,
      );

  GatewayEvent think(String requestId, String message) => GatewayEvent(
    sessionId: sessionId,
    platformId: 'cli_client',
    type: 'think',
    message: Message(role: MessageRole.user, content: message),
    runId: requestId,
    turnRequest: request(requestId, message),
    metadata: {
      'command': 'think',
      'payload': {
        'session_id': sessionId,
        'request_id': requestId,
        'message': message,
      },
    },
  );

  GatewayEvent steer(String requestId, String message) => GatewayEvent(
    sessionId: sessionId,
    platformId: 'cli_client',
    type: 'steer',
    message: Message(role: MessageRole.user, content: message),
    runId: requestId,
    turnRequest: request(requestId, message),
    metadata: {
      'command': 'steer',
      'payload': {
        'session_id': sessionId,
        'request_id': requestId,
        'message': message,
      },
    },
  );

  bool isMachine(Message message) =>
      message.metadata?['message_id'] == 'background:task-1';

  List<MessageRole> rolesOf(List<Message> request) => [
    for (final message in request)
      if (message.role != MessageRole.system) message.role,
  ];

  Future<void> waitFor(bool Function() condition, {String? reason}) async {
    for (var i = 0; i < 600; i++) {
      if (condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
  }

  RuntimeRecoveryService manualRecovery(List<_ManualTimer> timers) =>
      RuntimeRecoveryService(
        providerRepo,
        ProviderRateLimiter(),
        scheduleTimer: (delay, callback) {
          final timer = _ManualTimer(delay, callback);
          timers.add(timer);
          return timer;
        },
      )..attachPersistedState(runtime);

  Future<void> rebindOrchestrator({
    required RuntimeRecoveryService nextRecovery,
    bool restore = false,
  }) async {
    await responseSub.cancel();
    orchestrator.dispose();
    getIt.unregister<SessionRunOrchestrator>();
    getIt.unregister<RuntimeRecoveryService>();
    recovery = nextRecovery;
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    responses = [];
    responseSub = orchestrator.responses.listen(responses.add);
    if (restore) await orchestrator.restorePersistedState();
  }

  List<Message> machineRows() =>
      sessions.getMessages(sessionId).where(isMachine).toList();

  List<CanonicalEvent> backgroundEvents() => published
      .where((event) => event.type == CanonicalEventTypes.backgroundResult)
      .toList();

  void expectOneOwedRowDelivered() {
    final rows = machineRows();
    expect(rows, hasLength(1));
    expect(rows.single.metadata?['message_id'], 'background:task-1');
    expect(backgroundEvents(), hasLength(1));
    final record = runtime.backgroundTasks.findTask('task-1')!;
    expect(record.status, BackgroundToolTaskStatus.delivered);
    expect(record.resultMessageId, 'background:task-1');
  }

  test(
    'an idle wake runs a real provider turn for the finished result',
    () async {
      insertTask('task-1');
      delivery = deliveryFor(wake: true);
      delivery!.onTaskSettled(
        task('task-1'),
        ToolExecutionResult.text('server ready'),
        BackgroundToolTaskStatus.done,
      );
      await delivery!.retry(sessionId);

      expect(adapter.providerRequests, hasLength(1));
      final wakeRequest = adapter.providerRequests.single;
      expect(wakeRequest.last.role, MessageRole.user);
      expect(wakeRequest.last.content, contains('server ready'));
      expect(
        wakeRequest.last.content,
        contains(MessageHistoryIdentity.machineEntryOpen),
      );
      expect(
        responses
            .where(
              (response) =>
                  response.isComplete &&
                  response.message.role == MessageRole.assistant &&
                  response.message.content == 'background result handled',
            )
            .length,
        1,
      );

      await orchestrator.handleEvent(think('req-next', 'next question'));
      await waitFor(
        () => adapter.providerRequests.length == 2,
        reason: 'the wake session accepts the next user message',
      );
      final nextRequest = adapter.providerRequests[1];
      expect(nextRequest.last.content, 'next question');
      expect(
        nextRequest.where((message) => message.content == 'background result handled'),
        hasLength(1),
      );
    },
  );

  test('the next user request reads one idle stop before its question', () async {
    insertTask('task-1', status: BackgroundToolTaskStatus.cancelled);
    final stopped = task('task-1');
    await stopped.cancellationScope.cancel(
      reason: RunCancellationReason.userStop,
    );
    delivery = deliveryFor(wake: true);
    delivery!.onTaskSettled(
      stopped,
      ToolExecutionResult.text('Stopped on request.', isError: true),
      BackgroundToolTaskStatus.cancelled,
    );
    await delivery!.retry(sessionId);
    expect(adapter.providerRequests, isEmpty);
    expectOneOwedRowDelivered();

    await orchestrator.handleEvent(think('req-next', 'next question'));
    await waitFor(() => adapter.providerRequests.isNotEmpty);
    final request = adapter.providerRequests.single;
    const stopText = 'task-1 cancelled by the user';
    expect(
      stopText.allMatches(request.map((message) => message.content).join('\n')),
      hasLength(1),
    );
    expect(
      request.take(request.length - 1).any(
        (message) => message.content?.contains(stopText) ?? false,
      ),
      isTrue,
    );
    expect(request.last.content, 'next question');
  });

  test(
    'a result settling during a foreground tool run waits for the tool rows',
    () async {
      insertTask('task-1');
      delivery = deliveryFor();
      await orchestrator.handleEvent(think('req-tool', 'Use settling tool'));
      await waitFor(
        () => adapter.providerRequests.length >= 2,
        reason: 'the turn continues after the tool',
      );

      final afterTool = adapter.providerRequests[1]
          .where((message) => message.role != MessageRole.system)
          .toList();
      expect(
        afterTool.map((message) => message.role).toList(),
        [
          MessageRole.user,
          MessageRole.assistant,
          MessageRole.tool,
          MessageRole.user,
        ],
      );
      expect(
        afterTool.last.content,
        contains(MessageHistoryIdentity.machineEntryOpen),
      );
      expect(
        adapter.answers,
        contains('background result handled'),
      );
      await waitFor(
        () => published.isNotEmpty,
        reason: 'the committed entry is published live',
      );
      expect(
        published.map((event) => event.type).toSet(),
        {CanonicalEventTypes.backgroundResult},
      );
      expect(
        published.first.payload['message_id'],
        'background:task-1',
      );
    },
  );

  test(
    'a result settling during the final answer continues the turn',
    () async {
      insertTask('task-1');
      delivery = deliveryFor();
      adapter.onGenerate = (call, _) {
        if (call != 1) return;
        delivery!.onTaskSettled(
          task('task-1'),
          ToolExecutionResult.text('server ready'),
          BackgroundToolTaskStatus.done,
        );
      };
      await orchestrator.handleEvent(think('req-answer', 'Ask then settle'));
      await waitFor(
        () => adapter.providerRequests.length >= 2,
        reason: 'the machine entry gets a next request',
      );

      final afterAnswer = adapter.providerRequests[1]
          .where((message) => message.role != MessageRole.system)
          .toList();
      expect(
        afterAnswer.map((message) => message.role).toList(),
        [MessageRole.user, MessageRole.assistant, MessageRole.user],
      );
      expect(afterAnswer[1].content, 'first answer');
      expect(
        afterAnswer.last.content,
        contains(MessageHistoryIdentity.machineEntryOpen),
      );
      expect(
        adapter.answers,
        contains('background result handled'),
      );
      await waitFor(
        () => responses.any(
          (response) =>
              response.isComplete &&
              response.message.role == MessageRole.assistant,
        ),
        reason: 'the continued turn emits its final result',
      );
      final finalResponse = responses.lastWhere(
        (response) =>
            response.isComplete &&
            response.message.role == MessageRole.assistant,
      );
      expect(
        finalResponse.message.content,
        'background result handled',
        reason: 'the final result holds only the continued answer text',
      );
      final completedSegments = responses
          .where(
            (response) =>
                response.message.metadata?['canonical_event_type'] == 'thought',
          )
          .toList();
      expect(completedSegments, hasLength(1));
      final completedPayload =
          completedSegments.single.message.metadata?['canonical_payload']
              as Map;
      expect(completedPayload['content'], 'first answer');
      expect(completedPayload['status'], 'done');
      final continuedChunkIndex = responses.indexWhere(
        (response) =>
            response.message.content == 'background result handled' &&
            !response.isComplete,
      );
      expect(
        continuedChunkIndex,
        greaterThan(responses.indexOf(completedSegments.single)),
      );
      final assistantRows = sessions
          .getMessages(sessionId)
          .where((message) => message.role == MessageRole.assistant)
          .toList();
      expect(
        assistantRows.map((message) => message.content).toList(),
        ['first answer', 'background result handled'],
      );
    },
  );

  test(
    'a crash between the append and the delivered transition replays into '
    'the same row',
    () async {
      insertTask('task-1');
      // The row was appended and saved, then the process stopped before the
      // durable record moved to delivered.
      await getIt<AgentRunner>(param1: sessionId).appendMachineEntry(
        Message(
          role: MessageRole.user,
          content: 'background result',
          metadata: {
            'message_id': 'background:task-1',
            MessageHistoryIdentity.originKindKey:
                MessageHistoryIdentity.backgroundResultOriginKind,
          },
        ),
      );
      expect(
        runtime.backgroundTasks.findTask('task-1')!.status,
        isNot(BackgroundToolTaskStatus.delivered),
      );

      delivery = deliveryFor(wake: true);
      delivery!.onTaskSettled(
        task('task-1'),
        ToolExecutionResult.text('server ready'),
        BackgroundToolTaskStatus.done,
      );
      await delivery!.retry(sessionId);
      await waitFor(() => adapter.providerRequests.isNotEmpty);

      final rows = getIt<AgentRunner>(param1: sessionId).history
          .where((message) => message.metadata?['message_id'] == 'background:task-1')
          .toList();
      expect(rows, hasLength(1));
      expect(rows.single.content, contains('server ready'));
      final record = runtime.backgroundTasks.findTask('task-1')!;
      expect(record.status, BackgroundToolTaskStatus.delivered);
      expect(record.resultMessageId, 'background:task-1');
    },
  );

  test(
    'a blocked parked session defers its entry to the resumed safe point',
    () async {
      insertTask('task-1');
      adapter.streamFailures.add(
        const LlmHttpException(
          statusCode: 401,
          body: 'Unauthorized',
          headers: {},
          operation: 'generateStream',
        ),
      );
      await orchestrator.handleEvent(think('req-1', 'first'));
      expect(recovery.activeNotice(sessionId)?.status, RuntimeNoticeStatus.blocked);
      expect(runtime.findActiveWorkItem(sessionId)?.state, SessionWorkState.blocked);
      expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);

      delivery = deliveryFor(wake: true);
      getIt.registerSingleton<BackgroundResultDeliveryService>(delivery!);
      delivery!.onTaskSettled(
        task('task-1'),
        ToolExecutionResult.text('server ready'),
        BackgroundToolTaskStatus.done,
      );
      await delivery!.retry(sessionId);

      expect(machineRows(), isEmpty);
      expect(backgroundEvents(), isEmpty);
      expect(
        runtime.backgroundTasks.findTask('task-1')!.status,
        isNot(BackgroundToolTaskStatus.delivered),
      );
      expect(delivery!.hasPendingDelivery(sessionId), isTrue);

      final resumed = await orchestrator
          .resumeSuspended(
            sessionId,
            recoveryReason: 'manual_retry',
            recoveryMessage: 'Retrying the blocked request.',
          )
          .timeout(const Duration(seconds: 5));
      expect(resumed, ResumeSuspendedResult.claimed);
      expectOneOwedRowDelivered();
      expect(adapter.providerRequests.last.where(isMachine), hasLength(1));
    },
  );

  test(
    'a waiting parked session defers its entry to the resumed safe point',
    () async {
      insertTask('task-1');
      final timers = <_ManualTimer>[];
      await rebindOrchestrator(nextRecovery: manualRecovery(timers));
      adapter.streamFailures.add(
        const LlmHttpException(
          statusCode: 503,
          body: 'provider overloaded',
          headers: {},
          operation: 'generateStream',
        ),
      );
      unawaited(
        orchestrator
            .handleEvent(think('req-1', 'first'))
            .then((_) {}, onError: (_) {}),
      );
      await waitFor(
        () =>
            recovery.activeNotice(sessionId)?.status ==
            RuntimeNoticeStatus.waiting,
      );
      expect(runtime.findActiveWorkItem(sessionId)?.state, SessionWorkState.waiting);

      await rebindOrchestrator(
        nextRecovery: manualRecovery(timers),
        restore: true,
      );
      expect(runtime.findActiveWorkItem(sessionId)?.state, SessionWorkState.waiting);
      expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);

      delivery = deliveryFor(wake: true);
      getIt.registerSingleton<BackgroundResultDeliveryService>(delivery!);
      delivery!.onTaskSettled(
        task('task-1'),
        ToolExecutionResult.text('server ready'),
        BackgroundToolTaskStatus.done,
      );
      await delivery!.retry(sessionId);

      expect(machineRows(), isEmpty);
      expect(backgroundEvents(), isEmpty);
      expect(
        runtime.backgroundTasks.findTask('task-1')!.status,
        isNot(BackgroundToolTaskStatus.delivered),
      );
      expect(delivery!.hasPendingDelivery(sessionId), isTrue);

      final resumed = await orchestrator
          .resumeSuspended(
            sessionId,
            recoveryReason: 'manual_retry',
            recoveryMessage: 'Retrying the waiting request.',
          )
          .timeout(const Duration(seconds: 5));
      expect(resumed, ResumeSuspendedResult.claimed);
      expectOneOwedRowDelivered();
      expect(adapter.providerRequests.last.where(isMachine), hasLength(1));
    },
  );

  test(
    'a result settling while the turn closes is delivered once and wakes '
    'once',
    () async {
      insertTask('task-1');
      delivery = deliveryFor(wake: true);
      getIt.registerSingleton<BackgroundResultDeliveryService>(delivery!);
      var settled = false;
      adapter.onContextLimit = () {
        if (settled) return;
        settled = true;
        // The stream already passed the runner's last pending-entry check,
        // yet this run still owns the runner: this is the closing window.
        expect(orchestrator.activeRunnerFor(sessionId), isNotNull);
        delivery!.onTaskSettled(
          task('task-1'),
          ToolExecutionResult.text('server ready'),
          BackgroundToolTaskStatus.done,
        );
      };

      await orchestrator.handleEvent(think('req-close', 'Ask then close'));
      await waitFor(
        () => adapter.providerRequests.length >= 2,
        reason: 'the owed entry wakes the closed session',
      );

      final wakeRequest = adapter.providerRequests[1];
      expect(wakeRequest.where(isMachine), hasLength(1));
      expect(adapter.answers.where((a) => a == 'background result handled'),
          hasLength(1));
      expect(
        runtime.backgroundTasks.findTask('task-1')!.status,
        BackgroundToolTaskStatus.delivered,
      );
      expect(
        getIt<AgentRunner>(param1: sessionId).history.where(isMachine),
        hasLength(1),
      );
      expect(
        published.where((e) => e.type == CanonicalEventTypes.backgroundResult),
        hasLength(1),
      );

      // A second flush of the same owed entry delivers and wakes nothing.
      await delivery!.retry(sessionId);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(adapter.providerRequests, hasLength(2));
      expect(adapter.answers.where((a) => a == 'background result handled'),
          hasLength(1));
      expect(
        published.where((e) => e.type == CanonicalEventTypes.backgroundResult),
        hasLength(1),
      );
    },
  );

  test(
    'Stop keeps the queued machine entry and delivers it after the run is '
    'released',
    () async {
      insertTask('task-1');
      final gate = Completer<void>();
      settlingTool = _SettlingTool(
        () => delivery?.onTaskSettled(
          task('task-1'),
          ToolExecutionResult.text('server ready'),
          BackgroundToolTaskStatus.done,
        ),
        release: gate,
      );
      delivery = deliveryFor(wake: true);
      getIt.registerSingleton<BackgroundResultDeliveryService>(delivery!);

      final rootTurn = orchestrator.handleEvent(
        think('req-stop', 'Use settling tool'),
      );
      await settlingTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.requestStop(sessionId).timeout(
        const Duration(seconds: 8),
      );
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () => adapter.providerRequests.length >= 2,
        reason: 'the kept entry wakes the released session',
      );

      expect(adapter.providerRequests.first.where(isMachine), isEmpty);
      final wakeRequest = adapter.providerRequests[1];
      expect(wakeRequest.where(isMachine), hasLength(1));
      expect(rolesOf(wakeRequest), [
        MessageRole.user,
        MessageRole.assistant,
        MessageRole.tool,
        MessageRole.user,
      ]);
      expect(adapter.answers, contains('background result handled'));
      expect(
        runtime.backgroundTasks.findTask('task-1')!.status,
        BackgroundToolTaskStatus.delivered,
      );
      expect(
        getIt<AgentRunner>(param1: sessionId).history.where(isMachine),
        hasLength(1),
      );
      if (!gate.isCompleted) gate.complete();
    },
  );

  test(
    'Send now keeps the queued machine entry after the user message',
    () async {
      insertTask('task-1');
      final gate = Completer<void>();
      settlingTool = _SettlingTool(
        () => delivery?.onTaskSettled(
          task('task-1'),
          ToolExecutionResult.text('server ready'),
          BackgroundToolTaskStatus.done,
        ),
        release: gate,
      );
      delivery = deliveryFor(wake: true);
      getIt.registerSingleton<BackgroundResultDeliveryService>(delivery!);

      final rootTurn = orchestrator.handleEvent(
        think('req-send-now', 'Use settling tool'),
      );
      await settlingTool.started.future.timeout(const Duration(seconds: 5));
      await orchestrator.handleEvent(steer('req-steer', 'steer text'));
      await waitFor(
        () => runtime.pendingInputs.find(sessionId, 'req-steer') != null,
        reason: 'the steer is pending',
      );
      final pending = runtime.pendingInputs.find(sessionId, 'req-steer')!;
      await orchestrator
          .sendPendingSteerNow(
            sessionId: sessionId,
            messageId: pending.messageId!,
            requestId: 'cmd-now',
          )
          .timeout(const Duration(seconds: 8));
      await rootTurn.timeout(const Duration(seconds: 5));
      await waitFor(
        () => adapter.providerRequests.any(
          (request) => request.any(isMachine),
        ),
        reason: 'the kept entry reaches a request',
      );

      final withMachine = adapter.providerRequests.firstWhere(
        (request) => request.any(isMachine),
      );
      final steerIndex = withMachine.indexWhere(
        (message) => message.content == 'steer text',
      );
      final machineIndex = withMachine.indexWhere(isMachine);
      expect(steerIndex, greaterThanOrEqualTo(0));
      expect(machineIndex, greaterThan(steerIndex));
      for (final request in adapter.providerRequests) {
        expect(request.where(isMachine).length, lessThanOrEqualTo(1));
      }
      expect(adapter.answers, contains('background result handled'));
      expect(
        runtime.backgroundTasks.findTask('task-1')!.status,
        BackgroundToolTaskStatus.delivered,
      );
      expect(
        getIt<AgentRunner>(param1: sessionId).history.where(isMachine),
        hasLength(1),
      );
      if (!gate.isCompleted) gate.complete();
    },
  );
}

class _ManualTimer implements Timer {
  final Duration duration;
  final void Function() _callback;
  bool _active = true;

  _ManualTimer(this.duration, this._callback);

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() => _active = false;

  void fire() {
    if (!_active) return;
    _active = false;
    _callback();
  }
}
