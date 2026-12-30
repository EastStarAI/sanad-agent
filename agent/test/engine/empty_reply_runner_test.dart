/// Issue #1005 — runner repeats a provider reply with no text and no tool call.
library;

import 'dart:async';
import 'dart:io';

import 'package:get_it/get_it.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/models/agent_response.dart';
import 'package:sanad_agent/core/models/llm_provider_state.dart';
import 'package:sanad_agent/core/models/message.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/provider_runtime/provider_instance_repository.dart';
import 'package:sanad_agent/core/provider_runtime/provider_rate_limiter.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_failure_reason.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_notice.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_exception.dart';
import 'package:sanad_agent/core/provider_runtime/runtime_recovery_service.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/engine/adapters/llm_adapter.dart';
import 'package:sanad_agent/engine/adapters/llm_request_options.dart';
import 'package:sanad_agent/engine/agent_runner.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/plugins/base_plugin.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:test/test.dart';

class _ChangingContext extends BasePlugin {
  @override
  String get name => 'changing_context';
  @override
  String get description => 'Adds fresh provider-only context';
  int _projection = 0;

  @override
  Future<List<Message>> preExecution(List<Message> history) async => [
    ...history,
    Message(role: MessageRole.system, content: 'Context ${++_projection}'),
  ];
}

class _ScriptedAdapter implements LLMAdapter {
  final List<AgentResponse> responses;
  final List<List<Message>> histories = [];
  void Function(int call)? onCall;
  int callCount = 0;
  int silentStreamCalls = 0;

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
    callCount += 1;
    onCall?.call(callCount);
    if (callCount > responses.length) {
      return AgentResponse(
        message: Message(role: MessageRole.assistant, content: 'exhausted'),
        finishReason: LLMFinishReason.stop,
      );
    }
    return responses[callCount - 1];
  }

  @override
  Stream<AgentResponse> generateStream(
    List<Message> history, {
    List<ToolSchema>? tools,
    String? modelOverride,
    LLMRequestOptions options = const LLMRequestOptions(),
  }) async* {
    if (silentStreamCalls > 0) {
      silentStreamCalls -= 1;
      histories.add(List<Message>.from(history));
      callCount += 1;
      onCall?.call(callCount);
      return;
    }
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
    executions += 1;
    return 'probe result';
  }

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => ToolExecutionResult.text(await execute(args, context: context));
}

AgentResponse _empty({
  String? reasoning,
  LLMFinishReason finishReason = LLMFinishReason.stop,
  Map<String, dynamic>? usage,
}) => AgentResponse(
  message: Message(
    role: MessageRole.assistant,
    reasoning: reasoning,
    finishReason: finishReason,
  ),
  usage: usage,
  finishReason: finishReason,
);

AgentResponse _text(String text, {Map<String, dynamic>? usage}) =>
    AgentResponse(
      message: Message(role: MessageRole.assistant, content: text),
      usage: usage,
      finishReason: LLMFinishReason.stop,
    );

AgentResponse _leakAttempt() => AgentResponse(
  message: Message(
    role: MessageRole.assistant,
    content: 'Leaked partial',
    metadata: const {'incomplete_cause': 'tool_call_leak'},
  ),
  finishReason: LLMFinishReason.incomplete,
);

AgentResponse _mediaOnly() => AgentResponse(
  message: Message(
    role: MessageRole.assistant,
    metadata: const {
      'media': {'media_id': 'img-1'},
    },
  ),
);

AgentResponse _reasoningWithState() => AgentResponse(
  message: Message(
    role: MessageRole.assistant,
    reasoning: 'Thinking',
    providerState: const LLMProviderState(
      namespace: 'test',
      issuer: 'test',
      data: {'reply_id': 'r-1'},
    ),
  ),
  finishReason: LLMFinishReason.stop,
);

AgentResponse _toolCall(String id) => AgentResponse(
  message: Message(
    role: MessageRole.assistant,
    content: '',
    toolCalls: [ToolCall(id: id, name: 'probe_tool', arguments: const {})],
  ),
  isToolCall: true,
  finishReason: LLMFinishReason.toolCalls,
);

List<String?> _requestContents(List<Message> history) =>
    history.map((message) => message.content).toList(growable: false);

bool _isEmptyStoredAssistant(Message message) =>
    message.role == MessageRole.assistant &&
    (message.content ?? '').isEmpty &&
    (message.toolCalls?.isEmpty ?? true) &&
    (message.reasoning?.isEmpty ?? true);

void main() {
  late ToolsRegistry registry;
  late _ProbeTool tool;
  late SessionManager sessionManager;
  late Directory tempDir;
  late AgentStateDatabase stateDb;
  late RuntimeRecoveryService recovery;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('sanad_1005_');
    Directory(
      '${tempDir.path}${Platform.pathSeparator}memories',
    ).createSync(recursive: true);
    setSanadHomeOverride(tempDir.path);
    stateDb = AgentStateDatabase.inMemory();
    GetIt.I.registerSingleton<AgentStateDatabase>(stateDb);
    sessionManager = SessionManager();
    registry = ToolsRegistry();
    tool = _ProbeTool();
    registry.registerTool(tool);
    recovery = RuntimeRecoveryService(
      ProviderInstanceRepository.fromDatabase(stateDb.db),
      ProviderRateLimiter(),
    );
    GetIt.I.registerSingleton<RuntimeRecoveryService>(recovery);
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

  test(
    'stream empty reply makes one more request then commits text',
    () async {
      final adapter = _ScriptedAdapter([
        _empty(reasoning: 'thinking'),
        _text('Done'),
      ]);
      final runner = AgentRunner(adapter, registry, sessionManager);

      final chunks = await runner.streamMessage('hello').toList();

      expect(chunks.join(), 'Done');
      expect(adapter.callCount, 2);
      expect(
        _requestContents(adapter.histories[1]),
        _requestContents(adapter.histories[0]),
      );
      expect(
        runner.history.where(
          (m) => m.role == MessageRole.assistant && (m.content ?? '').isEmpty,
        ),
        isEmpty,
      );
      expect(runner.history.last.content, 'Done');
    },
  );

  test(
    'plain empty reply makes one more request then commits text',
    () async {
      final adapter = _ScriptedAdapter([_empty(), _text('Done')]);
      final runner = AgentRunner(adapter, registry, sessionManager);

      final response = await runner.sendMessage('hello');

      expect(response.content, 'Done');
      expect(adapter.callCount, 2);
      expect(
        _requestContents(adapter.histories[1]),
        _requestContents(adapter.histories[0]),
      );
      expect(runner.history.last.content, 'Done');
    },
  );

  test('empty reply then tool call runs the tool once in both paths', () async {
    for (final streaming in [true, false]) {
      tool.executions = 0;
      final adapter = _ScriptedAdapter([
        _empty(),
        _toolCall('call-1'),
        _text('Done'),
      ]);
      final runner = AgentRunner(adapter, registry, sessionManager);

      if (streaming) {
        await runner.streamMessage('use tool').toList();
      } else {
        await runner.sendMessage('use tool');
      }

      expect(adapter.callCount, 3, reason: 'streaming=$streaming');
      expect(tool.executions, 1, reason: 'streaming=$streaming');
      expect(
        _requestContents(adapter.histories[2]).contains('probe result'),
        isTrue,
      );
      expect(runner.history.last.content, 'Done');
    }
  });

  test(
    'three empty replies park on the failure card, Retry resumes at the provider step',
    () async {
      for (final streaming in [true, false]) {
        tool.executions = 0;
        final adapter = _ScriptedAdapter([
          _toolCall('call-retry'),
          _empty(),
          _empty(),
          _empty(),
          _text('Recovered'),
        ]);
        final runner = AgentRunner(adapter, registry, sessionManager);

        Object? caught;
        try {
          if (streaming) {
            await runner.streamMessage('use tool').toList();
          } else {
            await runner.sendMessage('use tool');
          }
        } catch (error) {
          caught = error;
        }

        expect(
          caught,
          isA<RuntimeRecoveryRequired>(),
          reason: 'streaming=$streaming',
        );
        expect(adapter.callCount, 4, reason: 'streaming=$streaming');
        expect(tool.executions, 1, reason: 'streaming=$streaming');
        final notice = recovery.activeNotice(runner.sessionId);
        expect(notice, isNotNull);
        expect(notice!.status, RuntimeNoticeStatus.blocked);
        expect(notice.reason, RuntimeFailureReason.emptyReply);
        expect(notice.actions, contains(RuntimeNoticeAction.retry));
        expect(notice.title.toLowerCase(), contains('empty reply'));
        expect(notice.message, contains('The model returned an empty reply'));
        expect(
          runner.history.where(_isEmptyStoredAssistant),
          isEmpty,
        );

        final chunks = await runner.resumeStream().toList();

        expect(chunks.join(), 'Recovered');
        expect(adapter.callCount, 5, reason: 'Retry sends exactly one request');
        expect(tool.executions, 1, reason: 'the tool is never repeated');
        expect(
          _requestContents(adapter.histories[4]),
          _requestContents(adapter.histories[3]),
        );
      }
    },
  );

  test(
    'reasoning-only reply streams reasoning and still repeats without storing it',
    () async {
      final adapter = _ScriptedAdapter([
        _empty(reasoning: 'Inspecting'),
        _text('Done'),
      ]);
      final runner = AgentRunner(adapter, registry, sessionManager);
      final reasoning = <String>[];

      final chunks = await runner
          .streamMessage('hello', onReasoningDelta: reasoning.add)
          .toList();

      expect(chunks.join(), 'Done');
      expect(reasoning, ['Inspecting']);
      expect(adapter.callCount, 2);
      expect(runner.history.any((m) => m.reasoning == 'Inspecting'), isFalse);
      expect(runner.history.last.content, 'Done');
    },
  );

  test(
    'empty reply after a tool result reprojects context without adding history or rerunning the tool',
    () async {
      for (final streaming in [true, false]) {
        tool.executions = 0;
        final adapter = _ScriptedAdapter([
          _toolCall('call-after'),
          _empty(),
          _text('Done'),
        ]);
        final plugins = PluginManager()..registerPlugin(_ChangingContext());
        final runner = AgentRunner(
          adapter,
          registry,
          sessionManager,
          pluginManager: plugins,
        );

        if (streaming) {
          await runner.streamMessage('use tool').toList();
        } else {
          await runner.sendMessage('use tool');
        }

        expect(adapter.callCount, 3, reason: 'streaming=$streaming');
        expect(tool.executions, 1, reason: 'streaming=$streaming');
        expect(adapter.histories[1].last.content, 'Context 2');
        expect(adapter.histories[2].last.content, 'Context 3');
        expect(
          runner.history
              .where((m) => m.role == MessageRole.user)
              .map((m) => m.content),
          ['use tool'],
        );
        expect(
          runner.history.where((m) => m.role == MessageRole.tool),
          hasLength(1),
        );
        expect(
          runner.history.any((m) => m.content?.startsWith('Context ') ?? false),
          isFalse,
        );
        expect(runner.history.last.content, 'Done');
      }
    },
  );

  test('Stop during a repeat sends no third request and no card', () async {
    for (final streaming in [true, false]) {
      late AgentRunner runner;
      final adapter = _ScriptedAdapter([_empty(), _empty(), _text('Never')]);
      adapter.onCall = (call) {
        if (call == 2) runner.requestStop();
      };
      runner = AgentRunner(adapter, registry, sessionManager);

      if (streaming) {
        await runner.streamMessage('hello').toList();
      } else {
        await runner.sendMessage('hello');
      }

      expect(adapter.callCount, 2, reason: 'streaming=$streaming');
      expect(recovery.activeNotice(runner.sessionId), isNull);
      expect(
        runner.history.any((m) => m.role == MessageRole.assistant),
        isFalse,
      );
    }
  });

  test('empty reply after a leak corrective request repeats the instruction', () async {
    for (final streaming in [true, false]) {
      final adapter = _ScriptedAdapter([
        _leakAttempt(),
        _empty(),
        _text('Done'),
      ]);
      final runner = AgentRunner(adapter, registry, sessionManager);

      if (streaming) {
        await runner.streamMessage('list files').toList();
      } else {
        await runner.sendMessage('list files');
      }

      expect(adapter.callCount, 3, reason: 'streaming=$streaming');
      expect(adapter.histories[1].last.content, contains('structured tool call'));
      expect(adapter.histories[2].last.content, contains('structured tool call'));
      expect(
        _requestContents(adapter.histories[2]),
        _requestContents(adapter.histories[1]),
      );
      expect(runner.history.last.content, 'Done');
      expect(
        runner.history.any(
          (m) => (m.content ?? '').contains('structured tool call'),
        ),
        isFalse,
      );
    }
  });

  test('empty length reply shares the incomplete continuation budget', () async {
    for (final streaming in [true, false]) {
      final adapter = _ScriptedAdapter([
        _empty(finishReason: LLMFinishReason.length),
        _empty(finishReason: LLMFinishReason.length),
        _empty(finishReason: LLMFinishReason.length),
        _empty(finishReason: LLMFinishReason.length),
      ]);
      final runner = AgentRunner(adapter, registry, sessionManager);

      Object? caught;
      try {
        if (streaming) {
          await runner.streamMessage('hello').toList();
        } else {
          await runner.sendMessage('hello');
        }
      } catch (error) {
        caught = error;
      }

      expect(caught, isA<RuntimeRecoveryRequired>(), reason: 'streaming=$streaming');
      expect(adapter.callCount, 4, reason: 'streaming=$streaming');
      final notice = recovery.activeNotice(runner.sessionId);
      expect(notice?.reason, RuntimeFailureReason.emptyReply);
      expect(runner.history.where(_isEmptyStoredAssistant), isEmpty);
    }
  });

  test('media-only reply with unknown finish reason is kept and not repeated', () async {
    for (final streaming in [true, false]) {
      final adapter = _ScriptedAdapter([_mediaOnly()]);
      final runner = AgentRunner(adapter, registry, sessionManager);

      if (streaming) {
        await runner.streamMessage('describe').toList();
      } else {
        await runner.sendMessage('describe');
      }

      expect(adapter.callCount, 1, reason: 'streaming=$streaming');
      expect(recovery.activeNotice(runner.sessionId), isNull);
      final assistant = runner.history.singleWhere(
        (m) => m.role == MessageRole.assistant,
      );
      expect(assistant.metadata?['media'], isNotNull);
    }
  });

  test('reasoning with supplied provider state is kept, not treated as empty', () async {
    for (final streaming in [true, false]) {
      final adapter = _ScriptedAdapter([_reasoningWithState()]);
      final runner = AgentRunner(adapter, registry, sessionManager);

      if (streaming) {
        await runner.streamMessage('think').toList();
      } else {
        await runner.sendMessage('think');
      }

      expect(adapter.callCount, 1, reason: 'streaming=$streaming');
      expect(recovery.activeNotice(runner.sessionId), isNull);
      final assistant = runner.history.singleWhere(
        (m) => m.role == MessageRole.assistant,
      );
      expect(assistant.providerState, isNotNull);
      expect(assistant.reasoning, 'Thinking');
    }
  });

  test('clean stream with no events counts as an empty reply', () async {
    final adapter = _ScriptedAdapter([])..silentStreamCalls = 3;
    final runner = AgentRunner(adapter, registry, sessionManager);

    Object? caught;
    try {
      await runner.streamMessage('hello').toList();
    } catch (error) {
      caught = error;
    }

    expect(caught, isA<RuntimeRecoveryRequired>());
    expect(adapter.callCount, 3);
    expect(
      recovery.activeNotice(runner.sessionId)?.reason,
      RuntimeFailureReason.emptyReply,
    );
    expect(runner.history.where(_isEmptyStoredAssistant), isEmpty);
  });

  test(
    'system-started turn repeats then ends quietly without a card',
    () async {
      final adapter = _ScriptedAdapter([
        _empty(),
        _empty(),
        _empty(),
        _text('Never'),
      ]);
      final runner = AgentRunner(adapter, registry, sessionManager);
      runner.history = [
        Message(
          role: MessageRole.user,
          content: 'background result',
          metadata: const {'origin_kind': 'background_result'},
        ),
      ];
      runner.beginMachineContinuation();

      final chunks = await runner.streamMessage('').toList();

      expect(chunks, isEmpty);
      expect(adapter.callCount, 3);
      expect(recovery.activeNotice(runner.sessionId), isNull);
      expect(
        runner.history.where((m) => m.role == MessageRole.assistant),
        isEmpty,
      );
    },
  );

  test('empty reply usage stays counted in the turn totals', () async {
    final adapter = _ScriptedAdapter([
      _empty(
        usage: const {
          'prompt_tokens': 10,
          'completion_tokens': 5,
          'total_tokens': 15,
        },
      ),
      _text(
        'Done',
        usage: const {
          'prompt_tokens': 7,
          'completion_tokens': 3,
          'total_tokens': 10,
        },
      ),
    ]);
    final runner = AgentRunner(adapter, registry, sessionManager);

    await runner.sendMessage('hello');

    expect(runner.accumulatedUsage['total_tokens'], 25);
  });
}
