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
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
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
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/db/suspended_checkpoint_repository.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/resume_suspended_result.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

/// A provider that fails its first call and succeeds afterwards, recording the
/// exact history each call was given.
class _ScriptedAdapter implements LLMAdapter {
  int calls = 0;
  bool failFirstCall = true;

  /// Number of streamed calls that fail with a transient overload first.
  int failStreams = 0;

  /// When set, the next stream answers with a tool call instead of failing.
  bool yieldToolNext = false;
  final List<List<Message>> histories = [];

  /// When set, the next provider call waits until the test releases it.
  Completer<void>? holdNext;

  /// When set, call 1 asks for the echo tool and call 2 streams a partial
  /// answer before failing terminally.
  bool toolThenPartialFailure = false;

  /// When set, call 1 streams a partial answer and then fails with a terminal
  /// overload.
  bool partialThenOverload = false;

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
    if (yieldToolNext) {
      yieldToolNext = false;
      yield AgentResponse(
        isToolCall: true,
        message: Message(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCall(
              id: 'tool-restored',
              name: 'echo_tool',
              arguments: const {},
            ),
          ],
        ),
      );
      return;
    }
    if (failStreams > 0) {
      failStreams--;
      throw const LlmHttpException(
        statusCode: 503,
        body: 'provider overloaded',
        headers: {},
        operation: 'generateStream',
      );
    }
    if (partialThenOverload && calls == 1) {
      yield AgentResponse(
        message: Message(role: MessageRole.assistant, content: 'partial answer'),
      );
      throw const LlmHttpException(
        statusCode: 503,
        body: 'provider overloaded',
        headers: {},
        operation: 'generateStream',
      );
    }
    if (toolThenPartialFailure) {
      if (calls == 1) {
        yield AgentResponse(
          isToolCall: true,
          message: Message(
            role: MessageRole.assistant,
            toolCalls: [
              ToolCall(id: 'tool-1', name: 'echo_tool', arguments: const {}),
            ],
          ),
        );
        return;
      }
      if (calls == 2) {
        yield AgentResponse(
          message: Message(
            role: MessageRole.assistant,
            content: 'partial answer',
          ),
        );
        throw const LlmHttpException(
          statusCode: 401,
          body: 'Unauthorized',
          headers: {},
          operation: 'generateStream',
        );
      }
    }
    final hold = holdNext;
    holdNext = null;
    if (hold != null) await hold.future;
    if (calls == 1 && failFirstCall) {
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

class _EchoTool extends BaseTool {
  @override
  ToolSchema get schema => ToolSchema(
    name: 'echo_tool',
    description: 'Returns a fixed result.',
    parameters: const {},
  );

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => ToolExecutionResult.text('echo result');

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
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

  /// Registers one runtime over [opened]. Called by [setUp] and again by the
  /// fresh-database image test, which reopens the same state file with a new
  /// connection. [now] and [scheduleTimer] let a test own the clock so a retry
  /// countdown never waits in real time.
  Future<void> boot(
    AgentStateDatabase opened, {
    DateTime Function()? now,
    Timer Function(Duration, void Function())? scheduleTimer,
  }) async {
    await getIt.reset();
    SessionManager.resetForTesting();
    getIt.allowReassignment = true;

    state = opened;
    getIt.registerSingleton<AgentStateDatabase>(state);
    runtime = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(runtime);
    final repo = ProviderInstanceRepository.fromDatabase(state.db);
    getIt.registerSingleton<ProviderInstanceRepository>(repo);
    if (repo.findById(providerId) == null) {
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
    }
    sessions = SessionManager();
    getIt.registerSingleton<SessionManager>(sessions);
    getIt.registerSingleton<Config>(Config());
    recovery = RuntimeRecoveryService(
      repo,
      ProviderRateLimiter(),
      now: now,
      scheduleTimer: scheduleTimer,
    )..attachPersistedState(runtime);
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
        ToolsRegistry()..registerTool(_EchoTool()),
        sessions,
        existingSessionId: sessionId,
      ),
    );
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    responses = [];
    responseSub = orchestrator.responses.listen(responses.add);
  }

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('g2_blocked_replace_');
    Directory('${tempDir.path}/memories').createSync(recursive: true);
    setSanadHomeOverride(tempDir.path);
    await boot(AgentStateDatabase.inMemory());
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
    String requestId,
    String message, {
    MessageDeliveryIntent deliveryIntent = MessageDeliveryIntent.auto,
    Map<String, dynamic> metadata = const {},
  }) =>
      AgentTurnRequest(
        sessionId: sessionId,
        message: message,
        providerInstanceId: providerId,
        model: modelId,
        requestId: requestId,
        deliveryIntent: deliveryIntent,
        metadata: metadata,
      );

  GatewayEvent think(
    String sessionId,
    String requestId,
    String message, {
    MessageDeliveryIntent deliveryIntent = MessageDeliveryIntent.auto,
    List<String> attachmentIds = const [],
  }) =>
      GatewayEvent(
        sessionId: sessionId,
        platformId: 'client',
        message: Message(role: MessageRole.user, content: message),
        metadata: {
          if (attachmentIds.isNotEmpty)
            'payload': {'attachment_ids': attachmentIds},
        },
        runId: requestId,
        turnRequest: request(
          sessionId,
          requestId,
          message,
          deliveryIntent: deliveryIntent,
          metadata: {
            if (attachmentIds.isNotEmpty) 'attachment_ids': attachmentIds,
          },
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

  /// Seeds the durable image a crash leaves behind: one parked (blocked) owner
  /// whose running tool call has no result yet, plus its recovery notice.
  Future<void> seedParkedOwnerWithUnresolvedTool(
    String sessionId, {
    String requestId = 'req-parked',
    String runId = 'run-parked',
    String toolCallId = 'tool-parked',
  }) async {
    sessions.saveSessionHistory(sessionId, [
      Message(
        role: MessageRole.user,
        content: 'first',
        metadata: {'request_id': requestId},
      ),
      Message(
        role: MessageRole.assistant,
        content: '',
        toolCalls: [
          ToolCall(id: toolCallId, name: 'echo', arguments: const {'a': 1}),
        ],
      ),
    ]);
    runtime.enqueueWorkItem(
      workItemId: 'work-$requestId',
      sessionId: sessionId,
      requestId: requestId,
      providerInstanceId: providerId,
      modelId: modelId,
      state: SessionWorkState.blocked,
      payload: {
        'message': 'first',
        'runId': runId,
      },
      continuationMetadata: {
        'owner_run_id': runId,
        'owner_generation': 1,
        'currently_executing_tools': [toolCallId],
        'tool_started_at': {
          toolCallId: DateTime.now().toUtc().toIso8601String(),
        },
      },
    );
    runtime.upsertNotice(
      sessionId: sessionId,
      requestId: requestId,
      runId: runId,
      status: 'blocked',
      reason: 'auth',
      title: 'Provider needs attention',
      message: 'Sign in again, then retry.',
      actions: const ['stop', 'retry', 'changeProvider'],
    );
  }

  /// Replaces the orchestrator the way a daemon restart does, then restores.
  Future<void> reopen() async {
    await responseSub.cancel();
    orchestrator.dispose();
    final reopened = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(reopened);
    responses = [];
    responseSub = reopened.responses.listen(responses.add);
    await reopened.restorePersistedState();
    orchestrator = reopened;
  }

  /// Closes the current connection and opens [stateHome] again, the way a new
  /// daemon process would.
  Future<void> reopenFromDisk(
    String stateHome, {
    bool failFirstProviderCall = true,
  }) async {
    await responseSub.cancel();
    orchestrator.dispose();
    state.dispose();
    await boot(AgentStateDatabase.atPath(stateHome));
    adapter.failFirstCall = failFirstProviderCall;
    await orchestrator.restorePersistedState();
  }

  /// Reboots the runtime with a test-owned clock and recording timers, so a
  /// retry countdown is fired by the test instead of waited for.
  Future<void> bootWithClock(
    _FakeClock clock,
    List<_RecordingTimer> timers, {
    AgentStateDatabase? opened,
  }) async {
    await responseSub.cancel();
    await getIt.reset();
    SessionManager.resetForTesting();
    state.dispose();
    await boot(
      opened ?? AgentStateDatabase.inMemory(),
      now: clock.call,
      scheduleTimer: (delay, callback) {
        final timer = _RecordingTimer(delay, callback);
        timers.add(timer);
        return timer;
      },
    );
  }

  /// Fails the first provider stream so the turn parks in its automatic-retry
  /// countdown, and returns the recording timer that owns that wait.
  Future<_RecordingTimer> parkInRetryWait(
    String sessionId,
    List<_RecordingTimer> timers,
  ) async {
    adapter.failStreams = 1;
    final firstTurn = orchestrator.handleEvent(
      think(sessionId, 'req-1', 'first'),
    );
    unawaited(firstTurn.then((_) {}, onError: (_) {}));
    await waitFor(
      () =>
          recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.waiting,
      reason: 'the temporary failure scheduled its retry',
    );
    expect(recovery.activeNotice(sessionId)!.retryAttempt, 1);
    return timers.last;
  }

  /// Seeds the durable image a restart leaves behind for a rate-limit wait:
  /// one waiting owner and its throttling notice.
  Future<void> seedWaitingRateLimitOwner(
    String sessionId, {
    String? waitKind,
  }) async {
    sessions.saveSessionHistory(sessionId, [
      Message(
        role: MessageRole.user,
        content: 'first',
        metadata: {'request_id': 'req-1'},
      ),
    ]);
    runtime.enqueueWorkItem(
      workItemId: 'work-req-1',
      sessionId: sessionId,
      requestId: 'req-1',
      providerInstanceId: providerId,
      modelId: modelId,
      state: SessionWorkState.waiting,
      payload: {'message': 'first', 'runId': 'req-1'},
      continuationMetadata: {'owner_run_id': 'req-1', 'owner_generation': 1},
    );
    runtime.upsertNotice(
      sessionId: sessionId,
      requestId: 'req-1',
      runId: 'req-1',
      status: 'waiting',
      reason: 'rateLimit',
      title: 'Rate limit reached',
      message: 'Continuing automatically in 60s.',
      resumeAt: DateTime.now()
          .toUtc()
          .add(const Duration(minutes: 1))
          .toIso8601String(),
      actions: const ['stop', 'changeProvider'],
      waitKind: waitKind,
    );
  }

  /// Admits one explicit steer against the waiting run and returns its row.
  Future<PendingSteerRecord> steerDuringWait(
    String sessionId,
    String requestId,
    String text, {
    List<String> attachmentIds = const [],
  }) async {
    await orchestrator.handleEvent(
      GatewayEvent(
        sessionId: sessionId,
        platformId: 'client',
        type: 'steer',
        message: Message(role: MessageRole.user, content: text),
        metadata: {
          if (attachmentIds.isNotEmpty)
            'payload': {'attachment_ids': attachmentIds},
        },
        runId: requestId,
        turnRequest: request(
          sessionId,
          requestId,
          text,
          metadata: {
            if (attachmentIds.isNotEmpty) 'attachment_ids': attachmentIds,
          },
        ),
      ),
    );
    return runtime.pendingInputs.findForSession(sessionId).single;
  }

  List<Map<String, dynamic>> pendingSteerPayloads() => responses
      .map((response) => response.message.metadata)
      .whereType<Map<String, dynamic>>()
      .where(
        (metadata) =>
            metadata['canonical_event_type'] == 'session.pending_steer_changed',
      )
      .map(
        (metadata) =>
            Map<String, dynamic>.from(metadata['canonical_payload'] as Map),
      )
      .toList();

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

  test('a restored automatic retry continues its bound through the real turn',
      () async {
    const sessionId = 's-237-restored';
    var clock = DateTime.now().toUtc();
    final timers = <_RecordingTimer>[];

    await createSession(sessionId);
    adapter.failStreams = 1;
    final firstTurn = orchestrator.handleEvent(
      think(sessionId, 'req-1', 'first'),
    );
    unawaited(firstTurn.then((_) {}, onError: (_) {}));
    await waitFor(
      () =>
          recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.waiting,
    );
    expect(recovery.activeNotice(sessionId)!.retryAttempt, 1);

    // Restart: a fresh recovery over the same durable state, with a fake clock
    // and timer, as a daemon restart restores a waiting retry.
    await responseSub.cancel();
    orchestrator.dispose();
    getIt.unregister<SessionRunOrchestrator>();
    getIt.unregister<RuntimeRecoveryService>();
    final saved = runtime.findNotice(sessionId)!;
    runtime.upsertNotice(
      sessionId: sessionId,
      requestId: saved.requestId,
      runId: saved.runId,
      status: saved.status,
      reason: saved.reason,
      severity: saved.severity,
      title: saved.title,
      message: saved.message,
      providerInstanceId: saved.providerInstanceId,
      providerDisplayName: saved.providerDisplayName,
      retryAfterMs: saved.retryAfterMs,
      resumeAt: saved.resumeAt,
      limitRpm: saved.limitRpm,
      retryAttempt: 4,
      retryBudget: 5,
      waitKind: saved.waitKind,
      actions: saved.actions,
    );
    recovery = RuntimeRecoveryService(
      getIt<ProviderInstanceRepository>(),
      ProviderRateLimiter(),
      now: () => clock,
      scheduleTimer: (delay, callback) {
        final timer = _RecordingTimer(delay, callback);
        timers.add(timer);
        return timer;
      },
    )..attachPersistedState(runtime);
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    responses = [];
    responseSub = orchestrator.responses.listen(responses.add);
    await orchestrator.restorePersistedState();

    // The restored wake runs the real resume path, which reads the saved
    // count before emitResuming replaces the notice.
    adapter.failStreams = 2;
    clock = DateTime.parse(saved.resumeAt!).toUtc().add(
      const Duration(seconds: 1),
    );
    timers.last.fire();
    await waitFor(
      () => recovery.activeNotice(sessionId)?.retryAttempt == 5,
    );
    final waiting = recovery.activeNotice(sessionId)!;
    expect(waiting.status, RuntimeNoticeStatus.waiting);
    expect(waiting.retryBudget, 5);
    expect(
      timers.last.duration,
      const Duration(seconds: 60),
      reason: 'the fifth rung, not the first',
    );

    // The second failure at the last rung parks, with no sixth wait.
    final before = timers.length;
    timers.last.fire();
    await waitFor(
      () =>
          recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.blocked,
    );
    expect(recovery.activeNotice(sessionId)!.retryAttempt, 5);
    expect(timers.length, before, reason: 'no sixth retry');
  });

  test('a restored retry starts from one after a successful tool answer',
      () async {
    const sessionId = 's-237-restored-success';
    var clock = DateTime.now().toUtc();
    final timers = <_RecordingTimer>[];

    await createSession(sessionId);
    adapter.failStreams = 1;
    final firstTurn = orchestrator.handleEvent(
      think(sessionId, 'req-1', 'first'),
    );
    unawaited(firstTurn.then((_) {}, onError: (_) {}));
    await waitFor(
      () =>
          recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.waiting,
    );

    await responseSub.cancel();
    orchestrator.dispose();
    getIt.unregister<SessionRunOrchestrator>();
    getIt.unregister<RuntimeRecoveryService>();
    final saved = runtime.findNotice(sessionId)!;
    runtime.upsertNotice(
      sessionId: sessionId,
      requestId: saved.requestId,
      runId: saved.runId,
      status: saved.status,
      reason: saved.reason,
      severity: saved.severity,
      title: saved.title,
      message: saved.message,
      providerInstanceId: saved.providerInstanceId,
      providerDisplayName: saved.providerDisplayName,
      retryAfterMs: saved.retryAfterMs,
      resumeAt: saved.resumeAt,
      limitRpm: saved.limitRpm,
      retryAttempt: 4,
      retryBudget: 5,
      waitKind: saved.waitKind,
      actions: saved.actions,
    );
    recovery = RuntimeRecoveryService(
      getIt<ProviderInstanceRepository>(),
      ProviderRateLimiter(),
      now: () => clock,
      scheduleTimer: (delay, callback) {
        final timer = _RecordingTimer(delay, callback);
        timers.add(timer);
        return timer;
      },
    )..attachPersistedState(runtime);
    getIt.registerSingleton<RuntimeRecoveryService>(recovery);
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    responses = [];
    responseSub = orchestrator.responses.listen(responses.add);
    await orchestrator.restorePersistedState();

    adapter.yieldToolNext = true;
    adapter.failStreams = 1;
    clock = DateTime.parse(saved.resumeAt!).toUtc().add(
      const Duration(seconds: 1),
    );
    timers.last.fire();
    try {
      await waitFor(
        () =>
            recovery.activeNotice(sessionId)?.status ==
            RuntimeNoticeStatus.waiting,
      );
      final notice = recovery.activeNotice(sessionId)!;
      expect(notice.retryAttempt, 1, reason: 'a success resets the ladder');
      expect(notice.retryBudget, 5);
      expect(timers.last.duration, const Duration(seconds: 15));
    } finally {
      await orchestrator.requestStop(sessionId);
    }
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

  test(
    'a new message wins the race: the failed request is cancelled and Retry '
    'never runs it again',
    () async {
      const sessionId = 's-63-race-send';
      await createSession(sessionId);
      await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
      await waitFor(
        () => recovery.activeNotice(sessionId)?.status ==
            RuntimeNoticeStatus.blocked,
      );

      // Hold the carrying turn so Retry arrives after the replacement
      // committed but while the new turn is still in flight.
      final hold = Completer<void>();
      adapter.holdNext = hold;
      final send = orchestrator.handleEvent(
        think(sessionId, 'req-2', 'second'),
      );
      await waitFor(
        () => adapter.calls == 2,
        reason: 'the carrying turn is dispatched and held',
      );
      final retry = orchestrator.resumeSuspended(
        sessionId,
        recoveryReason: 'manual_retry',
        recoveryMessage: 'The agent is retrying the last request.',
      );
      await retry;
      hold.complete();
      await send;
      await terminalFor('req-2');
      await waitFor(() => !orchestrator.isSessionBusy(sessionId));

      expect(
        adapter.histories.map(userContents).toList(),
        [
          ['first'],
          ['first', 'second'],
        ],
        reason: 'the failed request never runs again',
      );
      expect(
        runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
        SessionWorkState.cancelled,
      );
    },
  );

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
    expect(adapter.calls, 3);
    expect(adapter.histories.map(userContents).toList(), [
      ['first'],
      ['first'],
      ['first', 'second'],
    ], reason: 'the failed request runs once more, then the message follows');
  });

  test(
    'a completed tool result and the partial reply of the failed turn '
    'survive replacement',
    () async {
      const sessionId = 's-63-partial';
      await createSession(sessionId);
      adapter.toolThenPartialFailure = true;

      await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
      await waitFor(
        () =>
            recovery.activeNotice(sessionId)?.status ==
                RuntimeNoticeStatus.blocked &&
            adapter.calls == 2,
        reason: 'the tool round completes and the next stream fails',
      );

      expect(
        sessions
            .getMessages(sessionId)
            .where(
              (message) =>
                  message.role == MessageRole.tool &&
                  message.toolCallId == 'tool-1',
            ),
        hasLength(1),
        reason: 'the completed tool result is durable',
      );

      await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
      final terminal = await terminalFor('req-2');
      expect(terminal.message.content, contains('ok'));

      final wire = adapter.histories.last;
      expect(userContents(wire), ['first', 'second']);
      final calledIds = wire
          .where((message) => message.role == MessageRole.assistant)
          .expand((message) => message.toolCalls ?? const <ToolCall>[])
          .map((call) => call.id)
          .toList();
      final resultIds = wire
          .where((message) => message.role == MessageRole.tool)
          .map((message) => message.toolCallId)
          .toList();
      expect(
        resultIds,
        calledIds,
        reason: 'every tool call keeps its paired result on the wire',
      );
      expect(
        wire.where(
          (message) =>
              message.role == MessageRole.assistant &&
              (message.content ?? '').contains('partial answer'),
        ),
        hasLength(1),
        reason: 'the partial answer is kept as an interrupted turn keeps it',
      );
      expect(sessions.hasInFlightSnapshot(sessionId), isFalse);
    },
  );

  test('Stop-first starts the later Send', () async {
    const sessionId = 's-63-stop-first';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
    await waitFor(
      () =>
          recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.blocked,
    );

    // Hold the shared chain, then queue Stop and the Send behind it in that
    // order: Stop runs first and leaves no owner when the Send is admitted.
    final barrier = Completer<void>();
    final held = orchestrator.stopCoordinatorForTesting
        .serializeSessionOperation(sessionId, () => barrier.future);
    final stop = orchestrator.requestStop(
      sessionId,
      forceEmitStopped: true,
      stopRequestId: 'cmd-stop',
    );
    final send = orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    barrier.complete();
    await held;
    await stop;
    await send;

    final terminal = await terminalFor('req-2');
    expect(terminal.message.content, contains('ok'));
    expect(adapter.calls, 2, reason: 'the accepted Send still starts');
    expect(userContents(adapter.histories[1]), ['first', 'second']);
    expect(runtime.findNotice(sessionId), isNull);
  });

  test('Send-first receives explicit Stop outcome', () async {
    const sessionId = 's-63-send-first';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
    await waitFor(
      () =>
          recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.blocked,
    );

    final barrier = Completer<void>();
    final held = orchestrator.stopCoordinatorForTesting
        .serializeSessionOperation(sessionId, () => barrier.future);
    final hold = Completer<void>();
    adapter.holdNext = hold;
    final send = orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    // The Send handler only awaits microtasks before it registers on the
    // chain; flush them so Stop is queued behind it without a timer.
    for (var i = 0; i < 16; i++) {
      await Future<void>.value();
    }
    // One chain operation between Send and Stop: whatever it observes ran
    // after the Send's chain callback returned and before the next intent.
    var acceptedHandledInChain = false;
    final observer = orchestrator.stopCoordinatorForTesting
        .serializeSessionOperation(sessionId, () async {
          acceptedHandledInChain =
              runtime.workItems.findByRequestId(sessionId, 'req-2')?.state ==
              SessionWorkState.running;
        });
    final stop = orchestrator.requestStop(
      sessionId,
      forceEmitStopped: true,
      stopRequestId: 'cmd-stop',
      stopRunId: 'req-2',
    );
    barrier.complete();
    await held;
    await send;
    if (!hold.isCompleted) hold.complete();
    adapter.holdNext = null;
    await stop;
    await observer;

    expect(
      acceptedHandledInChain,
      isTrue,
      reason:
          'the accepted message is claimed inside the chain, so Stop can never '
          'observe a released chain before the handoff',
    );

    // The Send's row is durable, then Stop explicitly cancels it before the
    // drain dispatches it: no carrying provider call, nothing removed silently.
    expect(adapter.calls, 1);
    final ackIndex = responses.indexWhere(
      (response) =>
          response.message.metadata?['queued'] == true &&
          response.message.metadata?['request_id'] == 'req-2',
    );
    final stoppedIndex = responses.indexWhere(
      (response) =>
          response.message.metadata?['canonical_event_type'] == 'stopped' &&
          (response.message.metadata?['canonical_payload']
              as Map?)?['run_id'] ==
              'req-2',
    );
    expect(ackIndex, isNonNegative);
    expect(stoppedIndex, isNonNegative);
    expect(
      ackIndex,
      lessThan(stoppedIndex),
      reason:
          'the accepted acknowledgement is published inside the chain, so '
          'Stop never observes a released chain before it',
    );
    expect(
      runtime.workItems
          .findAllWorkItems(sessionId)
          .where((item) => item.requestId == 'req-2'),
      hasLength(1),
      reason: 'the row is cancelled once, never duplicated',
    );
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-2')?.state,
      SessionWorkState.cancelled,
    );
    expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
  });

  test('concurrent same-ID Send admits once', () async {
    const sessionId = 's-63-same-id';
    await createSession(sessionId);
    await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
    await waitFor(
      () =>
          recovery.activeNotice(sessionId)?.status ==
          RuntimeNoticeStatus.blocked,
    );

    final first = orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    final second = orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await Future.wait([first, second]);
    await terminalFor('req-2');

    expect(
      runtime.workItems
          .findAllWorkItems(sessionId)
          .where((item) => item.requestId == 'req-2')
          .length,
      1,
      reason: 'one durable admission for one request id',
    );
    expect(adapter.calls, 2, reason: 'one carrying turn, never two');
  });

  test(
    'idle Stop-first: the later Send waits on the chain and answers once',
    () async {
      const sessionId = 's-201-idle-stop-first';
      await createSession(sessionId);
      adapter.failFirstCall = false;

      // Hold the shared chain, queue Stop then the idle Send behind it.
      final barrier = Completer<void>();
      final held = orchestrator.stopCoordinatorForTesting
          .serializeSessionOperation(sessionId, () => barrier.future);
      final hold = Completer<void>();
      adapter.holdNext = hold;
      final stop = orchestrator.requestStop(
        sessionId,
        stopRequestId: 'cmd-stop',
      );
      final send = orchestrator.handleEvent(think(sessionId, 'req-1', 'hello'));
      // No timer: flush microtasks only, so the assertion below is an order
      // proof, not a race with a delay.
      for (var i = 0; i < 64; i++) {
        await Future<void>.value();
      }
      expect(
        runtime.findActiveWorkItem(sessionId),
        isNull,
        reason: 'the immediate Send is admitted only inside the shared chain',
      );
      expect(adapter.calls, 0);

      barrier.complete();
      await held;
      await stop;
      await waitFor(
        () => adapter.calls == 1,
        reason: 'the later Send starts after the Stop',
      );
      hold.complete();
      adapter.holdNext = null;
      await send;

      final terminal = await terminalFor('req-1');
      expect(terminal.message.content, contains('ok'));
      expect(
        responses.where(
          (response) =>
              response.message.metadata?['canonical_event_type'] == 'stopped',
        ),
        isEmpty,
        reason: 'the Stop ran before admission and had no owner to stop',
      );
      expect(
        sessions
            .getMessages(sessionId)
            .where(
              (message) =>
                  message.role == MessageRole.user &&
                  message.content == 'hello',
            ),
        hasLength(1),
      );
    },
  );

  test(
    'idle Send-first: the Stop serializes after admission, one outcome',
    () async {
      const sessionId = 's-201-idle-send-first';
      await createSession(sessionId);
      adapter.failFirstCall = false;

      final barrier = Completer<void>();
      final held = orchestrator.stopCoordinatorForTesting
          .serializeSessionOperation(sessionId, () => barrier.future);
      final hold = Completer<void>();
      adapter.holdNext = hold;
      final send = orchestrator.handleEvent(think(sessionId, 'req-1', 'hello'));
      for (var i = 0; i < 64; i++) {
        await Future<void>.value();
      }
      expect(
        runtime.findActiveWorkItem(sessionId),
        isNull,
        reason: 'the immediate Send is admitted only inside the shared chain',
      );
      final stop = orchestrator.requestStop(
        sessionId,
        stopRequestId: 'cmd-stop',
        stopRunId: 'req-1',
      );

      barrier.complete();
      await held;
      if (!hold.isCompleted) hold.complete();
      adapter.holdNext = null;
      await stop;
      await send;

      final work = runtime.workItems
          .findAllWorkItems(sessionId)
          .where((item) => item.requestId == 'req-1')
          .toList(growable: false);
      expect(work, hasLength(1), reason: 'one durable admission, never two');
      final answered = responses.any(
        (response) =>
            response.isComplete &&
            response.message.role == MessageRole.assistant &&
            (response.message.content ?? '').contains('ok') &&
            response.runId == 'req-1',
      );
      final cancelled = work.single.state == SessionWorkState.cancelled;
      expect(
        cancelled != answered,
        isTrue,
        reason: 'exactly one clear outcome: stopped or answered, never lost',
      );
      final userRows = sessions
          .getMessages(sessionId)
          .where(
            (message) =>
                message.role == MessageRole.user && message.content == 'hello',
          )
          .toList(growable: false);
      expect(
        userRows.length,
        lessThanOrEqualTo(1),
        reason: 'the message is never duplicated',
      );
      if (cancelled) {
        expect(
          responses.where(
            (response) =>
                response.message.metadata?['canonical_event_type'] ==
                    'stopped' &&
                (response.message.metadata?['canonical_payload']
                        as Map?)?['run_id'] ==
                    'req-1',
          ),
          hasLength(1),
          reason: 'a stopped Send has one explicit outcome, never silence',
        );
      }
      expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
    },
  );

  test('Parked unresolved tool writes one ordered durable call/result pair',
      () async {
    const sessionId = 's-63-parked-tool';
    await createSession(sessionId);
    await seedParkedOwnerWithUnresolvedTool(sessionId);
    await reopen();
    expect(adapter.calls, 0, reason: 'reopening never dispatches the park');

    // The parked request already spent the provider's failing first call.
    adapter.calls = 1;
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    final terminal = await terminalFor('req-2');
    expect(terminal.message.metadata?['error_code'], isNull);

    final durable = sessions.getMessages(sessionId);
    final callIndex = durable.indexWhere(
      (message) => message.role == MessageRole.assistant &&
          (message.toolCalls ?? const <ToolCall>[]).any(
            (call) => call.id == 'tool-parked',
          ),
    );
    final resultIndexes = [
      for (var i = 0; i < durable.length; i++)
        if (durable[i].role == MessageRole.tool &&
            durable[i].toolCallId == 'tool-parked')
          i,
    ];
    expect(callIndex, isNonNegative);
    expect(resultIndexes, hasLength(1), reason: 'exactly one durable result');
    expect(
      resultIndexes.single,
      greaterThan(callIndex),
      reason: 'the result follows its call',
    );
    final result = durable[resultIndexes.single];
    expect(result.metadata?['status'], 'cancelled');
    expect(result.metadata?['is_error'], isTrue);

    final wire = adapter.histories.last;
    final wireResultIndex = wire.indexWhere(
      (message) => message.role == MessageRole.tool &&
          message.toolCallId == 'tool-parked',
    );
    final wireCallIndex = wire.indexWhere(
      (message) => message.role == MessageRole.assistant &&
          (message.toolCalls ?? const <ToolCall>[]).any(
            (call) => call.id == 'tool-parked',
          ),
    );
    expect(wireResultIndex, greaterThan(wireCallIndex));
    expect(
      runtime.findWorkItem('work-req-parked')?.state,
      SessionWorkState.cancelled,
    );
    expect(runtime.findNotice(sessionId), isNull);
  });

  test('replacement names the background cards its stop keeps', () async {
    const sessionId = 's-63-kept-bg';
    await createSession(sessionId);
    await seedParkedOwnerWithUnresolvedTool(sessionId);
    state.db.execute(
      "INSERT OR IGNORE INTO sessions (session_id, model, created_at, updated_at) "
      "VALUES ('$sessionId', '$modelId', '2026-12-23', '2026-12-23')",
    );
    final checkpoints = SuspendedCheckpointRepository(state);
    SuspendedCheckpoint checkpoint(String requestId, String toolCallId) =>
        SuspendedCheckpoint(
          checkpointId: 'cp-$requestId',
          sessionId: sessionId,
          requestId: requestId,
          toolCallId: toolCallId,
          toolName: 'shell_execute',
          status: 'awaiting_permission',
          toolArguments: const {'command': 'sleep 60'},
          permissionPayload: const {'tool_name': 'shell_execute'},
          createdAt: DateTime.utc(2026, 12, 23),
          updatedAt: DateTime.utc(2026, 12, 23),
        );
    checkpoints.saveSuspendedCheckpoint(checkpoint('perm-bg', 'tool-bg'));
    checkpoints.saveSuspendedCheckpoint(checkpoint('perm-fg', 'tool-parked'));
    runtime.backgroundTasks.insertTask(
      BackgroundToolTaskRecord(
        taskId: 'task-bg',
        sessionId: sessionId,
        toolCallId: 'tool-bg',
        toolName: 'shell_execute',
        runId: 'run-bg',
        generation: 1,
        status: BackgroundToolTaskStatus.running,
        movedAt: DateTime.utc(2026, 12, 23),
        createdAt: DateTime.utc(2026, 12, 23),
        updatedAt: DateTime.utc(2026, 12, 23),
      ),
    );
    await reopen();
    adapter.calls = 1;

    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await terminalFor('req-2');

    final stopped = responses
        .map((response) => response.message.metadata)
        .whereType<Map<String, dynamic>>()
        .singleWhere(
          (metadata) => metadata['canonical_event_type'] == 'stopped',
        );
    final payload = stopped['canonical_payload'] as Map<String, dynamic>;
    expect(payload['kept_request_ids'], unorderedEquals(['perm-bg']));
    expect(
      checkpoints.getSuspendedCheckpointByRequestId('perm-bg'),
      isNotNull,
      reason: 'the card of a task still running in the background survives',
    );
    expect(checkpoints.getSuspendedCheckpointByRequestId('perm-fg'), isNull);
  });

  test('replacement rollback retains Retry; same-ID resend carries once',
      () async {
    const sessionId = 's-63-rollback';
    await createSession(sessionId);
    await seedParkedOwnerWithUnresolvedTool(sessionId);
    await reopen();

    state.db.execute('''
      CREATE TRIGGER fail_notice_delete
      BEFORE DELETE ON session_runtime_notices
      BEGIN
        SELECT RAISE(ABORT, 'notice delete blocked');
      END;
    ''');
    await expectLater(
      orchestrator.handleEvent(think(sessionId, 'req-2', 'second')),
      completes,
    );
    state.db.execute('DROP TRIGGER fail_notice_delete');

    // The response stream delivers asynchronously: let the refusal that the
    // rolled-back settlement published reach its listener before asserting.
    await pumpEventQueue();

    expect(
      runtime.findNotice(sessionId),
      isNotNull,
      reason: 'the Retry notice survives the rolled-back settlement',
    );
    expect(
      runtime.findActiveWorkItem(sessionId)?.state,
      SessionWorkState.blocked,
    );
    expect(runtime.workItems.findByRequestId(sessionId, 'req-2'), isNull);
    expect(
      sessions
          .getMessages(sessionId)
          .where((message) => message.toolCallId == 'tool-parked'),
      isEmpty,
      reason: 'the tool pair commits only with the whole aggregate',
    );
    final refusals = responses.where(
      (response) =>
          (response.message.metadata?['canonical_payload']
              as Map?)?['code'] ==
          'replacement_refused',
    );
    expect(refusals, hasLength(1));
    expect(
      (refusals.single.message.metadata!['canonical_payload'] as Map)['request_id'],
      'req-2',
      reason: 'the refusal is correlated with the Send',
    );
    expect(
      responses.where(
        (response) =>
            response.message.metadata?['canonical_event_type'] == 'stopped' ||
            response.message.metadata?['queued'] == true,
      ),
      isEmpty,
      reason: 'a rolled-back settlement emits no queued or stopped event',
    );

    // The parked request already spent the provider's failing first call.
    adapter.calls = 1;
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    final terminal = await terminalFor('req-2');
    expect(terminal.message.metadata?['error_code'], isNull);
    expect(
      runtime.workItems
          .findAllWorkItems(sessionId)
          .where((item) => item.requestId == 'req-2'),
      hasLength(1),
      reason: 'the same request id carries once',
    );
    expect(
      userContents(adapter.histories.last).where((text) => text == 'second'),
      hasLength(1),
    );
  });

  test(
    'post-stream overload reopens blocked, no timer, carries both inputs once',
    () async {
      const sessionId = 's-63-overload';
      await createSession(sessionId);
      adapter.partialThenOverload = true;

      await orchestrator.handleEvent(think(sessionId, 'req-1', 'first'));
      await waitFor(
        () =>
            recovery.activeNotice(sessionId)?.status ==
                RuntimeNoticeStatus.blocked &&
            adapter.calls == 1,
        reason: 'the terminal overload parks the streamed turn',
      );
      expect(
        recovery.activeNotice(sessionId)?.resumeAt,
        isNull,
        reason: 'a parked overload owns no deadline',
      );
      expect(
        sessions.getMessages(sessionId).last.metadata?['interrupted'],
        isTrue,
        reason: 'the streamed text is kept as interrupted context',
      );

      // Reopen with a fresh recovery service. A deadline in the past would
      // dispatch at once if the parked notice armed any timer.
      await responseSub.cancel();
      orchestrator.dispose();
      recovery = RuntimeRecoveryService(
        getIt<ProviderInstanceRepository>(),
        ProviderRateLimiter(),
      )..attachPersistedState(runtime);
      getIt.registerSingleton<RuntimeRecoveryService>(recovery);
      final reopened = SessionRunOrchestrator();
      getIt.registerSingleton<SessionRunOrchestrator>(reopened);
      responses = [];
      responseSub = reopened.responses.listen(responses.add);
      await reopened.restorePersistedState();
      orchestrator = reopened;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final hydrated = runtime.findNotice(sessionId);
      expect(hydrated?.status, 'blocked');
      expect(
        hydrated?.resumeAt,
        isNull,
        reason: 'a parked overload persists no deadline to arm a timer',
      );
      expect(
        recovery.activeNotice(sessionId),
        isNull,
        reason: 'a blocked notice stays durable-only, so no timer owns it',
      );
      expect(adapter.calls, 1, reason: 'nothing dispatches before Send');

      adapter.calls = 1;
      await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
      final terminal = await terminalFor('req-2');
      expect(terminal.message.metadata?['error_code'], isNull);

      final wire = adapter.histories.last;
      expect(userContents(wire), ['first', 'second']);
      final partialIndex = wire.indexWhere(
        (message) =>
            message.role == MessageRole.assistant &&
            message.content == 'partial answer',
      );
      final secondIndex = wire.indexWhere(
        (message) =>
            message.role == MessageRole.user && message.content == 'second',
      );
      expect(partialIndex, isNonNegative);
      expect(partialIndex, lessThan(secondIndex));
      expect(
        wire.where((message) => message.content == 'partial answer'),
        hasLength(1),
        reason: 'the interrupted text is carried exactly once',
      );
    },
  );

  test('reopen before and after the replacement commit', () async {
    const sessionId = 's-63-reopen';
    await createSession(sessionId);
    await seedParkedOwnerWithUnresolvedTool(sessionId);

    // Before commit: a reopen restores the park but dispatches nothing.
    await reopen();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(adapter.calls, 0);
    expect(
      runtime.findActiveWorkItem(sessionId)?.state,
      SessionWorkState.blocked,
    );
    expect(orchestrator.hasSuspendedEvent(sessionId), isTrue);
    expect(runtime.findNotice(sessionId), isNotNull);

    // The Send commits the replacement and drains the new queued turn. The
    // parked request already spent the provider's failing first call.
    adapter.calls = 1;
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await terminalFor('req-2');
    expect(adapter.calls, 2);

    // After commit: a reopen has nothing to replay or dispatch.
    await reopen();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(adapter.calls, 2, reason: 'no second dispatch after the commit');
    expect(orchestrator.hasSuspendedEvent(sessionId), isFalse);
    expect(runtime.findNotice(sessionId), isNull);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-parked')?.state,
      SessionWorkState.cancelled,
    );
  });

  test('fresh database images before and after the replacement commit',
      () async {
    const sessionId = 's-63-images';
    final stateHome = '${tempDir.path}/state-images';
    Directory(stateHome).createSync(recursive: true);
    state.dispose();
    await boot(AgentStateDatabase.atPath(stateHome));
    await createSession(sessionId);
    await seedParkedOwnerWithUnresolvedTool(sessionId);

    // Before image: a fresh connection restores the park and dispatches
    // nothing; the owner, notice and history are exactly as committed.
    await reopenFromDisk(stateHome);
    await pumpEventQueue();
    expect(adapter.calls, 0);
    expect(
      runtime.findActiveWorkItem(sessionId)?.state,
      SessionWorkState.blocked,
    );
    expect(runtime.findNotice(sessionId), isNotNull);
    expect(runtime.workItems.findByRequestId(sessionId, 'req-2'), isNull);

    // Commit image: a storage fault stops the drain right after the settlement
    // commits - the exact picture of a crash between commit and drain.
    state.db.execute('CREATE TABLE claim_fault (id INTEGER PRIMARY KEY)');
    state.db.execute('INSERT INTO claim_fault (id) VALUES (1)');
    state.db.execute('''
      CREATE TRIGGER fail_claim
      BEFORE UPDATE ON session_work_items
      WHEN NEW.state = 'running' AND OLD.state = 'queued'
        AND (SELECT COUNT(*) FROM claim_fault) > 0
      BEGIN
        SELECT RAISE(ABORT, 'claim blocked');
      END;
    ''');
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    state.db.execute('DELETE FROM claim_fault');
    expect(adapter.calls, 0, reason: 'the drain could not claim');
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-parked')?.state,
      SessionWorkState.cancelled,
    );
    expect(runtime.findNotice(sessionId), isNull);
    final carrying = runtime.workItems
        .findAllWorkItems(sessionId)
        .where((item) => item.requestId == 'req-2');
    expect(carrying, hasLength(1));
    expect(carrying.single.state, SessionWorkState.queued);

    // After image: another fresh connection drains that queued row once.
    await reopenFromDisk(stateHome, failFirstProviderCall: false);
    final terminal = await terminalFor('req-2');
    expect(terminal.message.metadata?['error_code'], isNull);
    expect(adapter.calls, 1, reason: 'exactly one carrying dispatch');
    expect(userContents(adapter.histories.last), ['first', 'second']);
    expect(
      runtime.workItems
          .findAllWorkItems(sessionId)
          .where((item) => item.requestId == 'req-2'),
      hasLength(1),
    );
  });

  test('a new message during the countdown cancels the wait and starts',
      () async {
    const sessionId = 's-254-message-first';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    final retryTimer = await parkInRetryWait(sessionId, timers);

    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    final second = await terminalFor('req-2');

    expect(second.message.metadata?['error_code'], isNull);
    expect(second.message.content, contains('ok'));
    expect(retryTimer.isActive, isFalse, reason: 'the countdown is cancelled');
    expect(recovery.activeNotice(sessionId), isNull);
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
      SessionWorkState.cancelled,
      reason: 'the waiting request is cancelled once',
    );
    expect(adapter.calls, 2, reason: 'the waiting request never runs again');
    expect(userContents(adapter.histories.last), ['first', 'second']);

    retryTimer.fire();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      adapter.calls,
      2,
      reason: 'a stale timer cannot start the replaced request',
    );
  });

  test('when the countdown ends first the old request answers, then the '
      'message runs', () async {
    const sessionId = 's-254-countdown-first';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    final retryTimer = await parkInRetryWait(sessionId, timers);

    clock.advance(const Duration(seconds: 20));
    retryTimer.fire();
    await waitFor(
      () => adapter.calls == 2,
      reason: 'the countdown resumed the old request',
    );
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await terminalFor('req-2');

    expect(adapter.histories.map(userContents).toList(), [
      ['first'],
      ['first'],
      ['first', 'second'],
    ], reason: 'the old request answers once, then the message');
    final oldAnswer = responses.indexWhere(
      (response) =>
          response.isComplete &&
          response.runId == 'req-1' &&
          response.message.role == MessageRole.assistant,
    );
    final newAnswer = responses.indexWhere(
      (response) =>
          response.isComplete &&
          response.runId == 'req-2' &&
          response.message.role == MessageRole.assistant,
    );
    expect(oldAnswer, isNonNegative);
    expect(newAnswer, isNonNegative);
    expect(
      oldAnswer,
      lessThan(newAnswer),
      reason: 'no old answer appears after the new turn started',
    );
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
      SessionWorkState.completed,
    );
  });

  test('a scheduled or explicitly queued message keeps the countdown',
      () async {
    const sessionId = 's-254-queued-keeps-wait';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    final retryTimer = await parkInRetryWait(sessionId, timers);

    await orchestrator.handleEvent(
      think(
        sessionId,
        'req-q',
        'scheduled',
        deliveryIntent: MessageDeliveryIntent.queue,
      ),
    );

    expect(retryTimer.isActive, isTrue, reason: 'the countdown survives');
    expect(
      recovery.activeNotice(sessionId)?.status,
      RuntimeNoticeStatus.waiting,
    );
    expect(
      runtime.findActiveWorkItem(sessionId)?.state,
      SessionWorkState.waiting,
      reason: 'a queued send never settles the waiting request',
    );
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-q')?.state,
      SessionWorkState.queued,
    );
    expect(adapter.calls, 1, reason: 'the waiting request did not run');

    // The countdown then resumes the old request and the queued message
    // follows it, exactly as before.
    clock.advance(retryTimer.duration);
    retryTimer.fire();
    await waitFor(() => adapter.calls == 3, reason: 'the wait resumed');
    expect(userContents(adapter.histories[1]).last, 'first');
    expect(userContents(adapter.histories[2]).last, 'scheduled');
  });

  test('the replacement starts ahead of messages queued before it', () async {
    const sessionId = 's-254-ahead-of-queue';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    await parkInRetryWait(sessionId, timers);

    await orchestrator.handleEvent(
      think(
        sessionId,
        'req-q',
        'prequeued',
        deliveryIntent: MessageDeliveryIntent.queue,
      ),
    );
    expect(
      orchestrator.getQueuedEvents(sessionId).map((event) => event.runId),
      ['req-q'],
    );

    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await waitFor(() => adapter.calls == 3, reason: 'both turns ran');
    expect(
      userContents(adapter.histories[1]).last,
      'second',
      reason: 'the replacement is admitted ahead of prequeued work',
    );
    expect(
      userContents(adapter.histories[2]).last,
      'prequeued',
      reason: 'the older queued message follows in its own FIFO order',
    );
    expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
  });

  test('a Stop at the same moment as the replacement stops both', () async {
    const sessionId = 's-254-stop-race';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    final retryTimer = await parkInRetryWait(sessionId, timers);

    // The Send settles and starts the replacement turn; the Stop is issued
    // while that turn is still running, so it owns both requests.
    final hold = Completer<void>();
    adapter.holdNext = hold;
    final send = orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await waitFor(
      () => adapter.calls == 2,
      reason: 'the replacement turn starts before the Stop',
    );
    final stop = orchestrator.requestStop(sessionId);
    hold.complete();
    adapter.holdNext = null;
    await stop;
    await send;
    expect(retryTimer.isActive, isFalse, reason: 'the countdown is cancelled');
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
      SessionWorkState.cancelled,
    );
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-2')?.state,
      SessionWorkState.cancelled,
      reason: 'the Stop still owns the replacement turn',
    );
    expect(
      responses.where(
        (response) =>
            response.isComplete &&
            response.message.role == MessageRole.assistant &&
            response.message.content?.contains('ok') == true,
      ),
      isEmpty,
      reason: 'neither request answers',
    );
    expect(orchestrator.getQueuedEvents(sessionId), isEmpty);
    expect(runtime.findActiveWorkItem(sessionId), isNull);
  });

  test('a rolled-back settlement keeps the countdown and queues nothing',
      () async {
    const sessionId = 's-254-rollback';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    final retryTimer = await parkInRetryWait(sessionId, timers);

    state.db.execute('''
      CREATE TRIGGER fail_notice_delete
      BEFORE DELETE ON session_runtime_notices
      BEGIN
        SELECT RAISE(ABORT, 'notice delete blocked');
      END;
    ''');
    await expectLater(
      orchestrator.handleEvent(think(sessionId, 'req-2', 'second')),
      completes,
    );
    state.db.execute('DROP TRIGGER fail_notice_delete');

    // The response stream delivers asynchronously: let the refusal that the
    // rolled-back settlement published reach its listener before asserting.
    await pumpEventQueue();

    expect(retryTimer.isActive, isTrue, reason: 'the countdown survives');
    expect(
      recovery.activeNotice(sessionId)?.status,
      RuntimeNoticeStatus.waiting,
    );
    expect(
      runtime.findActiveWorkItem(sessionId)?.state,
      SessionWorkState.waiting,
    );
    expect(runtime.workItems.findByRequestId(sessionId, 'req-2'), isNull);
    expect(adapter.calls, 1, reason: 'the waiting request did not run');
    expect(
      responses.where(
        (response) =>
            (response.message.metadata?['canonical_payload']
                as Map?)?['code'] ==
            'replacement_refused',
      ),
      hasLength(1),
      reason: 'the refusal is explicit, never a silent loss',
    );

    // The same Send now settles and starts.
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await terminalFor('req-2');
    expect(adapter.calls, 2);
    expect(retryTimer.isActive, isFalse);
  });

  test('a crash between the settlement commit and the drain runs the message '
      'once', () async {
    const sessionId = 's-254-crash-image';
    final stateHome = '${tempDir.path}/state-254';
    Directory(stateHome).createSync(recursive: true);
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(
      clock,
      timers,
      opened: AgentStateDatabase.atPath(stateHome),
    );
    await createSession(sessionId);
    await parkInRetryWait(sessionId, timers);

    // A storage fault stops the drain right after the settlement commits: the
    // exact picture of a crash between commit and drain.
    state.db.execute('CREATE TABLE claim_fault (id INTEGER PRIMARY KEY)');
    state.db.execute('INSERT INTO claim_fault (id) VALUES (1)');
    state.db.execute('''
      CREATE TRIGGER fail_claim
      BEFORE UPDATE ON session_work_items
      WHEN NEW.state = 'running' AND OLD.state = 'queued'
        AND (SELECT COUNT(*) FROM claim_fault) > 0
      BEGIN
        SELECT RAISE(ABORT, 'claim blocked');
      END;
    ''');
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    state.db.execute('DELETE FROM claim_fault');

    expect(adapter.calls, 1, reason: 'the drain could not claim');
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
      SessionWorkState.cancelled,
      reason: 'the wait is cancelled durably with the message',
    );
    expect(runtime.findNotice(sessionId), isNull);
    final carrying = runtime.workItems
        .findAllWorkItems(sessionId)
        .where((item) => item.requestId == 'req-2');
    expect(carrying, hasLength(1));
    expect(carrying.single.state, SessionWorkState.queued);

    // The next daemon start drains that queued row exactly once.
    await reopenFromDisk(stateHome, failFirstProviderCall: false);
    final terminal = await terminalFor('req-2');
    expect(terminal.message.metadata?['error_code'], isNull);
    expect(adapter.calls, 1, reason: 'exactly one carrying dispatch');
    expect(userContents(adapter.histories.last), ['first', 'second']);
    expect(
      runtime.workItems
          .findAllWorkItems(sessionId)
          .where((item) => item.requestId == 'req-2'),
      hasLength(1),
    );
  });

  test('a rate-limit wait keeps wake-and-resume, never replacement', () async {
    const sessionId = 's-254-rate-limit';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    await seedWaitingRateLimitOwner(sessionId);
    await reopen();
    adapter.failFirstCall = false;

    expect(
      recovery.activeNotice(sessionId)?.status,
      RuntimeNoticeStatus.waiting,
    );
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await terminalFor('req-2');

    expect(adapter.histories.map(userContents).toList(), [
      ['first'],
      ['first', 'second'],
    ], reason: 'the waiting request resumes first, then the message follows');
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
      SessionWorkState.completed,
      reason: 'the throttled request was not replaced',
    );
  });

  test('a usage-limit wait never replaces its request', () async {
    const sessionId = 's-254-usage-limit';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    await seedWaitingRateLimitOwner(
      sessionId,
      waitKind: RuntimeNotice.waitKindUsageWindowReset,
    );
    await reopen();
    adapter.failFirstCall = false;

    expect(
      recovery.activeNotice(sessionId)?.waitKind,
      RuntimeNotice.waitKindUsageWindowReset,
      reason: 'the usage-window hold is the condition under test',
    );
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await terminalFor('req-2');
    expect(adapter.histories.map(userContents).toList(), [
      ['first'],
      ['first', 'second'],
    ], reason: 'the held request resumes first, then the message follows');
    expect(
      runtime.workItems.findByRequestId(sessionId, 'req-1')?.state,
      SessionWorkState.completed,
      reason: 'a usage-window wait is never settled by a new message',
    );
  });

  test('a new message carrying files keeps them on the replacement row',
      () async {
    const sessionId = 's-254-files';
    const attachmentIds = ['att-1', 'att-2'];
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    await parkInRetryWait(sessionId, timers);

    // A storage fault stops the drain right after the settlement commits, so
    // the carrying row can be inspected before its turn claims the files.
    state.db.execute('CREATE TABLE claim_fault (id INTEGER PRIMARY KEY)');
    state.db.execute('INSERT INTO claim_fault (id) VALUES (1)');
    state.db.execute('''
      CREATE TRIGGER fail_claim
      BEFORE UPDATE ON session_work_items
      WHEN NEW.state = 'running' AND OLD.state = 'queued'
        AND (SELECT COUNT(*) FROM claim_fault) > 0
      BEGIN
        SELECT RAISE(ABORT, 'claim blocked');
      END;
    ''');
    await orchestrator.handleEvent(
      think(
        sessionId,
        'req-2',
        'second',
        attachmentIds: attachmentIds,
      ),
    );

    final carrying = runtime.workItems.findByRequestId(sessionId, 'req-2');
    expect(carrying?.state, SessionWorkState.queued);
    expect(
      carrying?.payload['eventMetadata']?['payload']?['attachment_ids'],
      attachmentIds,
      reason: 'the queued row carries the admitted files',
    );
    expect(
      orchestrator
          .getQueuedEvents(sessionId)
          .single
          .turnRequest
          ?.metadata['attachment_ids'],
      attachmentIds,
      reason: 'the in-memory replacement turn keeps the same ordered files',
    );
    expect(adapter.calls, 1, reason: 'the waiting request did not run');

    // The drain retries by itself once the fault is gone; let that turn end
    // before the teardown removes the runner under it.
    state.db.execute('DELETE FROM claim_fault');
    await waitFor(
      () =>
          orchestrator.getQueuedEvents(sessionId).isEmpty &&
          !orchestrator.isSessionBusy(sessionId),
      reason: 'the replacement turn ended',
    );
  });

  test('a pending steer survives the replacement and Send now runs it once',
      () async {
    const sessionId = 's-254-steer-now';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    await parkInRetryWait(sessionId, timers);
    await steerDuringWait(sessionId, 'steer-1', 'earlier steer');

    final hold = Completer<void>();
    adapter.holdNext = hold;
    final send = orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await waitFor(() => adapter.calls == 2, reason: 'the replacement turn runs');

    final after = runtime.pendingInputs.findForSession(sessionId).single;
    expect(
      after.state,
      PendingSteerState.pending,
      reason: 'the steer is never stranded or silently sent',
    );
    expect(after.runId, 'req-1', reason: 'it still belongs to the old request');
    expect(after.text, 'earlier steer');
    expect(
      pendingSteerPayloads().last['state'],
      'pending',
      reason: 'the live projection still shows it',
    );

    final now = orchestrator.sendPendingSteerNow(
      sessionId: sessionId,
      messageId: after.messageId!,
      requestId: 'now-1',
    );
    hold.complete();
    adapter.holdNext = null;
    await now;
    await send;
    await waitFor(() => adapter.calls == 3, reason: 'one promoted turn');
    await waitFor(
      () => !orchestrator.isSessionBusy(sessionId),
      reason: 'the promoted turn ends',
    );
    expect(userContents(adapter.histories[2]).last, 'earlier steer');
    expect(
      runtime.pendingInputs
          .findForSession(sessionId)
          .where((record) => record.state == PendingSteerState.pending),
      isEmpty,
    );
    expect(adapter.calls, 3, reason: 'the steer runs exactly once');
  });

  test('Send now after the replacement turn ended sends the steer once',
      () async {
    const sessionId = 's-254-steer-now-idle';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    await parkInRetryWait(sessionId, timers);
    await steerDuringWait(sessionId, 'steer-1', 'earlier steer');
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await terminalFor('req-2');

    final pending = runtime.pendingInputs.findForSession(sessionId).single;
    expect(pending.state, PendingSteerState.pending);
    await orchestrator.sendPendingSteerNow(
      sessionId: sessionId,
      messageId: pending.messageId!,
      requestId: 'now-1',
    );
    await waitFor(() => adapter.calls == 3, reason: 'one promoted turn');
    await waitFor(
      () => !orchestrator.isSessionBusy(sessionId),
      reason: 'the promoted turn ends',
    );
    expect(userContents(adapter.histories[2]).last, 'earlier steer');
    expect(adapter.calls, 3, reason: 'nothing runs twice');
  });

  test('Delete cancels the pending steer after the replacement turn ended',
      () async {
    const sessionId = 's-254-steer-delete';
    final clock = _FakeClock();
    final timers = <_RecordingTimer>[];
    await bootWithClock(clock, timers);
    await createSession(sessionId);
    await parkInRetryWait(sessionId, timers);
    await steerDuringWait(sessionId, 'steer-1', 'earlier steer');
    await orchestrator.handleEvent(think(sessionId, 'req-2', 'second'));
    await terminalFor('req-2');

    await orchestrator.cancelPendingSteer(
      sessionId: sessionId,
      targetRequestId: 'steer-1',
      commandRequestId: 'del-1',
    );
    expect(
      runtime.pendingInputs
          .findForSession(sessionId)
          .where((record) => record.state == PendingSteerState.pending),
      isEmpty,
      reason: 'the row is cancelled, not left actionable',
    );
    expect(adapter.calls, 2, reason: 'the deleted steer never runs');
  });
}
/// A timer whose firing is driven by the test.
class _RecordingTimer implements Timer {
  final Duration duration;
  final void Function() _callback;
  bool _active = true;

  _RecordingTimer(this.duration, this._callback);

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

/// A clock the test moves instead of waiting.
class _FakeClock {
  _FakeClock([DateTime? start]) : now = start ?? DateTime.now().toUtc();

  DateTime now;

  DateTime call() => now;

  void advance(Duration by) => now = now.add(by);
}
