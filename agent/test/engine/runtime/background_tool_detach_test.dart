/// Plan 252ab: a long call moves out of the turn at the fixed move time. The
/// task keeps its own cancellation scope, Stop (the run scope) no longer reaches
/// the process, the model receives the first entry, and the turn can end while
/// the call runs. A foreground call stays exactly as it was.
library;

import 'dart:async';

import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/runtime/interactive_user_input.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/view_image_media_metadata.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/db/runtime/background_tool_task_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:test/test.dart';

class _BackgroundTestTool extends BaseTool {
  _BackgroundTestTool(
    this.toolName, {
    required this.run,
    this.backgroundCapable = true,
  });

  final String toolName;
  final Future<ToolExecutionResult> Function(ToolContext context) run;

  @override
  final bool backgroundCapable;

  @override
  ToolSchema get schema => ToolSchema(
    name: toolName,
    description: 'background test tool',
    parameters: const {'type': 'object'},
  );

  @override
  bool get restartReplaySafe => true;

  /// How many times the tool body started; a moved call must never re-run it.
  int starts = 0;

  /// The arguments the tool body received, for the reserved-argument tests.
  Map<String, dynamic>? lastArguments;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) {
    starts++;
    lastArguments = args;
    return run(context!);
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

/// A card that stays open until its request is cancelled.
class _CardBridge extends PlatformRuntimeBridge {
  final Completer<Map<String, dynamic>> decision = Completer();

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
  }) => decision.future;

  @override
  bool cancelPermissionRequest({
    required String requestId,
    String? sessionId,
    String outcome = 'cancelled',
  }) {
    if (!decision.isCompleted) {
      decision.complete({
        'cancelled': true,
        'allowed': false,
        'outcome': outcome,
      });
    }
    return true;
  }
}

class _RecordingCallbacks extends ToolExecutionCallbacks {
  final Map<String, String> results = {};

  @override
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
  }) async {
    results[toolCall.id] = result;
  }

  @override
  void applyPendingSteerToToolResults(int numToolCalls) {}

  @override
  int currentHistoryLength() => results.length;

  @override
  RouteImageSupport currentImageSupport() => RouteImageSupport.unknown;

  @override
  bool isToolMessagePresent(String toolCallId) => results.containsKey(toolCallId);

  @override
  void saveHistory() {}
}

void main() {
  const sessionId = 'test-session-252ab';
  const workItemId = 'test-work-252ab';
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late ToolBackgroundRegistry background;

  setUp(() {
    getIt.allowReassignment = true;
    state = AgentStateDatabase.inMemory();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
    background = ToolBackgroundRegistry(
      repository: persisted.backgroundTasks,
      moveAfter: const Duration(milliseconds: 30),
    );
    getIt.registerSingleton<ToolBackgroundRegistry>(background);

    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('$sessionId', 'gpt-4o', '2026-12-23', '2026-12-23')
    ''');
    persisted.executionState.enqueueWorkItem(
      workItemId: workItemId,
      sessionId: sessionId,
      state: SessionWorkState.running,
    );
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
    state.dispose();
  });

  RunCancellationScope runScope() => RunCancellationScope(
    sessionId: sessionId,
    runId: 'run-1',
    workItemId: workItemId,
    generation: 1,
  );

  Map<String, dynamic> event({
    required String toolName,
    String? input,
    String? output,
    ViewImageMediaMetadata? media,
    required bool isError,
    required bool isStart,
    String? toolRunId,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
    String? errorCode,
    Map<String, dynamic>? background,
    String? displayError,
    bool? executionStarted,
  }) => {
    'tool_name': toolName,
    'input': input,
    'output': output,
    'is_error': isError,
    'is_start': isStart,
    'tool_run_id': toolRunId,
    'error_code': errorCode,
    'background': background,
  };

  test('a call moved at T1 survives Stop and dies on its own cancel', () async {
    final gate = Completer<ToolExecutionResult>();
    var cleaned = 0;
    final tool = _BackgroundTestTool(
      'background_shell',
      run: (context) {
        context.onExecutionProgress?.call({
          'stdout': 'partial line',
          'stderr': '',
          'process': {'pid': 4242, 'start_identity': 'start-4242'},
        });
        context.cancellationScope!.register('process', () async {
          cleaned++;
          gate.complete(
            ToolExecutionResult.text('Command cancelled by user.', isError: true),
          );
        });
        return gate.future;
      },
    );
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );
    final callbacks = _RecordingCallbacks();
    final events = <Map<String, dynamic>>[];
    final scope = runScope();

    await coordinatorUnderTest.executeToolCalls(
      [ToolCall(id: 'call-bg', name: 'background_shell', arguments: const {})],
      parallel: false,
      callbacks: callbacks,
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
      cancellationScope: scope,
      onToolEvent:
          ({
            required String toolName,
            String? input,
            String? output,
            ViewImageMediaMetadata? media,
            required bool isError,
            required bool isStart,
            String? toolRunId,
            DateTime? startedAt,
            DateTime? terminalAt,
            int? runtimeMs,
            String? errorCode,
            Map<String, dynamic>? background,
            bool? backgroundMove,
            String? displayError,
            bool? executionStarted,
          }) async {
            events.add(
              event(
                toolName: toolName,
                input: input,
                output: output,
                media: media,
                isError: isError,
                isStart: isStart,
                toolRunId: toolRunId,
                startedAt: startedAt,
                terminalAt: terminalAt,
                runtimeMs: runtimeMs,
                errorCode: errorCode,
                background: background,
              ),
            );
          },
    );

    // The batch returned although the tool is still running: the model goes on
    // with the first entry.
    final record = persisted.backgroundTasks
        .findTasksForSession(sessionId)
        .single;
    expect(record.status, isNot(anyOf(
      BackgroundToolTaskStatus.done,
      BackgroundToolTaskStatus.cancelled,
    )));
    expect(record.processFingerprint?['pid'], 4242);
    expect(
      background.task(record.taskId)!.holdsQueue,
      isFalse,
      reason: 'a move releases the queue hold, like a background start',
    );
    expect(
      background.hasRunningTasksFor(sessionId),
      isTrue,
      reason: 'the moved call is still running work, so no completed yet',
    );
    final firstEntry = callbacks.results['call-bg']!;
    expect(firstEntry, startsWith('partial line\n'));
    expect(firstEntry, contains('Still running in the background as task '));
    expect(firstEntry, contains(record.taskId));

    final completion = events.singleWhere((e) => e['is_start'] == false);
    expect(completion['background'], isA<Map<String, dynamic>>());
    final block = completion['background'] as Map<String, dynamic>;
    expect(block['task_id'], record.taskId);
    expect(block['state'], 'running');
    expect(block['moved_at'], isNotNull);

    // Stop owns the run scope. The task's bridge was released at the move, so
    // the process cleanup never runs.
    await scope.cancel();
    expect(cleaned, 0);
    expect(gate.isCompleted, isFalse);

    // The x owns the task scope.
    await background.cancel(record.taskId);
    expect(cleaned, 1);
    expect(
      persisted.backgroundTasks.findTask(record.taskId)!.status,
      BackgroundToolTaskStatus.cancelled,
    );
    expect(background.hasRunningTasksFor(sessionId), isFalse);
    expect(tool.starts, 1, reason: 'the moved call is never re-run');
  });

  test('a foreground call is unchanged with a registry present', () async {
    Future<Map<String, dynamic>> run(bool withRegistry) async {
      if (!withRegistry) {
        getIt.unregister<ToolBackgroundRegistry>();
      }
      final tool = _BackgroundTestTool(
        withRegistry ? 'instant_background' : 'instant_plain',
        run: (_) async => ToolExecutionResult.text('instant result'),
        backgroundCapable: withRegistry,
      );
      final registry = ToolsRegistry()..registerTool(tool);
      final coordinatorUnderTest = ToolExecutionCoordinator(
        sessionId: sessionId,
        registry: registry,
        sessionManager: SessionManager(),
        pluginManager: PluginManager(),
        checkpointCoordinator: ContinuationCheckpointCoordinator(
          sessionId: sessionId,
        ),
      );
      final callbacks = _RecordingCallbacks();
      final events = <Map<String, dynamic>>[];
      await coordinatorUnderTest.executeToolCalls(
        [
          ToolCall(
            id: withRegistry ? 'call-instant-bg' : 'call-instant-plain',
            name: withRegistry ? 'instant_background' : 'instant_plain',
            arguments: const {},
          ),
        ],
        parallel: false,
        callbacks: callbacks,
        ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
        cancellationScope: runScope(),
        onToolEvent:
            ({
              required String toolName,
              String? input,
              String? output,
              ViewImageMediaMetadata? media,
              required bool isError,
              required bool isStart,
              String? toolRunId,
              DateTime? startedAt,
              DateTime? terminalAt,
              int? runtimeMs,
              String? errorCode,
              Map<String, dynamic>? background,
              bool? backgroundMove,
              String? displayError,
              bool? executionStarted,
            }) async {
              events.add(
                event(
                  toolName: toolName,
                  input: input,
                  output: output,
                  media: media,
                  isError: isError,
                  isStart: isStart,
                  toolRunId: toolRunId,
                  startedAt: startedAt,
                  terminalAt: terminalAt,
                  runtimeMs: runtimeMs,
                  errorCode: errorCode,
                  background: background,
                ),
              );
            },
      );
      final completion = events.singleWhere((e) => e['is_start'] == false);
      return {
        'output': completion['output'],
        'is_error': completion['is_error'],
        'background': completion['background'],
        'has_timing': completion['terminal_at'] != null,
        'result': callbacks.results.values.single,
      };
    }

    final withRegistry = await run(true);
    final withoutRegistry = await run(false);

    expect(withRegistry, withoutRegistry);
    expect(withRegistry['output'], 'instant result');
    expect(withRegistry['background'], isNull);
    expect(persisted.backgroundTasks.findTasksForSession(sessionId), isEmpty);
    expect(background.hasRunningTasksFor(sessionId), isFalse);
  });

  test('cancelling one task leaves its sibling running', () async {
    final firstGate = Completer<ToolExecutionResult>();
    final secondGate = Completer<ToolExecutionResult>();
    final tool = _BackgroundTestTool(
      'background_pair',
      run: (context) {
        final gate = context.toolCallId == 'call-first'
            ? firstGate
            : secondGate;
        context.cancellationScope!.register('process', () async {
          if (gate.isCompleted) return;
          if (context.toolCallId == 'call-first') {
            gate.complete(ToolExecutionResult.text('first cancelled', isError: true));
          } else {
            gate.complete(ToolExecutionResult.text('second cancelled', isError: true));
          }
        });
        return gate.future;
      },
    );
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );

    await coordinatorUnderTest.executeToolCalls(
      [
        ToolCall(id: 'call-first', name: 'background_pair', arguments: const {}),
        ToolCall(id: 'call-second', name: 'background_pair', arguments: const {}),
      ],
      parallel: false,
      callbacks: _RecordingCallbacks(),
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
      cancellationScope: runScope(),
    );

    final records = persisted.backgroundTasks.findTasksForSession(sessionId);
    expect(records, hasLength(2));
    final first = records.singleWhere((r) => r.toolCallId == 'call-first');
    final second = records.singleWhere((r) => r.toolCallId == 'call-second');

    await background.cancel(first.taskId);
    expect(
      persisted.backgroundTasks.findTask(first.taskId)!.status,
      BackgroundToolTaskStatus.cancelled,
    );
    expect(
      persisted.backgroundTasks.findTask(second.taskId)!.status,
      BackgroundToolTaskStatus.running,
    );
    expect(
      background.hasRunningTasksFor(sessionId),
      isTrue,
      reason: 'the sibling moved task is still running work',
    );
    expect(secondGate.isCompleted, isFalse);
  });

  test('a call started with background: true never holds the queue', () {
    final task = background.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-bg', name: 'shell', arguments: const {}),
      runId: 'run-1',
      generation: 1,
      startedInBackground: true,
    );

    expect(task.holdsQueue, isFalse);
    expect(
      background.hasRunningTasksFor(sessionId),
      isTrue,
      reason: 'no queue hold, but the work has not ended',
    );
  });

  test('a task waiting for the user releases its hold', () {
    final task = background.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-card', name: 'ask', arguments: const {}),
      runId: 'run-1',
      generation: 1,
    );
    expect(background.hasRunningTasksFor(sessionId), isTrue);

    background.markAwaitingUser(task.taskId);

    expect(task.status, BackgroundToolTaskStatus.awaitingUser);
    expect(background.hasRunningTasksFor(sessionId), isFalse);
  });

  test('Send now releases the hold without cancelling the task', () {
    final task = background.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-long', name: 'shell', arguments: const {}),
      runId: 'run-1',
      generation: 1,
    );
    expect(background.hasRunningTasksFor(sessionId), isTrue);

    background.releaseQueueHoldForSession(sessionId);

    expect(task.holdsQueue, isFalse);
    expect(
      background.hasRunningTasksFor(sessionId),
      isTrue,
      reason: 'Send now frees the queue; the task still runs',
    );
    expect(task.cancellationScope.reason, isNull);
    expect(background.task(task.taskId), same(task));
  });

  test('a foreground background:true call never releases another task hold',
      () {
    final holder = background.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-holder', name: 'shell', arguments: const {}),
      runId: 'run-1',
      generation: 1,
    );
    final backgrounded = background.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-bg', name: 'shell', arguments: const {}),
      runId: 'run-1',
      generation: 1,
      startedInBackground: true,
    );
    expect(holder.holdsQueue, isTrue);
    expect(backgrounded.holdsQueue, isFalse);

    background.release(backgrounded);

    expect(background.hasRunningTasksFor(sessionId), isTrue);
  });

  test('a settled background:true task never releases another task hold',
      () async {
    final holder = background.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-holder', name: 'shell', arguments: const {}),
      runId: 'run-1',
      generation: 1,
    );
    final backgrounded = background.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-bg', name: 'shell', arguments: const {}),
      runId: 'run-1',
      generation: 1,
      startedInBackground: true,
    );
    final gate = Completer<ToolExecutionResult>();
    background.move(backgrounded, future: gate.future);
    gate.complete(ToolExecutionResult.text('done'));
    await backgrounded.settled.future;

    expect(holder.holdsQueue, isTrue);
    expect(background.hasRunningTasksFor(sessionId), isTrue);
  });

  test('a released task never releases a newer task hold when it settles',
      () async {
    final released = background.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-old', name: 'shell', arguments: const {}),
      runId: 'run-1',
      generation: 1,
    );
    background.releaseQueueHoldForSession(sessionId);
    final newer = background.register(
      sessionId: sessionId,
      toolCall: ToolCall(id: 'call-new', name: 'shell', arguments: const {}),
      runId: 'run-1',
      generation: 1,
    );
    final gate = Completer<ToolExecutionResult>();
    background.move(released, future: gate.future);
    gate.complete(ToolExecutionResult.text('done'));
    await released.settled.future;

    expect(newer.holdsQueue, isTrue);
    expect(background.hasRunningTasksFor(sessionId), isTrue);
  });

  test('the reserved background arguments never reach the tool', () async {
    final tool = _BackgroundTestTool(
      'reserved_args',
      run: (_) async => ToolExecutionResult.text('done'),
    );
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );

    await coordinatorUnderTest.executeToolCalls(
      [
        ToolCall(
          id: 'call-reserved',
          name: 'reserved_args',
          arguments: const {
            'own': 1,
            'background': false,
            'background_after_ms': 5000,
            'timeout_ms': 1000,
          },
        ),
      ],
      parallel: false,
      callbacks: _RecordingCallbacks(),
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
      cancellationScope: runScope(),
    );

    expect(tool.lastArguments, {'own': 1});
  });

  test('background true starts at once and ignores the wait', () async {
    final gate = Completer<ToolExecutionResult>();
    final tool = _BackgroundTestTool('start_now', run: (_) => gate.future);
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );
    final callbacks = _RecordingCallbacks();

    await coordinatorUnderTest
        .executeToolCalls(
          [
            ToolCall(
              id: 'call-start-now',
              name: 'start_now',
              arguments: const {
                'background': true,
                'background_after_ms': 600000,
              },
            ),
          ],
          parallel: false,
          callbacks: callbacks,
          ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
          cancellationScope: runScope(),
        )
        .timeout(
          const Duration(seconds: 5),
          onTimeout: () =>
              fail('background: true must not wait for the move timer'),
        );

    // Returned while the call is still running: the reply never waited.
    expect(gate.isCompleted, isFalse);
    expect(
      callbacks.results['call-start-now'],
      contains('Still running in the background as task '),
    );
    final record = persisted.backgroundTasks
        .findTasksForSession(sessionId)
        .single;
    expect(record.status, BackgroundToolTaskStatus.running);

    gate.complete(ToolExecutionResult.text('done later'));
    await background.task(record.taskId)!.settled.future;
  });

  test('a tool that does not opt in is never moved', () async {
    final tool = _BackgroundTestTool(
      'no_opt_in',
      backgroundCapable: false,
      run: (_) async => ToolExecutionResult.text('finished in front'),
    );
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );
    final callbacks = _RecordingCallbacks();

    await coordinatorUnderTest.executeToolCalls(
      [
        ToolCall(
          id: 'call-no-opt-in',
          name: 'no_opt_in',
          arguments: const {'background': true, 'own': 2},
        ),
      ],
      parallel: false,
      callbacks: callbacks,
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
      cancellationScope: runScope(),
    );

    expect(callbacks.results['call-no-opt-in'], 'finished in front');
    expect(tool.lastArguments, {'own': 2});
    expect(persisted.backgroundTasks.findTasksForSession(sessionId), isEmpty);
  });

  test('the coordinator applies background: true at once, ignoring the wait',
      () async {
    final slow = ToolBackgroundRegistry(
      repository: persisted.backgroundTasks,
      moveAfter: const Duration(seconds: 5),
    );
    getIt.unregister<ToolBackgroundRegistry>();
    getIt.registerSingleton<ToolBackgroundRegistry>(slow);
    final gate = Completer<ToolExecutionResult>();
    final tool = _BackgroundTestTool('start_now_252e', run: (_) => gate.future);
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );
    final callbacks = _RecordingCallbacks();

    await coordinatorUnderTest
        .executeToolCalls(
          [
            ToolCall(
              id: 'call-start-now-252e',
              name: 'start_now_252e',
              arguments: const {
                'background': true,
                'background_after_ms': 600000,
              },
            ),
          ],
          parallel: false,
          callbacks: callbacks,
          ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
          cancellationScope: runScope(),
        )
        .timeout(
          const Duration(milliseconds: 500),
          onTimeout: () => fail('background: true waited for the registry default'),
        );

    expect(gate.isCompleted, isFalse);
    expect(
      callbacks.results['call-start-now-252e'],
      contains('Still running in the background as task '),
    );
    final record = persisted.backgroundTasks
        .findTasksForSession(sessionId)
        .single;
    expect(record.status, BackgroundToolTaskStatus.running);

    gate.complete(ToolExecutionResult.text('done later'));
    await slow.task(record.taskId)!.settled.future;
  });

  test('the coordinator applies the call\'s explicit background_after_ms',
      () async {
    final slow = ToolBackgroundRegistry(
      repository: persisted.backgroundTasks,
      moveAfter: const Duration(seconds: 5),
    );
    getIt.unregister<ToolBackgroundRegistry>();
    getIt.registerSingleton<ToolBackgroundRegistry>(slow);
    final gate = Completer<ToolExecutionResult>();
    final tool = _BackgroundTestTool('move_after_252e', run: (_) => gate.future);
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );
    final callbacks = _RecordingCallbacks();
    final stopwatch = Stopwatch()..start();

    await coordinatorUnderTest
        .executeToolCalls(
          [
            ToolCall(
              id: 'call-move-after-252e',
              name: 'move_after_252e',
              arguments: const {'background_after_ms': 60},
            ),
          ],
          parallel: false,
          callbacks: callbacks,
          ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
          cancellationScope: runScope(),
        )
        .timeout(
          const Duration(milliseconds: 1000),
          onTimeout: () => fail('the call ignored background_after_ms'),
        );

    expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(40));
    expect(
      callbacks.results['call-move-after-252e'],
      contains('Still running in the background as task '),
    );
    final record = persisted.backgroundTasks
        .findTasksForSession(sessionId)
        .single;
    gate.complete(ToolExecutionResult.text('done later'));
    await slow.task(record.taskId)!.settled.future;
  });

  test('a timeout of a waiting card reaches the model as a timeout', () async {
    final slow = ToolBackgroundRegistry(
      repository: persisted.backgroundTasks,
      moveAfter: const Duration(minutes: 10),
    );
    getIt.unregister<ToolBackgroundRegistry>();
    getIt.registerSingleton<ToolBackgroundRegistry>(slow);
    final card = _CardBridge();
    final tool = _BackgroundTestTool(
      'card_timeout_252e',
      run: (context) async {
        final answer = await InteractiveUserInput(
          bridge: card,
          checkpointStore: () =>
              SuspendedCheckpointStore(sessionManager: SessionManager()),
          backgroundTasks: slow,
        ).request(
          toolName: 'card_timeout_252e',
          checkpointPrefix: 'card',
          context: context,
          args: const {},
          fields: const {'question': 'Proceed?'},
        );
        return ToolExecutionResult.text('answered: $answer');
      },
    );
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );
    final events = <Map<String, dynamic>>[];

    await coordinatorUnderTest.executeToolCalls(
      [
        ToolCall(
          id: 'call-card-timeout',
          name: 'card_timeout_252e',
          arguments: const {'timeout_ms': 300},
        ),
      ],
      parallel: false,
      callbacks: _RecordingCallbacks(),
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
      cancellationScope: runScope(),
      onToolEvent:
          ({
            required String toolName,
            String? input,
            String? output,
            ViewImageMediaMetadata? media,
            required bool isError,
            required bool isStart,
            String? toolRunId,
            DateTime? startedAt,
            DateTime? terminalAt,
            int? runtimeMs,
            String? errorCode,
            Map<String, dynamic>? background,
            bool? backgroundMove,
            String? displayError,
            bool? executionStarted,
          }) async {
            events.add({
              'is_start': isStart,
              'error_code': errorCode,
              'output': output,
            });
          },
    );

    final completion = events.singleWhere((e) => e['is_start'] == false);
    expect(
      completion['error_code'],
      'timed_out',
      reason: 'the deadline ended the card; it is not an execution error',
    );
  });

  test('a parallel background-capable call moves through the shared wrapper',
      () async {
    final slow = ToolBackgroundRegistry(
      repository: persisted.backgroundTasks,
      moveAfter: const Duration(minutes: 10),
    );
    getIt.unregister<ToolBackgroundRegistry>();
    getIt.registerSingleton<ToolBackgroundRegistry>(slow);
    final gate = Completer<ToolExecutionResult>();
    final tool = _BackgroundTestTool('parallel_bg', run: (_) => gate.future);
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );
    final events = <Map<String, dynamic>>[];

    final batch = coordinatorUnderTest.executeToolCalls(
      [
        ToolCall(
          id: 'call-par-bg',
          name: 'parallel_bg',
          arguments: const {'background': true, 'own': 1},
        ),
      ],
      parallel: true,
      callbacks: _RecordingCallbacks(),
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
      cancellationScope: runScope(),
      onToolEvent:
          ({
            required String toolName,
            String? input,
            String? output,
            ViewImageMediaMetadata? media,
            required bool isError,
            required bool isStart,
            String? toolRunId,
            DateTime? startedAt,
            DateTime? terminalAt,
            int? runtimeMs,
            String? errorCode,
            Map<String, dynamic>? background,
            bool? backgroundMove,
            String? displayError,
            bool? executionStarted,
          }) async {
            events.add({'is_start': isStart, 'background': background});
          },
    );
    // A foreground parallel path would wait for the gate; the wrapper moves.
    await batch.timeout(const Duration(seconds: 5));
    expect(gate.isCompleted, isFalse);
    expect(tool.lastArguments, {'own': 1});

    final record = persisted.backgroundTasks
        .findTasksForSession(sessionId)
        .single;
    final completion = events.singleWhere((e) => e['is_start'] == false);
    expect(completion['background'], isA<Map<String, dynamic>>());
    expect((completion['background'] as Map)['state'], 'running');
    expect((completion['background'] as Map)['task_id'], record.taskId);

    gate.complete(ToolExecutionResult.text('done later'));
    await slow.task(record.taskId)!.settled.future;
  });

  test('a wrong-typed reserved argument is noted on a foreground result',
      () async {
    final tool = _BackgroundTestTool(
      'notes_252e',
      run: (_) async => ToolExecutionResult.text('instant'),
    );
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );
    final callbacks = _RecordingCallbacks();

    await coordinatorUnderTest.executeToolCalls(
      [
        ToolCall(
          id: 'call-notes',
          name: 'notes_252e',
          arguments: const {'background_after_ms': 'abc', 'timeout_ms': 'soon'},
        ),
      ],
      parallel: false,
      callbacks: callbacks,
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
      cancellationScope: runScope(),
    );

    final result = callbacks.results['call-notes']!;
    expect(result, startsWith('background_after_ms must be an integer'));
    expect(result, contains('timeout_ms must be an integer'));
    expect(result, endsWith('instant'));
  });

  test('the coordinator applies the call\'s timeout_ms to its deadline',
      () async {
    final slow = ToolBackgroundRegistry(
      repository: persisted.backgroundTasks,
      moveAfter: const Duration(seconds: 5),
    );
    getIt.unregister<ToolBackgroundRegistry>();
    getIt.registerSingleton<ToolBackgroundRegistry>(slow);
    final gate = Completer<ToolExecutionResult>();
    final tool = _BackgroundTestTool(
      'deadline_252e',
      run: (context) {
        context.cancellationScope!.register('process', () async {
          if (!gate.isCompleted) {
            gate.complete(
              ToolExecutionResult.text(
                'Command timed out.',
                isError: true,
                errorCode: ToolResultErrorCode.timedOut,
              ),
            );
          }
        });
        return gate.future;
      },
    );
    final registry = ToolsRegistry()..registerTool(tool);
    final coordinatorUnderTest = ToolExecutionCoordinator(
      sessionId: sessionId,
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: sessionId,
      ),
    );
    final callbacks = _RecordingCallbacks();
    final events = <Map<String, dynamic>>[];

    await coordinatorUnderTest
        .executeToolCalls(
          [
            ToolCall(
              id: 'call-deadline-252e',
              name: 'deadline_252e',
              arguments: const {'timeout_ms': 80},
            ),
          ],
          parallel: false,
          callbacks: callbacks,
          ctx: (currentTurnStartIndex: 0, currentModelStepId: 'step-1'),
          cancellationScope: runScope(),
          onToolEvent:
              ({
                required String toolName,
                String? input,
                String? output,
                ViewImageMediaMetadata? media,
                required bool isError,
                required bool isStart,
                String? toolRunId,
                DateTime? startedAt,
                DateTime? terminalAt,
                int? runtimeMs,
                String? errorCode,
                Map<String, dynamic>? background,
                bool? backgroundMove,
                String? displayError,
                bool? executionStarted,
              }) async {
                events.add({
                  'is_start': isStart,
                  'error_code': errorCode,
                  'background': background,
                });
              },
        )
        .timeout(
          const Duration(milliseconds: 1000),
          onTimeout: () => fail('the call ignored timeout_ms'),
        );

    final completion = events.singleWhere((e) => e['is_start'] == false);
    expect(completion['error_code'], 'timed_out');
    expect(completion['background'], isNull);
    expect(persisted.backgroundTasks.findTasksForSession(sessionId), isEmpty);
  });

}
