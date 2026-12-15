import 'package:sanad_agent/capabilities/discovery/tool_search_bridges.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/deferred_tool_result.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:test/test.dart';

const LocalToolSpec _connectorSpec = LocalToolSpec(
  name: 'mcp__probe__run',
  displayName: 'run',
  description: 'Run the probe.',
  inputSchema: {
    'type': 'object',
    'properties': {
      'target': {'type': 'string'},
    },
  },
  source: {'type': 'mcp_server', 'id': 'probe', 'original_name': 'run'},
  category: 'mcp',
  workspaceRequired: false,
  approval: {'mode': 'default', 'sensitive': false},
  execution: {'target': 'local_runtime'},
  serverName: 'probe',
);

class _RecordingConnector extends SpecBackedTool {
  int calls = 0;
  Map<String, dynamic>? lastArguments;

  @override
  LocalToolSpec get toolSpec => _connectorSpec;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    calls++;
    lastArguments = args;
    return ToolExecutionResult.text('connector ran with ${args['target']}');
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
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
  bool isToolMessagePresent(String toolCallId) =>
      results.containsKey(toolCallId);

  @override
  void saveHistory() {}
}

void main() {
  late AgentStateDatabase state;
  late PersistedRuntimeStateRepository persisted;
  late ToolsRegistry registry;
  late ToolExecutionCoordinator coordinator;
  late _RecordingConnector connector;
  late _RecordingCallbacks callbacks;

  setUp(() {
    getIt.allowReassignment = true;
    state = AgentStateDatabase.inMemory();
    persisted = PersistedRuntimeStateRepository.fromState(state);
    getIt.registerSingleton<AgentStateDatabase>(state);
    getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);

    state.db.execute('''
      INSERT INTO sessions (session_id, model, created_at, updated_at)
      VALUES ('test-session-546b', 'model-tools', '2026-12-13', '2026-12-13')
    ''');

    persisted.executionState.enqueueWorkItem(
      workItemId: 'test-work-546b',
      sessionId: 'test-session-546b',
      state: SessionWorkState.running,
      continuationMetadata: const {
        'owner_run_id': 'run-546b',
        'owner_generation': 1,
      },
    );

    connector = _RecordingConnector();
    registry = ToolsRegistry()..registerTool(connector);
    // A real turn registers the bridges after the deferrable set.
    registry.registerTools(buildToolSearchBridges(registry: registry));
    callbacks = _RecordingCallbacks();
    coordinator = ToolExecutionCoordinator(
      sessionId: 'test-session-546b',
      registry: registry,
      sessionManager: SessionManager(),
      pluginManager: PluginManager(),
      checkpointCoordinator: ContinuationCheckpointCoordinator(
        sessionId: 'test-session-546b',
      ),
      deferredToolResultResolver: const DeferredToolResultResolver(),
    );
  });

  tearDown(() async {
    SessionManager.resetForTesting();
    await getIt.reset();
    state.dispose();
  });

  test(
    'a model-emitted deferred name runs through the call bridge',
    () async {
      await coordinator.executeToolCalls(
        [
          ToolCall(
            id: 'call-deferred',
            name: 'mcp__probe__run',
            arguments: const {'target': 'north'},
          ),
        ],
        parallel: false,
        callbacks: callbacks,
        ctx: (currentTurnStartIndex: 0, currentModelStepId: 'model-step-1'),
      );

      expect(connector.calls, 1);
      expect(connector.lastArguments, {'target': 'north'});
      expect(
        callbacks.results['call-deferred'],
        'connector ran with north',
      );
    },
  );

  test(
    'the concurrent path routes a deferred name the same way',
    () async {
      await coordinator.executeToolCalls(
        [
          ToolCall(
            id: 'call-deferred-parallel',
            name: 'mcp__probe__run',
            arguments: const {'target': 'south'},
          ),
        ],
        parallel: true,
        callbacks: callbacks,
        ctx: (currentTurnStartIndex: 0, currentModelStepId: 'model-step-2'),
      );

      expect(connector.calls, 1);
      expect(
        callbacks.results['call-deferred-parallel'],
        'connector ran with south',
      );
    },
  );

  test('an unknown tool still fails closed with not_found', () async {
    await coordinator.executeToolCalls(
      [
        ToolCall(
          id: 'call-missing',
          name: 'mcp__probe__gone',
          arguments: const {'target': 'north'},
        ),
      ],
      parallel: false,
      callbacks: callbacks,
      ctx: (currentTurnStartIndex: 0, currentModelStepId: 'model-step-3'),
    );

    expect(connector.calls, 0);
    expect(callbacks.results['call-missing'], contains('not found'));
  });
}
