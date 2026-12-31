/// A finished turn must release its session runtime state, and a streamed
/// answer must not be re-copied per delta.
///
/// Drives the real `SessionRunOrchestrator`, `SessionTurnExecutor`,
/// `AgentRunner`, `SessionManager` and the SQLite-backed durable execution state
/// with a recording adapter. The assertions are on the daemon's own projections,
/// not on a mocked collaborator: after many finished sessions nothing keeps a
/// partial answer, the history cache stays inside its count and retained-text
/// bounds, and the committed answer is exactly the concatenation of the deltas
/// the provider streamed.
library;

import 'dart:async';
import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/core/config.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_protocol_constants.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/session_db.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/sanad_protocol_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

class _RecordingAdapter implements LLMAdapter {
  int calls = 0;

  /// Total characters the adapter streams for one turn.
  int answerChars = 0;

  /// Characters of provider reasoning streamed before the answer.
  int reasoningChars = 0;

  /// Characters per streamed delta; the whole answer is one delta when zero.
  int deltaChars = 0;

  /// Blocks the stream after [gateAfterDeltas] deltas until released; zero
  /// blocks before the first delta, so the answer has shown no text yet.
  Completer<void>? gate;
  int gateAfterDeltas = 0;

  /// The request from which [gate] applies; a later request models a follow-up
  /// model step that has not written its answer yet.
  int gateFromRequest = 1;
  int deltasEmitted = 0;

  /// The provider history of the most recent request.
  List<dynamic> lastStreamHistory = const [];

  /// A tool call the adapter streams instead of answer text.
  ToolCall? toolCall;

  /// Model requests made since the test reset it; a runaway repeat fails loudly
  /// instead of spinning on one core.
  int requests = 0;

  String get expectedAnswer => 'A' * answerChars;

  @override
  Future<AgentResponse> generateResponse(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async => AgentResponse(
    message: Message(role: MessageRole.assistant, content: expectedAnswer),
  );

  @override
  Stream<AgentResponse> generateStream(
    List<dynamic> history, {
    List<dynamic>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    calls++;
    requests++;
    if (requests > 20) {
      throw StateError('model request loop: $requests requests in one turn');
    }
    deltasEmitted = 0;
    lastStreamHistory = List<dynamic>.of(history);
    if (gate != null &&
        gateAfterDeltas == 0 &&
        requests >= gateFromRequest) {
      await gate!.future;
    }
    if (reasoningChars > 0) {
      deltasEmitted++;
      yield AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          reasoning: 'R' * reasoningChars,
        ),
      );
      if (gate != null && deltasEmitted == gateAfterDeltas) {
        await gate!.future;
      }
    }
    final chunkChars = deltaChars <= 0 ? answerChars : deltaChars;
    final chunk = 'A' * chunkChars;
    var remaining = answerChars;
    while (remaining > 0) {
      final size = remaining < chunkChars ? remaining : chunkChars;
      remaining -= size;
      deltasEmitted++;
      yield AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: size == chunkChars ? chunk : 'A' * size,
        ),
      );
      if (gate != null && deltasEmitted == gateAfterDeltas) {
        await gate!.future;
      }
    }
    if (toolCall != null) {
      final call = toolCall!;
      // One tool call per turn: a later model step must not ask for it again.
      toolCall = null;
      yield AgentResponse(
        message: Message(role: MessageRole.assistant, toolCalls: [call]),
      );
    }
  }

  @override
  Future<int> getContextLimit([String? modelOverride]) async => 1 << 20;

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

/// A tool that stays running until its run is cancelled, the way a command
/// blocked on an external step does when the user presses Stop.
class _GatedTool extends BaseTool {
  _GatedTool(this._name);

  final String _name;
  final Completer<void> started = Completer<void>();

  /// Completes the call successfully instead of leaving it to cancellation.
  final Completer<void> release = Completer<void>();

  @override
  ToolSchema get schema =>
      ToolSchema(name: _name, description: 'slow tool', parameters: const {});

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    if (!started.isCompleted) started.complete();
    final scope = context?.cancellationScope;
    if (scope == null) {
      return ToolExecutionResult.text('ran without a cancellable owner');
    }
    await Future.any<void>([release.future, scope.whenCancelled]);
    if (scope.reason != null) {
      return ToolExecutionResult.text(
        'Command cancelled by user.',
        isError: true,
      );
    }
    return ToolExecutionResult.text('tool done');
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

void main() {
  const providerId = 'inst-memory-release';
  const modelId = 'memory-release-model';

  late Directory tempDir;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late _RecordingAdapter adapter;
  late ToolsRegistry registry;
  late _GatedTool gatedTool;
  late _GatedTool viewTool;
  late SessionRunOrchestrator orchestrator;
  late StreamSubscription<GatewayResponse> responseSub;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('memory_release_');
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
        displayName: 'Memory release provider',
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
    getIt.registerSingleton<AuthManager>(AuthManager());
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

    adapter = _RecordingAdapter();
    registry = ToolsRegistry();
    gatedTool = _GatedTool('slow_tool');
    registry.registerTool(gatedTool);
    viewTool = _GatedTool('view_image');
    registry.registerTool(viewTool);
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (runnerSessionId, _) => AgentRunner(
        adapter,
        registry,
        sessions,
        existingSessionId: runnerSessionId,
      ),
    );
    orchestrator = SessionRunOrchestrator();
    getIt.registerSingleton<SessionRunOrchestrator>(orchestrator);
    responseSub = orchestrator.responses.listen((_) {});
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

  Future<void> waitForIdle(String sessionId) async {
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (orchestrator.isSessionBusy(sessionId) &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(
      orchestrator.isSessionBusy(sessionId),
      isFalse,
      reason: 'the turn must finish so its runtime state can be released',
    );
  }

  Future<void> runTurn(String sessionId, String requestId, String message) async {
    final now = DateTime.utc(2026, 11, 9);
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
    await orchestrator.handleEvent(
      GatewayEvent(
        sessionId: sessionId,
        platformId: 'cli_client',
        type: 'message',
        message: Message(role: MessageRole.user, content: message),
        runId: requestId,
        turnRequest: AgentTurnRequest(
          sessionId: sessionId,
          message: message,
          providerInstanceId: providerId,
          model: modelId,
          requestId: requestId,
        ),
        metadata: {
          'command': 'message',
          'payload': {
            'session_id': sessionId,
            'request_id': requestId,
            'message': message,
          },
        },
      ),
    );
    await waitForIdle(sessionId);
  }

  test('many finished sessions keep no partial answer and a bounded cache',
      () async {
    adapter
      ..answerChars = 64 * 1024
      ..deltaChars = 512;
    const sessionsRun = 12;
    for (var i = 0; i < sessionsRun; i++) {
      final sessionId = 's-release-$i';
      await runTurn(sessionId, 'req-release-$i', 'question $i');
      expect(
        sessions.hasInFlightSnapshot(sessionId),
        isFalse,
        reason: 'a finished turn must release its in-flight projection',
      );
      final committed = sessions.getSession(sessionId)!;
      final assistant = committed.messages.last;
      expect(assistant.role, MessageRole.assistant);
      expect(
        assistant.content,
        adapter.expectedAnswer,
        reason: 'the buffered accumulator must commit the whole answer',
      );
    }
    expect(adapter.calls, sessionsRun);
    expect(sessions.historySnapshotCount, lessThanOrEqualTo(8));
    expect(sessions.historySnapshotChars, lessThanOrEqualTo(32 * 1024 * 1024));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a reconnecting Client sees the whole partial answer mid-turn',
      () async {
    adapter
      ..answerChars = 8 * 1024
      ..deltaChars = 512;
    final gate = Completer<void>();
    adapter
      ..gate = gate
      ..gateAfterDeltas = 4;
    const sessionId = 's-mid-turn';
    unawaited(runTurn(sessionId, 'req-mid-turn', 'question'));

    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!sessions.hasInFlightSnapshot(sessionId) &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final snapshot = sessions.getInFlightSnapshot(sessionId);
    expect(snapshot, isNotNull);
    expect(
      (snapshot!['content'] as String).length,
      4 * 512,
      reason: 'the live projection is every delta received so far',
    );

    gate.complete();
    await waitForIdle(sessionId);
    expect(sessions.hasInFlightSnapshot(sessionId), isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
      'stop keeps the part of the answer already shown as one stopped message '
      'that survives reopening and reaches the model', () async {
    adapter
      ..answerChars = 8 * 512
      ..deltaChars = 512;
    final gate = Completer<void>();
    adapter
      ..gate = gate
      ..gateAfterDeltas = 3;
    const sessionId = 's-stopped-reply';
    final responses = <GatewayResponse>[];
    final subscription = orchestrator.responses.listen(responses.add);
    addTearDown(subscription.cancel);

    unawaited(runTurn(sessionId, 'req-stopped', 'question'));
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!sessions.hasInFlightSnapshot(sessionId) &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    await orchestrator.requestStop(sessionId);
    gate.complete();
    await waitForIdle(sessionId);

    final expected = 'A' * (3 * 512);
    final stopped = responses.lastWhere(
      (response) =>
          response.message.metadata?['canonical_event_type'] == 'stopped',
    );
    final stoppedPayload = Map<String, dynamic>.from(
      stopped.message.metadata!['canonical_payload'] as Map,
    );
    final stoppedReply = Map<String, dynamic>.from(
      stoppedPayload['stopped_reply'] as Map,
    );
    expect(stoppedReply['content'], expected);
    expect(stoppedReply['message_id'], isNotEmpty);

    // Durable: a fresh read of the database after reopening holds exactly one
    // assistant message, marked stopped and named by the acknowledgement.
    final reopened = SessionDB.fromState(state);
    final stored = reopened.getMessages(sessionId);
    final assistants = stored
        .where((message) => message.role == MessageRole.assistant)
        .toList();
    expect(
      assistants,
      hasLength(1),
      reason: 'the streamed part is one assistant message, never a second copy',
    );
    expect(assistants.single.content, expected);
    expect(assistants.single.metadata?['stopped'], isTrue);
    expect(assistants.single.metadata?['run_id'], stopped.runId);
    expect(
      assistants.single.metadata?['message_id'],
      stoppedReply['message_id'],
    );
    // Live equals stored, exactly: the acknowledgement publishes the stored
    // partial's own completion instant, never a fresh clock reading.
    expect(assistants.single.metadata?['completed_at'], isNotNull);
    expect(
      stoppedReply['timestamp'],
      assistants.single.metadata?['completed_at'],
    );

    // The next turn's model history carries that text and the one short
    // sentence telling the model the user stopped the answer there.
    adapter
      ..answerChars = 512
      ..gate = null
      ..reasoningChars = 0;
    await runTurn(sessionId, 'req-after-stop', 'continue');
    final carried = adapter.lastStreamHistory
        .cast<Message>()
        .firstWhere(
          (message) =>
              message.role == MessageRole.assistant &&
              (message.content ?? '').contains('AAAA'),
        );
    expect(
      carried.content,
      '$expected\n\n[The user stopped this reply here.]',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('stop before any answer text stores no message and no mark', () async {
    Future<Map<String, dynamic>?> stopSession(
      String sessionId, {
      required int reasoningChars,
      required int gateAfterDeltas,
    }) async {
      adapter
        ..answerChars = 512
        ..deltaChars = 512
        ..reasoningChars = reasoningChars;
      final gate = Completer<void>();
      adapter
        ..gate = gate
        ..gateAfterDeltas = gateAfterDeltas;
      final responses = <GatewayResponse>[];
      final subscription = orchestrator.responses.listen(responses.add);
      addTearDown(subscription.cancel);

      unawaited(runTurn(sessionId, 'req-empty-$sessionId', 'question'));
      final callsBefore = adapter.calls;
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (adapter.calls == callsBefore &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      await orchestrator.requestStop(sessionId);
      gate.complete();
      await waitForIdle(sessionId);

      final stoppedPayload = responses
          .lastWhere(
            (response) =>
                response.message.metadata?['canonical_event_type'] == 'stopped',
          )
          .message
          .metadata!['canonical_payload'] as Map;
      return stoppedPayload['stopped_reply'] as Map<String, dynamic>?;
    }

    // Thinking text is never the answer: only the reasoning stream arrived.
    const thinkingOnly = 's-stop-thinking-only';
    final thinkingReply = await stopSession(
      thinkingOnly,
      reasoningChars: 256,
      gateAfterDeltas: 1,
    );
    expect(thinkingReply, isNull);
    expect(
      sessions
          .getMessages(thinkingOnly)
          .where((message) => message.role == MessageRole.assistant),
      isEmpty,
      reason: 'thinking text is not stored as the answer',
    );

    // Nothing was shown yet: no empty message, no mark on nothing.
    const nothingYet = 's-stop-nothing-yet';
    final emptyReply = await stopSession(
      nothingYet,
      reasoningChars: 0,
      gateAfterDeltas: 0,
    );
    expect(emptyReply, isNull);
    expect(
      sessions
          .getMessages(nothingYet)
          .where((message) => message.role == MessageRole.assistant),
      isEmpty,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
      'stop during a running tool keeps its cancelled result and stores no '
      'stopped reply', () async {
    const callId = 'call-slow-1';
    adapter
      ..answerChars = 0
      ..deltaChars = 0
      ..toolCall = ToolCall(
        id: callId,
        name: 'slow_tool',
        arguments: const {},
      );
    const sessionId = 's-stop-running-tool';
    final responses = <GatewayResponse>[];
    final subscription = orchestrator.responses.listen(responses.add);
    addTearDown(subscription.cancel);

    unawaited(runTurn(sessionId, 'req-tool', 'run the slow tool'));
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!gatedTool.started.isCompleted &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(
      gatedTool.started.isCompleted,
      isTrue,
      reason: 'the tool must run before Stop is requested',
    );

    await orchestrator.requestStop(sessionId);
    await waitForIdle(sessionId);

    final stored = sessions.getMessages(sessionId);
    // The provider history stays valid: the committed tool call keeps exactly
    // one matching result, and no stopped reply is added beside it.
    final call = stored.firstWhere(
      (message) =>
          message.role == MessageRole.assistant &&
          (message.toolCalls?.any((tool) => tool.id == callId) ?? false),
    );
    expect(call.metadata?['stopped'], isNot(true));
    final result = stored.where(
      (message) =>
          message.role == MessageRole.tool &&
          message.toolCallId == callId,
    );
    expect(result, hasLength(1));
    expect(result.single.metadata?['status'], 'cancelled');
    expect(
      stored.where((message) => message.metadata?['stopped'] == true),
      isEmpty,
    );
    final stoppedPayload = Map<String, dynamic>.from(
      responses
              .lastWhere(
                (response) =>
                    response.message.metadata?['canonical_event_type'] ==
                    'stopped',
              )
              .message
              .metadata!['canonical_payload']
          as Map,
    );
    expect(stoppedPayload.containsKey('stopped_reply'), isFalse);

    // A later turn answers a short text and leaves the tool turn untouched.
    adapter.answerChars = 4;
    await runTurn(sessionId, 'req-after-tool', 'continue');
    final last = sessions.getMessages(sessionId).last;
    expect(last.role, MessageRole.assistant);
    expect(last.content, adapter.expectedAnswer);
    expect(last.metadata?['stopped'], isNot(true));
  }, timeout: const Timeout(Duration(minutes: 2)));

  Future<void> waitForToolStart(_GatedTool tool) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!tool.started.isCompleted && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(
      tool.started.isCompleted,
      isTrue,
      reason: 'the tool must run before Stop is requested',
    );
  }

  Future<void> waitForToolResult(String sessionId, String callId) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    bool stored() => sessions.getMessages(sessionId).any(
      (message) =>
          message.role == MessageRole.tool && message.toolCallId == callId,
    );
    while (!stored() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(stored(), isTrue, reason: 'the tool result must be committed');
  }

  /// A committed preamble is stored once, the tool call keeps exactly one
  /// result directly after it, and Stop adds no stopped row beside it.
  void expectPreambleKeptOnce(
    String sessionId, {
    required String callId,
    required String preamble,
    bool cancelled = false,
  }) {
    final stored = sessions.getMessages(sessionId);
    final callIndex = stored.indexWhere(
      (message) =>
          message.role == MessageRole.assistant &&
          (message.toolCalls?.any((tool) => tool.id == callId) ?? false),
    );
    expect(callIndex, isNonNegative, reason: 'the tool call is committed');
    expect(stored[callIndex].content, preamble);
    expect(stored[callIndex].metadata?['stopped'], isNot(true));
    expect(
      stored.where(
        (message) =>
            message.role == MessageRole.assistant &&
            (message.content?.contains(preamble) ?? false),
      ),
      hasLength(1),
      reason: 'the committed preamble is stored once',
    );
    expect(
      stored.where((message) => message.metadata?['stopped'] == true),
      isEmpty,
      reason: 'Stop stores no stopped row for text already committed',
    );
    final results = stored
        .where(
          (message) =>
              message.role == MessageRole.tool && message.toolCallId == callId,
        )
        .toList();
    expect(results, hasLength(1));
    expect(
      stored[callIndex + 1].toolCallId,
      callId,
      reason: 'the tool result stands directly after its call',
    );
    expect(stored[callIndex + 1].role, MessageRole.tool);
    if (cancelled) expect(results.single.metadata?['status'], 'cancelled');
  }

  test(
      'stop while a single view_image call runs stores the streamed preamble '
      'once with its result directly after the call', () async {
    const callId = 'call-view-1';
    adapter
      ..answerChars = 8
      ..deltaChars = 4
      ..toolCall = ToolCall(
        id: callId,
        name: 'view_image',
        arguments: const {},
      );
    const sessionId = 's-stop-view-running';
    unawaited(runTurn(sessionId, 'req-view-1', 'look at the image'));
    await waitForToolStart(viewTool);

    await orchestrator.requestStop(sessionId);
    await waitForIdle(sessionId);

    expectPreambleKeptOnce(
      sessionId,
      callId: callId,
      preamble: adapter.expectedAnswer,
      cancelled: true,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
      'stop after a single view_image result and before the next model step '
      'writes stores no stopped reply', () async {
    const callId = 'call-view-2';
    adapter
      ..answerChars = 8
      ..deltaChars = 4
      ..toolCall = ToolCall(
        id: callId,
        name: 'view_image',
        arguments: const {},
      )
      ..gate = Completer<void>()
      ..gateAfterDeltas = 0
      ..gateFromRequest = 2;
    const sessionId = 's-stop-view-next-step';
    unawaited(runTurn(sessionId, 'req-view-2', 'look at the image'));
    await waitForToolStart(viewTool);
    viewTool.release.complete();
    await waitForToolResult(sessionId, callId);

    await orchestrator.requestStop(sessionId);
    await waitForIdle(sessionId);

    expectPreambleKeptOnce(
      sessionId,
      callId: callId,
      preamble: adapter.expectedAnswer,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
      'stop while an ordinary tool runs stores the streamed preamble once with '
      'its result directly after the call', () async {
    const callId = 'call-slow-preamble';
    adapter
      ..answerChars = 8
      ..deltaChars = 4
      ..toolCall = ToolCall(
        id: callId,
        name: 'slow_tool',
        arguments: const {},
      );
    const sessionId = 's-stop-tool-preamble';
    unawaited(runTurn(sessionId, 'req-slow-preamble', 'run the slow tool'));
    await waitForToolStart(gatedTool);

    await orchestrator.requestStop(sessionId);
    await waitForIdle(sessionId);

    expectPreambleKeptOnce(
      sessionId,
      callId: callId,
      preamble: adapter.expectedAnswer,
      cancelled: true,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
      'a Client that loads the history while a single view_image runs still '
      'gets the full visible text', () async {
    const callId = 'call-view-inflight';
    adapter
      ..answerChars = 8
      ..deltaChars = 4
      ..toolCall = ToolCall(
        id: callId,
        name: 'view_image',
        arguments: const {},
      );
    const sessionId = 's-view-inflight';
    final bridge = SanadProtocolBridge();
    unawaited(runTurn(sessionId, 'req-view-inflight', 'look at the image'));
    await waitForToolStart(viewTool);

    Map<String, dynamic>? emitted;
    await bridge.handleCommand({
      'command': 'get_session_history',
      'payload': {
        'request_id': 'req-history-inflight',
        'session_id': sessionId,
      },
    }, (envelope) async => emitted = envelope);
    final payload = Map<String, dynamic>.from(emitted!['payload'] as Map);
    final inFlight = payload['in_flight'] as Map?;
    expect(
      inFlight?['content'],
      adapter.expectedAnswer,
      reason: 'history load shows the streamed preamble while view_image runs',
    );

    await orchestrator.requestStop(sessionId);
    await waitForIdle(sessionId);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test(
      'stop after an ordinary tool result and before the next model step '
      'writes stores no stopped reply', () async {
    const callId = 'call-slow-next-step';
    adapter
      ..answerChars = 8
      ..deltaChars = 4
      ..toolCall = ToolCall(
        id: callId,
        name: 'slow_tool',
        arguments: const {},
      )
      ..gate = Completer<void>()
      ..gateAfterDeltas = 0
      ..gateFromRequest = 2;
    const sessionId = 's-stop-slow-next-step';
    unawaited(runTurn(sessionId, 'req-slow-next', 'run the slow tool'));
    await waitForToolStart(gatedTool);
    gatedTool.release.complete();
    await waitForToolResult(sessionId, callId);

    await orchestrator.requestStop(sessionId);
    await waitForIdle(sessionId);

    expectPreambleKeptOnce(
      sessionId,
      callId: callId,
      preamble: adapter.expectedAnswer,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
