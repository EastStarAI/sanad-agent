import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/core/models/view_image_media_metadata.dart';
import 'package:sanad_agent/core/provider_runtime/route_capability_resolver.dart';
import 'package:sanad_agent/engine/runtime/continuation_checkpoint_coordinator.dart';
import 'package:sanad_agent/engine/runtime/deferred_tool_result.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/evolution/db/agent_state_database.dart';
import 'package:sanad_agent/evolution/db/persisted_runtime_state_repository.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:sanad_agent/plugins/plugin_manager.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';
import '../support/memory_workspace_policy_store.dart';

class _NoopCheckpointStore extends SuspendedCheckpointStore {
  @override
  Future<void> save(SuspendedCheckpoint checkpoint) async {}

  @override
  Future<SuspendedCheckpoint?> getByRequestId(String requestId) async => null;

  @override
  Future<void> updateStatus({
    required String requestId,
    required String status,
  }) async {}

  @override
  Future<void> deleteByRequestId(String requestId) async {}
}

class _FakeSessionManager implements SessionManager {
  @override
  Map<String, dynamic>? getSessionMetadata(String sessionId) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePlatformBridge extends PlatformRuntimeBridge {}

class _EmptyMcpManager extends McpRuntimeManager {
  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      const [];
}

/// A tool that records whether it ever ran, so a rejected call is provable.
class _RecordingTool extends BaseTool implements ToolSpecProvider {
  _RecordingTool({required String name, required String category})
    : toolSpec = LocalToolSpec(
        name: name,
        displayName: name,
        description: 'Recording test tool.',
        inputSchema: const {'type': 'object'},
        source: const {'type': 'builtin_local', 'id': 'sanad-agent.test'},
        category: category,
        workspaceRequired: false,
        approval: const {'mode': 'default', 'sensitive': false},
        execution: const {'target': 'local_runtime'},
      );

  @override
  final LocalToolSpec toolSpec;
  int runs = 0;

  @override
  ToolSchema get schema => ToolSchema(
    name: toolSpec.name,
    description: toolSpec.description,
    parameters: toolSpec.inputSchema,
  );

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    runs++;
    return ToolExecutionResult.text('ran ${toolSpec.name}');
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

class _RecordingCallbacks extends ToolExecutionCallbacks {
  final Map<String, String> results = {};
  final Map<String, bool> errors = {};

  @override
  Future<void> addToolMessage(
    ToolCall toolCall,
    String result, {
    required bool isError,
    DateTime? startedAt,
    DateTime? terminalAt,
    int? runtimeMs,
    String? errorCode,
  }) async {
    results[toolCall.id] = result;
    errors[toolCall.id] = isError;
  }

  @override
  void applyPendingSteerToToolResults(int numToolCalls) {}

  @override
  int currentHistoryLength() => results.length;

  @override
  RouteImageSupport currentImageSupport() => RouteImageSupport.unsupported;

  @override
  bool isToolMessagePresent(String toolCallId) =>
      results.containsKey(toolCallId);

  @override
  void saveHistory() {}
}

/// Task 546f — a switched-off tool group reaches neither the model-facing
/// catalog nor the executor.
void main() {
  useIsolatedSanadTestHome();

  late Directory homeDir;
  late Directory workspaceA;
  late Directory workspaceB;
  late ToolsRegistry registry;
  late ToolGroupStore store;
  late LocalRuntimeCatalog catalog;
  late LocalWorkspaceRuntimeService runtimeService;

  setUp(() async {
    homeDir = Directory(getSanadHome())..createSync(recursive: true);
    final raw = await Directory.systemTemp.createTemp('tool-group-enforcement-');
    final root = Directory(raw.resolveSymbolicLinksSync());
    workspaceA = Directory('${root.path}/workspace-a')
      ..createSync(recursive: true);
    workspaceB = Directory('${root.path}/workspace-b')
      ..createSync(recursive: true);

    if (getIt.isRegistered<SessionManager>()) {
      getIt.unregister<SessionManager>();
    }
    getIt.registerSingleton<SessionManager>(_FakeSessionManager());

    runtimeService = LocalWorkspaceRuntimeService(
      sanadHomePath: homeDir.path,
      currentWorkingDirectory: workspaceA.path,
    );
    store = ToolGroupStore(
      settings: SanadSettingsStore(homeDirectoryPath: homeDir.path),
    );
    registry = ToolsRegistry();
    final policyStore = MemoryWorkspacePolicyStore();
    catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: runtimeService,
      mcpRuntimeManager: _EmptyMcpManager(),
      permissionManager: PermissionManager(
        policyStore: policyStore,
        platformRuntimeBridge: _FakePlatformBridge(),
        checkpointStore: _NoopCheckpointStore(),
      ),
      platformRuntimeBridge: _FakePlatformBridge(),
      workspacePolicyStore: policyStore,
      toolGroupStore: store,
    );
  });

  /// One turn of [workspacePath]: the tools it assembles, registered the way the
  /// runtime registers them, so the registry is the payload source it is live.
  Future<List<BaseTool>> runTurn(String workspacePath) async {
    final tools = await catalog.buildTools(
      registry: registry,
      request: AgentTurnRequest(
        sessionId: 'thread-tool-groups',
        message: 'turn',
        workspaceId: workspacePath,
        metadata: {CommandAuthority.payloadKey: 'owner'},
      ),
    );
    registry.registerTools(tools);
    return tools;
  }

  Set<String> payloadNames() =>
      registry.allTools.map((tool) => tool.schema.name).toSet();

  group('catalog and executor enforcement', () {
    test('an untouched workspace offers its groups', () async {
      final names = (await runTurn(workspaceA.path))
          .map((tool) => tool.schema.name)
          .toSet();

      expect(names, contains('file_read'));
      expect(names, contains('web_search'));
      expect(registry.blockedReason('file_read'), isNull);
    });

    test('a switched-off group reaches neither the catalog nor the executor', () async {
      await runTurn(workspaceA.path);
      expect(payloadNames(), contains('file_read'));

      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.files,
        enabled: false,
      );
      final second = await runTurn(workspaceA.path);

      // The catalog: the turn never assembles the group's tools.
      expect(
        second.map((tool) => tool.schema.name),
        isNot(contains('file_read')),
      );
      // The payload: the registry the runtime sends from does not list them.
      expect(payloadNames(), isNot(contains('file_read')));
      expect(payloadNames(), isNot(contains('file_write')));
      expect(payloadNames(), isNot(contains('search_grep')));
      expect(registry.toRegisterAllToolsPayload().map((tool) => tool['name']),
          isNot(contains('file_read')));
      // Execution: the lookup is closed and says why.
      expect(registry.getTool('file_read'), isNull);
      expect(registry.blockedReason('file_read'), contains(ToolGroups.files));
    });

    test('the executor rejects a disabled tool that is invoked anyway', () async {
      final state = AgentStateDatabase.inMemory();
      final persisted = PersistedRuntimeStateRepository.fromState(state);
      getIt.registerSingleton<AgentStateDatabase>(state);
      getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
      state.db.execute('''
        INSERT INTO sessions (session_id, model, created_at, updated_at)
        VALUES ('thread-tool-groups', 'model-test', '2026-12-01', '2026-12-01')
      ''');
      addTearDown(() {
        state.dispose();
        if (getIt.isRegistered<AgentStateDatabase>()) {
          getIt.unregister<AgentStateDatabase>();
        }
        if (getIt.isRegistered<PersistedRuntimeStateRepository>()) {
          getIt.unregister<PersistedRuntimeStateRepository>();
        }
      });

      final tool = _RecordingTool(name: 'web_search', category: 'web');
      registry.registerTool(tool);
      await runTurn(workspaceA.path);
      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.webSearch,
        enabled: false,
      );
      await runTurn(workspaceA.path);

      final coordinator = ToolExecutionCoordinator(
        sessionId: 'thread-tool-groups',
        registry: registry,
        sessionManager: SessionManager(),
        pluginManager: PluginManager(),
        checkpointCoordinator: ContinuationCheckpointCoordinator(
          sessionId: 'thread-tool-groups',
        ),
        deferredToolResultResolver: DeferredToolResultResolver(
          environment: {'SANAD_HOME': homeDir.path},
        ),
      );
      final callbacks = _RecordingCallbacks();
      final typedErrorCodes = <String, String?>{};
      await coordinator.executeToolCalls(
        [
          ToolCall(
            id: 'call-1',
            name: 'web_search',
            arguments: const {'query': 'anything'},
          ),
        ],
        parallel: false,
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
              if (!isStart) typedErrorCodes[toolRunId ?? ''] = errorCode;
            },
      );

      // Fail closed: the handler never ran and the result is a policy rejection,
      // not a successful call.
      expect(tool.runs, 0);
      expect(typedErrorCodes['call-1'], 'permission_denied');
      expect(callbacks.errors['call-1'], isTrue);
      expect(callbacks.results['call-1'], contains(ToolGroups.webSearch));
    });

    test('each workspace keeps its own set on a switch', () async {
      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.shell,
        enabled: false,
      );
      await store.setGroup(
        workspaceB.path,
        groupId: ToolGroups.computerUse,
        enabled: false,
      );

      await runTurn(workspaceA.path);
      expect(registry.blockedReason('file_read'), isNull);

      await runTurn(workspaceB.path);
      expect(
        registry.blockedReason('file_read'),
        isNull,
        reason: 'workspace B only switched computer use off',
      );

      // Back to A: its own decision is still the one enforced.
      final beforeDisable = registry.getTool('file_read');
      expect(beforeDisable, isNotNull);
      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.files,
        enabled: false,
      );
      await runTurn(workspaceA.path);
      expect(registry.blockedReason('file_read'), isNotNull);
    });
  });
}
