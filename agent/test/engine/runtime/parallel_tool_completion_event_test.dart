import 'dart:async';

import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/view_image_media_metadata.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/engine/runtime/tool_output_guard.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:test/test.dart';

/// Issue #490 regression suite: a settled non-media tool in a parallel group
/// publishes its completion descriptor right after its own checkpoint write,
/// without waiting for slow siblings or the group history commit.
class _TestResultTool extends BaseTool {
  _TestResultTool(this.toolName, this._run);

  final String toolName;
  final Future<ToolExecutionResult> Function() _run;

  @override
  ToolSchema get schema => ToolSchema(
    name: toolName,
    description: 'parallel completion test tool',
    parameters: const {'type': 'object'},
  );

  @override
  bool get restartReplaySafe => true;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) => _run();

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

class _FailingCheckpointCoordinator extends ContinuationCheckpointCoordinator {
  _FailingCheckpointCoordinator({
    required super.sessionId,
    required this.failingToolCallId,
    required this.onFailure,
  });

  final String failingToolCallId;
  final void Function() onFailure;
  int attempts = 0;

  @override
  void saveCheckpoint({
    required CheckpointContext ctx,
    List<String>? currentlyExecutingToolCallIds,
    Map<String, String>? additionalToolResults,
    Map<String, ToolExecutionResult>? additionalToolResultsV2,
    Map<String, Map<String, dynamic>>? additionalToolOutputs,
    Map<String, Map<String, dynamic>>? additionalDeferredToolResults,
    Iterable<String>? removeDeferredToolCallIds,
    Iterable<String>? removeRestartTerminalizedToolCallIds,
    Iterable<String>? removeCompletedToolCallIds,
    Iterable<String>? backgroundMoveBlockedToolCallIds,
    Map<String, bool>? toolReplaySafety,
    String? checkpointKind,
    int? resumeHistoryLength,
  }) {
    if (additionalToolResults?.containsKey(failingToolCallId) == true) {
      attempts++;
      onFailure();
      throw StateError('checkpoint write failed for $failingToolCallId');
    }
    super.saveCheckpoint(
      ctx: ctx,
      currentlyExecutingToolCallIds: currentlyExecutingToolCallIds,
      additionalToolResults: additionalToolResults,
      additionalToolResultsV2: additionalToolResultsV2,
      additionalToolOutputs: additionalToolOutputs,
      additionalDeferredToolResults: additionalDeferredToolResults,
      removeDeferredToolCallIds: removeDeferredToolCallIds,
      removeRestartTerminalizedToolCallIds:
          removeRestartTerminalizedToolCallIds,
      removeCompletedToolCallIds: removeCompletedToolCallIds,
      backgroundMoveBlockedToolCallIds: backgroundMoveBlockedToolCallIds,
      toolReplaySafety: toolReplaySafety,
      checkpointKind: checkpointKind,
      resumeHistoryLength: resumeHistoryLength,
    );
  }
}

class _RecordingCallbacks extends ToolExecutionCallbacks {
  final Map<String, String> results = {};
  final List<String> addedOrder = [];
  int historySaveCount = 0;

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
    addedOrder.add(toolCall.id);
  }

  @override
  void applyPendingSteerToToolResults(int numToolCalls) {}

  @override
  int currentHistoryLength() => results.length;

  @override
  RouteImageSupport currentImageSupport() => RouteImageSupport.unknown;

  @override
  bool isToolMessagePresent(String toolCallId) =>
      results.containsKey(toolCallId);

  @override
  void saveHistory() {
    historySaveCount++;
  }
}

void main() {
  const sessionId = 'test-session-490';
  const workItemId = 'test-work-490';
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;

  setUp(() {
    getIt.allowReassignment = true;
    state = AgentStateDatabase.inMemory();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);

    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('$sessionId', 'gpt-4o', '2026-10-18', '2026-10-18')
    ''');
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
    state.dispose();
  });

  ToolExecutionCoordinator buildCoordinator(ToolsRegistry registry) =>
      ToolExecutionCoordinator(
        sessionId: sessionId,
        registry: registry,
        sessionManager: SessionManager(),
        pluginManager: PluginManager(),
        checkpointCoordinator: ContinuationCheckpointCoordinator(
          sessionId: sessionId,
        ),
      );

  Map<String, dynamic> activeMetadata() =>
      persisted.findWorkItem(workItemId)!.continuationMetadata;

  test(
    'a settled sibling publishes its completion before the slow sibling finishes',
    () async {
      persisted.executionState.enqueueWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        state: SessionWorkState.running,
        continuationMetadata: const {},
      );

      final slowGate = Completer<void>();
      final fastCompletion = Completer<void>();
      final completions = <String>[];
      final checkpointAtCompletion = <String, Map<String, dynamic>>{};

      final registry = ToolsRegistry()
        ..registerTool(
          _TestResultTool(
            'fast_read_tool',
            () async => ToolExecutionResult.text('fast-ok'),
          ),
        )
        ..registerTool(
          _TestResultTool('slow_read_tool', () async {
            await slowGate.future;
            return ToolExecutionResult.text('slow-ok');
          }),
        );
      final coordinator = buildCoordinator(registry);
      final callbacks = _RecordingCallbacks();

      final batch = coordinator.executeToolCalls(
        [
          ToolCall(
            id: 'call-fast',
            name: 'fast_read_tool',
            arguments: const {},
          ),
          ToolCall(
            id: 'call-slow',
            name: 'slow_read_tool',
            arguments: const {},
          ),
        ],
        parallel: true,
        callbacks: callbacks,
        ctx: (currentTurnStartIndex: 0, currentModelStepId: 'model-step-1'),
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
              if (isStart) return;
              completions.add(toolRunId!);
              checkpointAtCompletion[toolRunId] = Map<String, dynamic>.from(
                activeMetadata(),
              );
              if (toolRunId == 'call-fast' && !fastCompletion.isCompleted) {
                fastCompletion.complete();
              }
            },
      );

      // The fast completion must arrive while the slow sibling is still gated.
      // Before the fix no completion event was emitted until the batch settled.
      await fastCompletion.future.timeout(const Duration(seconds: 10));
      expect(slowGate.isCompleted, isFalse);
      expect(completions, ['call-fast']);

      final midMeta = activeMetadata();
      final midResults = midMeta['completed_tool_results'] as Map;
      expect(midResults['call-fast'], 'fast-ok');
      expect(midResults.containsKey('call-slow'), isFalse);
      expect(midMeta['currently_executing_tools'], ['call-slow']);
      expect(
        (checkpointAtCompletion['call-fast']!['completed_tool_results']
            as Map)['call-fast'],
        'fast-ok',
        reason: 'completion is published only after its own checkpoint write',
      );
      expect(
        checkpointAtCompletion['call-fast']!['currently_executing_tools'],
        ['call-slow'],
      );
      expect(
        callbacks.results,
        isEmpty,
        reason: 'group history still commits once in original call order',
      );

      slowGate.complete();
      await batch.timeout(const Duration(seconds: 10));

      expect(completions, ['call-fast', 'call-slow']);
      expect(callbacks.addedOrder, ['call-fast', 'call-slow']);
      expect(callbacks.results['call-fast'], 'fast-ok');
      expect(callbacks.results['call-slow'], 'slow-ok');
      expect(callbacks.historySaveCount, 1);
      final finalMeta = activeMetadata();
      expect(
        (finalMeta['completed_tool_results'] as Map)['call-slow'],
        'slow-ok',
      );
      expect(
        finalMeta['currently_executing_tools'] ?? const <String>[],
        isEmpty,
      );
    },
  );

  test(
    'a parallel catch result is bounded before checkpoint persistence and publication',
    () async {
      persisted.executionState.enqueueWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        state: SessionWorkState.running,
        continuationMetadata: const {},
      );

      final registry = ToolsRegistry()
        ..registerTool(
          _TestResultTool('crashing_tool', () async {
            throw StateError('x' * (ToolOutputGuard.maxResultChars * 2));
          }),
        );
      final coordinator = buildCoordinator(registry);
      final callbacks = _RecordingCallbacks();
      String? eventOutput;
      bool? eventIsError;
      String? eventErrorCode;

      await coordinator.executeToolCalls(
        [ToolCall(id: 'call-boom', name: 'crashing_tool', arguments: const {})],
        parallel: true,
        callbacks: callbacks,
        ctx: (currentTurnStartIndex: 0, currentModelStepId: 'model-step-2'),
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
              if (isStart) return;
              eventOutput = output;
              eventIsError = isError;
              eventErrorCode = errorCode;
            },
      );

      expect(eventOutput, isNotNull);
      expect(
        eventOutput!.length,
        lessThanOrEqualTo(ToolOutputGuard.maxResultChars),
      );
      expect(eventOutput, startsWith('Error executing tool:'));
      expect(callbacks.results['call-boom'], eventOutput);
      expect(
        (activeMetadata()['completed_tool_results'] as Map)['call-boom'],
        eventOutput,
      );
      expect(eventIsError, isTrue);
      expect(eventErrorCode, 'execution_failed');
    },
  );

  test(
    'a completion event sink failure never reclassifies a successful parallel tool result',
    () async {
      persisted.executionState.enqueueWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        state: SessionWorkState.running,
        continuationMetadata: const {},
      );

      final registry = ToolsRegistry()
        ..registerTool(
          _TestResultTool(
            'fast_read_tool',
            () async => ToolExecutionResult.text('fast-ok'),
          ),
        );
      final coordinator = buildCoordinator(registry);
      final callbacks = _RecordingCallbacks();
      var completionInvocations = 0;

      await expectLater(
        coordinator.executeToolCalls(
          [
            ToolCall(
              id: 'call-ok',
              name: 'fast_read_tool',
              arguments: const {},
            ),
          ],
          parallel: true,
          callbacks: callbacks,
          ctx: (currentTurnStartIndex: 0, currentModelStepId: 'model-step-3'),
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
                if (isStart) return;
                completionInvocations++;
                throw StateError('event sink failed');
              },
        ),
        throwsStateError,
      );

      expect(completionInvocations, 1);
      final meta = activeMetadata();
      expect(
        (meta['completed_tool_results'] as Map)['call-ok'],
        'fast-ok',
        reason: 'the successful tool result must survive an observer failure',
      );
      final outputs = meta['completed_tool_outputs'] as Map;
      expect(outputs['call-ok']['result'], 'fast-ok');
      expect(outputs['call-ok']['is_error'], isFalse);
    },
  );

  test(
    'a failed sibling checkpoint keeps that sibling in the executing set for the next write',
    () async {
      persisted.executionState.enqueueWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        state: SessionWorkState.running,
        continuationMetadata: const {},
      );
      final badWriteFailed = Completer<void>();
      final goodGate = Completer<void>();
      final completions = <String>[];
      final registry = ToolsRegistry()
        ..registerTool(
          _TestResultTool(
            'bad_write_tool',
            () async => ToolExecutionResult.text('bad-ok'),
          ),
        )
        ..registerTool(
          _TestResultTool('good_read_tool', () async {
            await goodGate.future;
            return ToolExecutionResult.text('good-ok');
          }),
        );
      final checkpoint = _FailingCheckpointCoordinator(
        sessionId: sessionId,
        failingToolCallId: 'call-bad',
        onFailure: () {
          if (!badWriteFailed.isCompleted) badWriteFailed.complete();
        },
      );
      final coordinator = ToolExecutionCoordinator(
        sessionId: sessionId,
        registry: registry,
        sessionManager: SessionManager(),
        pluginManager: PluginManager(),
        checkpointCoordinator: checkpoint,
      );
      final callbacks = _RecordingCallbacks();

      final batch = coordinator.executeToolCalls(
        [
          ToolCall(id: 'call-bad', name: 'bad_write_tool', arguments: const {}),
          ToolCall(
            id: 'call-good',
            name: 'good_read_tool',
            arguments: const {},
          ),
        ],
        parallel: true,
        callbacks: callbacks,
        ctx: (currentTurnStartIndex: 0, currentModelStepId: 'model-step-4'),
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
              if (!isStart) completions.add(toolRunId!);
            },
      );

      await badWriteFailed.future.timeout(const Duration(seconds: 10));
      goodGate.complete();
      await expectLater(
        batch.timeout(const Duration(seconds: 10)),
        throwsStateError,
      );

      expect(checkpoint.attempts, 1);
      final meta = activeMetadata();
      final results = meta['completed_tool_results'] as Map;
      expect(results.containsKey('call-bad'), isFalse);
      expect(results['call-good'], 'good-ok');
      expect(meta['currently_executing_tools'], [
        'call-bad',
      ], reason: 'the sibling whose write failed must stay marked executing');
      expect(completions, ['call-good']);
      expect(callbacks.results, isEmpty);
    },
  );

  test(
    'parallel Stop during settlement leaves no post-Stop checkpoint, event, or history mutation',
    () async {
      persisted.executionState.enqueueWorkItem(
        workItemId: workItemId,
        sessionId: sessionId,
        state: SessionWorkState.running,
        continuationMetadata: const {},
      );
      final started = Completer<void>();
      final gate = Completer<void>();
      final registry = ToolsRegistry()
        ..registerTool(
          _TestResultTool('slow_read_tool', () async {
            if (!started.isCompleted) started.complete();
            await gate.future;
            return ToolExecutionResult.text('late-ok');
          }),
        );
      final coordinator = buildCoordinator(registry);
      final callbacks = _RecordingCallbacks();
      final scope = RunCancellationScope(
        sessionId: sessionId,
        runId: 'run-stop-during-settlement',
        workItemId: workItemId,
        generation: 1,
      );
      final completions = <String>[];
      final batch = coordinator.executeToolCalls(
        [
          ToolCall(
            id: 'call-stop',
            name: 'slow_read_tool',
            arguments: const {},
          ),
        ],
        parallel: true,
        callbacks: callbacks,
        ctx: (currentTurnStartIndex: 0, currentModelStepId: 'model-step-5'),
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
              if (!isStart) completions.add(toolRunId!);
            },
      );

      await started.future.timeout(const Duration(seconds: 10));
      scope.invalidate();
      gate.complete();
      await batch.timeout(const Duration(seconds: 10));

      final meta = activeMetadata();
      expect(
        (meta['completed_tool_results'] as Map?)?.containsKey('call-stop') ??
            false,
        isFalse,
      );
      expect(meta['currently_executing_tools'], ['call-stop']);
      expect(completions, isEmpty);
      expect(callbacks.results, isEmpty);
      expect(callbacks.historySaveCount, 0);
    },
  );

  for (final parallel in [false, true]) {
    final path = parallel ? 'parallel' : 'sequential';

    test(
      'a rejected call is durable before it is published ($path)',
      () async {
        persisted.executionState.enqueueWorkItem(
          workItemId: workItemId,
          sessionId: sessionId,
          state: SessionWorkState.running,
          continuationMetadata: const {},
        );
        var executions = 0;
        final registry = ToolsRegistry()
          ..registerTool(
            _TestResultTool('fast_read_tool', () async {
              executions++;
              return ToolExecutionResult.text('fast-ok');
            }),
          );
        final checkpoint = _FailingCheckpointCoordinator(
          sessionId: sessionId,
          failingToolCallId: 'call-bad',
          onFailure: () {},
        );
        final coordinator = ToolExecutionCoordinator(
          sessionId: sessionId,
          registry: registry,
          sessionManager: SessionManager(),
          pluginManager: PluginManager(),
          checkpointCoordinator: checkpoint,
        );
        final callbacks = _RecordingCallbacks();
        final starts = <String>[];

        await expectLater(
          coordinator.executeToolCalls(
            [
              ToolCall(
                id: 'call-bad',
                name: 'fast_read_tool',
                arguments: const {},
                argumentParseError:
                    'Malformed arguments for tool fast_read_tool: bad.',
              ),
            ],
            parallel: parallel,
            callbacks: callbacks,
            ctx: (
              currentTurnStartIndex: 0,
              currentModelStepId: 'model-step-reject-$path',
            ),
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
                  if (isStart) starts.add(toolRunId!);
                },
          ),
          throwsStateError,
        );

        expect(executions, 0);
        expect(
          starts,
          isEmpty,
          reason: 'nothing is announced before the rejection is durable',
        );
        expect(
          activeMetadata()['currently_executing_tools'] ?? const <String>[],
          isNot(contains('call-bad')),
          reason: 'a rejected call is never marked executing',
        );
        expect(callbacks.results, isEmpty);
      },
    );

    test(
      'a crash after the rejection is saved restores the rejection ($path)',
      () async {
        persisted.executionState.enqueueWorkItem(
          workItemId: workItemId,
          sessionId: sessionId,
          state: SessionWorkState.running,
          continuationMetadata: const {},
        );
        var executions = 0;
        final registry = ToolsRegistry()
          ..registerTool(
            _TestResultTool('fast_read_tool', () async {
              executions++;
              return ToolExecutionResult.text('fast-ok');
            }),
          );
        final coordinator = buildCoordinator(registry);
        final events = <({String id, bool isStart, String? output})>[];

        await expectLater(
          coordinator.executeToolCalls(
            [
              ToolCall(
                id: 'call-bad',
                name: 'fast_read_tool',
                arguments: const {},
                argumentParseError:
                    'Malformed arguments for tool fast_read_tool: bad.',
              ),
            ],
            parallel: parallel,
            callbacks: _RecordingCallbacks(),
            ctx: (
              currentTurnStartIndex: 0,
              currentModelStepId: 'model-step-crash-$path',
            ),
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
                  events.add((
                    id: toolRunId!,
                    isStart: isStart,
                    output: output,
                  ));
                  if (!isStart) throw StateError('event sink failed');
                },
          ),
          throwsStateError,
        );

        expect(executions, 0);
        expect(events.where((event) => event.isStart), isEmpty);
        expect(events, hasLength(1), reason: 'exactly one terminal event');
        final rejection = events.single.output!;
        final meta = activeMetadata();
        expect(
          (meta['completed_tool_results'] as Map)['call-bad'],
          rejection,
          reason: 'the rejection is checkpointed before it is published',
        );
        expect(
          meta['currently_executing_tools'] ?? const <String>[],
          isNot(contains('call-bad')),
        );

        // Resume after the crash: the saved rejection is reused, not re-run.
        final resumed = ToolExecutionCoordinator(
          sessionId: sessionId,
          registry: registry,
          sessionManager: SessionManager(),
          pluginManager: PluginManager(),
          checkpointCoordinator: ContinuationCheckpointCoordinator(
            sessionId: sessionId,
          ),
        );
        final resumedCallbacks = _RecordingCallbacks();
        await resumed.executeToolCalls(
          [
            ToolCall(
              id: 'call-bad',
              name: 'fast_read_tool',
              arguments: const {},
              argumentParseError:
                  'Malformed arguments for tool fast_read_tool: bad.',
            ),
          ],
          parallel: parallel,
          callbacks: resumedCallbacks,
          ctx: (
            currentTurnStartIndex: 0,
            currentModelStepId: 'model-step-crash-$path',
          ),
        );

        expect(executions, 0, reason: 'the restored rejection is not re-run');
        expect(resumedCallbacks.results['call-bad'], rejection);
      },
    );
  }
}
