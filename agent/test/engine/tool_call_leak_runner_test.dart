/// Issue #644 — runner continuation decision for leaked tool-call text.
library;

import 'dart:io';

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:test/test.dart';

const _causeKey = 'incomplete_cause';
const _causeValue = 'tool_call_leak';

class _ScriptedAdapter implements LLMAdapter {
  final List<AgentResponse> responses;
  final histories = <List<Message>>[];
  int callCount = 0;

  _ScriptedAdapter(this.responses);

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
    histories.add(List<Message>.from(history));
    if (callCount >= responses.length) {
      return AgentResponse(
        message: Message(role: MessageRole.assistant, content: 'exhausted'),
        finishReason: LLMFinishReason.stop,
      );
    }
    return responses[callCount++];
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

class _ProbeTool extends BaseTool {
  int executions = 0;

  @override
  ToolSchema get schema =>
      ToolSchema(name: 'probe_tool', description: 'probe', parameters: {});

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    executions++;
    return 'probe result';
  }

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => ToolExecutionResult.text(await execute(args, context: context));
}

AgentResponse _leakAttempt(String leadIn) => AgentResponse(
  message: Message(
    role: MessageRole.assistant,
    content: leadIn,
    metadata: const {_causeKey: _causeValue},
  ),
  finishReason: LLMFinishReason.incomplete,
);

AgentResponse _wireCall(String id) => AgentResponse(
  message: Message(
    role: MessageRole.assistant,
    content: '',
    toolCalls: [ToolCall(id: id, name: 'probe_tool', arguments: const {})],
  ),
  isToolCall: true,
  finishReason: LLMFinishReason.toolCalls,
);

void main() {
  late ToolsRegistry registry;
  late SessionManager sessionManager;
  late _ProbeTool tool;
  late Directory tempDir;
  late AgentStateDatabase stateDb;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('sanad_644_');
    Directory('${tempDir.path}${Platform.pathSeparator}memories').createSync(
      recursive: true,
    );
    setSanadHomeOverride(tempDir.path);
    stateDb = AgentStateDatabase.inMemory();
    GetIt.I.registerSingleton<AgentStateDatabase>(stateDb);
    sessionManager = SessionManager();
    registry = ToolsRegistry();
    tool = _ProbeTool();
    registry.registerTool(tool);
  });

  tearDown(() {
    GetIt.I.reset();
    SessionManager.resetForTesting();
    stateDb.dispose();
    setSanadHomeOverride(null);
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  test('stream first leak re-requests once from clean history and discards attempt', () async {
    final adapter = _ScriptedAdapter([
      _leakAttempt('Let me check.\n'),
      _wireCall('call-1'),
      AgentResponse(
        message: Message(role: MessageRole.assistant, content: 'Done'),
        finishReason: LLMFinishReason.stop,
      ),
    ]);
    final runner = AgentRunner(adapter, registry, sessionManager);

    await runner.streamMessage('list files').toList();

    expect(adapter.callCount, 3);
    expect(tool.executions, 1);

    // The retry request comes from clean history with an outbound instruction.
    final retryRequest = adapter.histories[1];
    expect(
      retryRequest.any((message) => (message.content ?? '').contains('Let me check.')),
      isFalse,
    );
    expect(retryRequest.last.role, MessageRole.user);
    expect(
      retryRequest.last.content,
      contains('structured tool call'),
    );

    // Subsequent replay contains the real wire call/result, no rejected attempt,
    // and no persisted retry instruction.
    final replay = adapter.histories[2];
    expect(
      replay.any((message) => (message.content ?? '').contains('Let me check.')),
      isFalse,
    );
    expect(
      replay.any(
        (message) => (message.content ?? '').contains('structured tool call'),
      ),
      isFalse,
    );
    expect(
      replay.any((message) => message.toolCalls?.any((c) => c.id == 'call-1') ?? false),
      isTrue,
    );

    // The recovered final answer is not prefixed with the rejected attempt.
    final finalMessage = runner.history.last;
    expect(finalMessage.role, MessageRole.assistant);
    expect(finalMessage.content, 'Done');
    expect(
      runner.history.any(
        (message) => (message.content ?? '').contains('Let me check.'),
      ),
      isFalse,
    );
  });

  test('non-stream first leak re-requests once and discards attempt', () async {
    final adapter = _ScriptedAdapter([
      _leakAttempt('Let me check.\n'),
      AgentResponse(
        message: Message(role: MessageRole.assistant, content: 'Recovered'),
        finishReason: LLMFinishReason.stop,
      ),
    ]);
    final runner = AgentRunner(adapter, registry, sessionManager);

    final response = await runner.sendMessage('do it');

    expect(adapter.callCount, 2);
    expect(response.content, 'Recovered');
    expect(
      adapter.histories[1].any(
        (message) => (message.content ?? '').contains('Let me check.'),
      ),
      isFalse,
    );
    expect(adapter.histories[1].last.content, contains('structured tool call'));
    expect(
      runner.history.any(
        (message) => (message.content ?? '').contains('Let me check.'),
      ),
      isFalse,
    );
  });

  test('second leak in the same turn throws typed failure without retry', () async {
    final adapter = _ScriptedAdapter([
      _leakAttempt('first\n'),
      _leakAttempt('second\n'),
    ]);
    final runner = AgentRunner(adapter, registry, sessionManager);

    Object? caught;
    try {
      await runner.streamMessage('do it').toList();
    } catch (error) {
      caught = error;
    }

    expect(caught, isNotNull);
    expect(
      caught.toString(),
      'The provider returned tool markup instead of a structured call. '
      'Retry the turn.',
    );
    expect(adapter.callCount, 2);
    expect(
      adapter.histories.any(
        (history) => history.any(
          (message) => (message.content ?? '').contains('second'),
        ),
      ),
      isFalse,
    );
  });

  test('turn-wide leak bound is shared across an intervening tool result', () async {
    final adapter = _ScriptedAdapter([
      _leakAttempt('first\n'),
      _wireCall('call-2'),
      _leakAttempt('second\n'),
    ]);
    final runner = AgentRunner(adapter, registry, sessionManager);

    Object? caught;
    try {
      await runner.streamMessage('do it').toList();
    } catch (error) {
      caught = error;
    }

    expect(caught, isNotNull);
    expect(caught.toString(), contains('Retry the turn.'));
    expect(adapter.callCount, 3);
    expect(tool.executions, 1);
    expect(
      runner.history.any(
        (message) => (message.content ?? '').contains('second'),
      ),
      isFalse,
    );
  });

  test('ordinary incomplete continuation behavior is unchanged', () async {
    final adapter = _ScriptedAdapter([
      AgentResponse(
        message: Message(role: MessageRole.assistant, content: 'Partial'),
        finishReason: LLMFinishReason.incomplete,
      ),
      AgentResponse(
        message: Message(role: MessageRole.assistant, content: 'Complete'),
        finishReason: LLMFinishReason.stop,
      ),
    ]);
    final runner = AgentRunner(adapter, registry, sessionManager);

    await runner.streamMessage('continue').toList();

    expect(adapter.callCount, 2);
    expect(
      adapter.histories[1].any(
        (message) => (message.content ?? '').contains('Partial'),
      ),
      isTrue,
    );
    expect(runner.history.last.content, 'Complete');
  });
}
