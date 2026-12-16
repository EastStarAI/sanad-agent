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
  bool isToolMessagePresent(String toolCallId) => results.containsKey(toolCallId);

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
          ToolCall(id: 'call-fast', name: 'fast_read_tool', arguments: const {}),
          ToolCall(id: 'call-slow', name: 'slow_read_tool', arguments: const {}),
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
        (checkpointAtCompletion['call-fast']!['completed_tool_results'] as Map)['call-fast'],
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
        [
          ToolCall(id: 'call-boom', name: 'crashing_tool', arguments: const {}),
        ],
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
            ToolCall(id: 'call-ok', name: 'fast_read_tool', arguments: const {}),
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
}
