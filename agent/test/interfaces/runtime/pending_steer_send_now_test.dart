/// Plan 566 atomic pending-steer send-now and separate steer user rows:
/// drives the real `SessionRunOrchestrator`, durable DB, and runner with a
/// scripted adapter and a cooperatively cancelled gate tool.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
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
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/message_history_identity.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/pending_steer_record.dart';
import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/models/gateway_event.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/local_runtime_orchestrator.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

class _GateTool extends BaseTool {
  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();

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
    await Future.any<void>([
      release.future,
      if (scope != null) scope.whenCancelled,
    ]);
    if (scope != null && !scope.isPublicationOpen) {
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
  int calls = 0;
  final Map<String, int> _promptCalls = {};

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
    final lastUser = history.reversed
        .firstWhere(
          (message) => message.role == MessageRole.user,
          orElse: () => Message(role: MessageRole.user, content: ''),
        )
        .content ??
        '';
    lastUserByCall.add(lastUser);
    _promptCalls[lastUser] = (_promptCalls[lastUser] ?? 0) + 1;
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
    if (lastUser == 'First steer text' || lastUser == 'Second steer text') {
      // Promotion commits every pending root row before dispatch, so the
      // provider history of the first promoted turn already ends with the
      // later promoted root. Answer the two promoted turns in dispatch order.
      final promotedCall =
          (_promptCalls['First steer text'] ?? 0) +
          (_promptCalls['Second steer text'] ?? 0);
      return AgentResponse(
        message: Message(
          role: MessageRole.assistant,
          content: promotedCall == 1
              ? 'First steer answered'
              : 'Second steer answered',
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

class _NoopMcpRuntimeManager extends McpRuntimeManager {
  _NoopMcpRuntimeManager()
    : super(settingsStore: const SanadSettingsStore(homeDirectoryPath: '/tmp'));

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

void main() {
  const providerId = 'inst-send-now';
  const modelId = 'send-now-model';
  const sessionId = 's-send-now';

  late Directory tempDir;
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository runtime;
  late SessionManager sessions;
  late _ScriptedAdapter adapter;
  late _GateTool gateTool;
  late SessionRunOrchestrator orchestrator;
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
    runtime = PersistedRuntimeStateRepository.fromState(state);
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
    gateTool = _GateTool();
    getIt.registerFactoryParam<AgentRunner, String?, dynamic>(
      (runnerSessionId, _) {
        final registry = ToolsRegistry()..registerTool(gateTool);
        return AgentRunner(
          adapter,
          registry,
          sessions,
          existingSessionId: runnerSessionId,
        );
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
    if (!gateTool.release.isCompleted) gateTool.release.complete();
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
  }) => AgentTurnRequest(
    sessionId: sessionId,
    message: message,
    providerInstanceId: providerId,
    model: modelId,
    requestId: requestId,
    deliveryIntent: queue
        ? MessageDeliveryIntent.queue
        : MessageDeliveryIntent.auto,
  );

  GatewayEvent think(
    String requestId, {
    required String message,
    bool queue = false,
  }) => GatewayEvent(
    sessionId: sessionId,
    platformId: 'cli_client',
    type: 'think',
    message: Message(role: MessageRole.user, content: message),
    runId: requestId,
    turnRequest: turnRequest(requestId, message: message, queue: queue),
    metadata: {
      'command': 'think',
      'payload': {
        'session_id': sessionId,
        'request_id': requestId,
        'message': message,
        if (queue) 'delivery_intent': 'queue',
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

  test(
    'send-now atomically interrupts the active tool, promotes pending steers '
    'ahead of older queued work, and serializes duplicate intents',
    () async {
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
        hasLength(2),
      );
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
            r.message.content == 'First steer answered',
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
      expect(cancelledResponse.message.content, 'Command cancelled by user.');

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

      // Promoted turns ran ahead of the older FIFO queued message.
      expect(adapter.lastUserByCall, hasLength(4));
      expect(adapter.lastUserByCall[0], 'Use gate tool');
      expect(adapter.lastUserByCall[1], 'Second steer text');
      expect(adapter.lastUserByCall[2], 'Second steer text');
      expect(adapter.lastUserByCall[3], 'Queued old text');
      int answerIndex(String content) => responses.indexWhere(
        (r) =>
            r.message.role == MessageRole.assistant &&
            r.message.content == content,
      );
      expect(answerIndex('First steer answered'), greaterThan(resultIndex));
      expect(
        answerIndex('Second steer answered'),
        greaterThan(answerIndex('First steer answered')),
      );
      expect(
        answerIndex('Queued old answered'),
        greaterThan(answerIndex('Second steer answered')),
      );

      final messages = persistedMessages();
      final cancelledTool = messages.firstWhere(
        (m) => m.role == MessageRole.tool && m.toolCallId == 'gate-call-1',
      );
      expect(cancelledTool.content, 'Command cancelled by user.');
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
        expect(identity.turnId, isNotEmpty);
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
      expect(delivered2.state, PendingSteerState.delivered);
      expect(delivered2.deliveryMode, 'user_row');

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
          .toList()
        ..sort((a, b) => a.sequence.compareTo(b.sequence));
      expect(promotedWork.map((item) => item.requestId).toList(), [
        'req-steer-1',
        'req-steer-2',
      ]);
      final queuedOld = workItems.firstWhere(
        (item) => item.requestId == 'req-queued-old',
      );
      expect(queuedOld.sequence, greaterThan(promotedWork.last.sequence));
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
}
