import 'dart:async';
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
import 'package:sanad_agent/engine/runtime/tool_start_freeze.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/capabilities.dart';
import 'package:sanad_agent/interfaces/runtime/daemon_restart_coordinator.dart';
import 'package:sanad_agent/interfaces/runtime/session_run_orchestrator.dart';
import 'package:test/test.dart';

class _Adapter implements LLMAdapter {
  _Adapter(this.responses);

  final List<Future<AgentResponse> Function()> responses;
  final List<List<Message>> histories = [];
  int calls = 0;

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
    histories.add(List<Message>.of(history));
    final index = calls++;
    if (index >= responses.length) {
      return AgentResponse(
        message: Message(role: MessageRole.assistant, content: 'done'),
      );
    }
    return responses[index]();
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

class _GateTool extends BaseTool {
  _GateTool(this._name, {this.restartReplaySafe = false});

  final String _name;
  final Completer<void> started = Completer<void>();
  final Completer<String> _result = Completer<String>();
  int calls = 0;
  @override
  final bool restartReplaySafe;

  @override
  ToolSchema get schema =>
      ToolSchema(name: _name, description: 'gate tool', parameters: const {});

  void finish([String value = 'ok']) {
    if (!_result.isCompleted) _result.complete(value);
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    calls++;
    if (!started.isCompleted) started.complete();
    return _result.future;
  }

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => ToolExecutionResult.text(await execute(args, context: context));
}

AgentResponse _toolReply(List<String> calls) => AgentResponse(
  message: Message(
    role: MessageRole.assistant,
    toolCalls: [
      for (final id in calls)
        ToolCall(id: id, name: id, arguments: const {}),
    ],
  ),
  isToolCall: true,
);

Future<void> _pump() async {
  for (var i = 0; i < 4; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late Directory tempDir;
  late AgentStateDatabase stateDb;
  late SessionManager sessionManager;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('sanad_restart_freeze_');
    Directory('${tempDir.path}${Platform.pathSeparator}memories')
        .createSync(recursive: true);
    setSanadHomeOverride(tempDir.path);
    stateDb = AgentStateDatabase.inMemory();
    GetIt.I.registerSingleton<AgentStateDatabase>(stateDb);
    sessionManager = SessionManager();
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
    'a freeze holds the second tool of a received reply while the first runs',
    () async {
      final registry = ToolsRegistry();
      final first = _GateTool('tool_a', restartReplaySafe: true);
      final second = _GateTool('tool_b', restartReplaySafe: true);
      registry.registerTool(first);
      registry.registerTool(second);
      final runner = AgentRunner(
        _Adapter([
          () async => _toolReply(['tool_a', 'tool_b']),
          () async => AgentResponse(
            message: Message(role: MessageRole.assistant, content: 'done'),
          ),
        ]),
        registry,
        sessionManager,
      );

      final streaming = runner.streamMessage('start').toList();
      await first.started.future;
      runner.beginControlledRestartDrain();
      first.finish('first ok');
      await _pump();

      expect(second.calls, 0);

      runner.cancelControlledRestartDrain();
      await second.started.future;
      second.finish('second ok');
      await streaming;

      expect(second.calls, 1);
    },
  );

  test('the freeze holds tools in two sessions at once', () async {
    final registry = ToolsRegistry();
    final a1 = _GateTool('a1', restartReplaySafe: true);
    final b1 = _GateTool('b1', restartReplaySafe: true);
    final a2 = _GateTool('a2', restartReplaySafe: true);
    final b2 = _GateTool('b2', restartReplaySafe: true);
    for (final tool in [a1, b1, a2, b2]) {
      registry.registerTool(tool);
    }
    AgentRunner build(List<String> ids) => AgentRunner(
      _Adapter([
        () async => _toolReply(ids),
        () async => AgentResponse(
          message: Message(role: MessageRole.assistant, content: 'done'),
        ),
      ]),
      registry,
      sessionManager,
    );
    final runner1 = build(['a1', 'b1']);
    final runner2 = build(['a2', 'b2']);

    final stream1 = runner1.streamMessage('one').toList();
    final stream2 = runner2.streamMessage('two').toList();
    await Future.wait([a1.started.future, a2.started.future]);
    runner1.beginControlledRestartDrain();
    runner2.beginControlledRestartDrain();
    a1.finish();
    a2.finish();
    await _pump();

    expect(b1.calls, 0);
    expect(b2.calls, 0);

    runner1.cancelControlledRestartDrain();
    runner2.cancelControlledRestartDrain();
    await Future.wait([b1.started.future, b2.started.future]);
    b1.finish();
    b2.finish();
    await Future.wait([stream1, stream2]);

    expect(b1.calls, 1);
    expect(b2.calls, 1);
  });

  test('a held tool never runs when the user stops the session', () async {
    final registry = ToolsRegistry();
    final first = _GateTool('tool_a', restartReplaySafe: true);
    final second = _GateTool('tool_b', restartReplaySafe: true);
    registry.registerTool(first);
    registry.registerTool(second);
    final runner = AgentRunner(
      _Adapter([() async => _toolReply(['tool_a', 'tool_b'])]),
      registry,
      sessionManager,
    );

    final streaming = runner.streamMessage('start').toList();
    await first.started.future;
    runner.beginControlledRestartDrain();
    first.finish(); // completion event is closed after requestStop
    await _pump();
    runner.requestStop();
    first.finish();
    await streaming;
    await _pump();

    expect(second.calls, 0);
  });

  test('a provider reply received during the freeze starts no tool', () async {
    final registry = ToolsRegistry();
    final tool = _GateTool('slow', restartReplaySafe: true);
    registry.registerTool(tool);
    final providerStarted = Completer<void>();
    final providerReply = Completer<AgentResponse>();
    final runner = AgentRunner(
      _Adapter([
        () {
          providerStarted.complete();
          return providerReply.future;
        },
        () async => AgentResponse(
          message: Message(role: MessageRole.assistant, content: 'done'),
        ),
      ]),
      registry,
      sessionManager,
    );

    final streaming = runner.streamMessage('start').toList();
    await providerStarted.future;
    runner.beginControlledRestartDrain();
    providerReply.complete(_toolReply(['slow']));
    await _pump();

    expect(tool.calls, 0);

    runner.cancelControlledRestartDrain();
    await tool.started.future;
    tool.finish();
    await streaming;
  });

  test(
    'a held tool the restart kept from starting reports that it did not run',
    () async {
      final registry = ToolsRegistry();
      final first = _GateTool('tool_a', restartReplaySafe: true);
      final second = _GateTool('tool_b', restartReplaySafe: true);
      registry.registerTool(first);
      registry.registerTool(second);
      final adapter = _Adapter([
        () async => _toolReply(['tool_a', 'tool_b']),
        () async => AgentResponse(
          message: Message(role: MessageRole.assistant, content: 'done'),
        ),
      ]);
      final runner = AgentRunner(adapter, registry, sessionManager);

      final streaming = runner.streamMessage('start').toList();
      await first.started.future;
      runner.beginControlledRestartDrain();
      first.finish('first ok');
      await _pump();

      expect(second.calls, 0);
      runner.admissionGate.toolStartFreeze.release(ToolStartAdmission.notRun);
      await _pump();

      expect(second.calls, 0);
      final notRunResult = runner.history.lastWhere(
        (message) =>
            message.role == MessageRole.tool &&
            message.toolCallId == 'tool_b' &&
            (message.content ?? '').contains('did not run'),
      );
      expect(notRunResult.content ?? '', contains('did not run'));
      expect(notRunResult.content ?? '', isNot(contains('interrupted')));
      expect(notRunResult.metadata?['is_error'], isTrue);
      runner.cancelControlledRestartDrain();
      await streaming;
      expect(second.calls, 0);
    },
  );

  test(
    'restart quiesce releases a held tool as a did-not-run result',
    () async {
      final registry = ToolsRegistry();
      final first = _GateTool('tool_a', restartReplaySafe: true);
      final second = _GateTool('tool_b', restartReplaySafe: true);
      registry.registerTool(first);
      registry.registerTool(second);
      final runner = AgentRunner(
        _Adapter([
          () async => _toolReply(['tool_a', 'tool_b']),
          () async => AgentResponse(
            message: Message(role: MessageRole.assistant, content: 'done'),
          ),
        ]),
        registry,
        sessionManager,
      );
      final orchestrator = SessionRunOrchestrator();
      GetIt.I.registerSingleton<SessionManager>(sessionManager);
      orchestrator.adoptPersistedSuspendedRun(
        sessionId: 'restart-session',
        workItemId: 'restart-work',
        runId: 'restart-run',
        generation: 1,
        agentRunner: runner,
      );

      final streaming = runner.streamMessage('start').toList();
      await first.started.future;
      await orchestrator.beginControlledRestartDrain();
      first.finish('first ok');
      await _pump();

      expect(second.calls, 0);
      await orchestrator.quiesceToolsForRestart(
        stopBlockers: const [
          ControlledRestartBlocker(
            sessionId: 'restart-session',
            toolCallIds: ['tool_a'],
            checkpointRecognized: true,
          ),
        ],
      );

      expect(second.calls, 0);
      expect(
        runner.history.where(
          (message) =>
              message.toolCallId == 'tool_b' &&
              (message.content ?? '').contains('did not run'),
        ),
        hasLength(1),
      );
      orchestrator.cancelControlledRestartDrain();
      await streaming;
      expect(second.calls, 0);
    },
  );

  test(
    'cancelling a prepared restart releases the held tool to run',
    () async {
      final registry = ToolsRegistry();
      final first = _GateTool('tool_a', restartReplaySafe: true);
      final second = _GateTool('tool_b', restartReplaySafe: true);
      registry.registerTool(first);
      registry.registerTool(second);
      final runner = AgentRunner(
        _Adapter([
          () async => _toolReply(['tool_a', 'tool_b']),
          () async => AgentResponse(
            message: Message(role: MessageRole.assistant, content: 'done'),
          ),
        ]),
        registry,
        sessionManager,
      );
      final orchestrator = _RunnerDrainOrchestrator(runner);
      final coordinator = DaemonRestartCoordinator(
        sessionOrchestrator: orchestrator,
        exitDaemon: (_) {},
      );

      final streaming = runner.streamMessage('start').toList();
      await first.started.future;
      final preparing = coordinator.prepareRestart(
        timeout: const Duration(seconds: 30),
      );
      await _pump();
      first.finish('first ok');
      await _pump();

      expect(second.calls, 0);

      orchestrator.checkpoint.complete(ControlledRestartCheckpointResult.safe);
      final preparation = await preparing;
      expect(preparation.accepted, isTrue);

      coordinator.abandonPreparedRestart(preparation);
      await second.started.future;
      second.finish('second ok');
      await streaming;

      expect(second.calls, 1);
    },
  );
}

/// Forwards the coordinator's drain to one runner and answers its checkpoint
/// read only when the test completes [checkpoint].
class _RunnerDrainOrchestrator extends SessionRunOrchestrator {
  _RunnerDrainOrchestrator(this.runner);

  final AgentRunner runner;
  final Completer<ControlledRestartCheckpointResult> checkpoint =
      Completer<ControlledRestartCheckpointResult>();

  @override
  Future<void> beginControlledRestartDrain() async {
    runner.beginControlledRestartDrain();
  }

  @override
  void cancelControlledRestartDrain() {
    runner.cancelControlledRestartDrain();
  }

  @override
  Future<ControlledRestartCheckpointResult> waitForControlledRestartCheckpoint({
    Duration timeout =
        SessionRunOrchestrator.controlledRestartCheckpointTimeout,
    Duration pollInterval =
        SessionRunOrchestrator.controlledRestartCheckpointPollInterval,
    String? requesterSessionId,
    String? requesterToolCallId,
    bool requireRequesterCompletion = false,
  }) => checkpoint.future;
}
