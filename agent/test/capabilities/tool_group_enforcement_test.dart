import 'dart:async';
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
import 'package:sanad_agent/capabilities/skills/skill_load_service.dart';
import 'package:sanad_agent/capabilities/skills/skill_registry.dart';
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
import 'package:sanad_agent/engine/runtime/run_cancellation_scope.dart';
import 'package:sanad_agent/engine/runtime/tool_background_registry.dart';
import 'package:sanad_agent/engine/runtime/tool_execution_coordinator.dart';
import 'package:sanad_agent/engine/runtime/tool_rejection.dart';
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

class _MutableMcpManager extends McpRuntimeManager {
  List<LocalToolSpec> specs = const [];

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      specs;
}

/// A tool that records whether it ever ran, so a rejected call is provable.
class _RecordingTool extends BaseTool implements ToolSpecProvider {
  _RecordingTool({
    required String name,
    required String category,
    String sourceType = 'builtin_local',
  }) : toolSpec = LocalToolSpec(
         name: name,
         displayName: name,
         description: 'Recording test tool.',
         inputSchema: const {'type': 'object'},
         source: {'type': sourceType, 'id': 'sanad-agent.test'},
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

/// A background-capable tool held open until its test releases the gate.
class _SlowBackgroundTool extends SpecBackedTool {
  _SlowBackgroundTool(this.gate);

  final Future<ToolExecutionResult> gate;
  Map<String, dynamic>? lastArguments;

  @override
  bool get backgroundCapable => true;

  @override
  LocalToolSpec get toolSpec => const LocalToolSpec(
    name: 'slow_bg',
    displayName: 'slow_bg',
    description: 'Slow background-capable test tool.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'cmd': {'type': 'string'},
      },
      'required': ['cmd'],
    },
    source: {'type': 'builtin_local', 'id': 'sanad-agent.test'},
    category: 'shell_execution',
    workspaceRequired: false,
    approval: {'mode': 'default', 'sensitive': false},
    execution: {'target': 'local_runtime'},
  );

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) {
    lastArguments = args;
    return gate;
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
  late _MutableMcpManager mcpManager;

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

    final skillRegistry = SkillRegistry(
      environment: {'SANAD_HOME': homeDir.path, 'HOME': homeDir.path},
    );
    runtimeService = LocalWorkspaceRuntimeService(
      sanadHomePath: homeDir.path,
      currentWorkingDirectory: workspaceA.path,
      skillRegistry: skillRegistry,
      skillLoadService: SkillLoadService(registry: skillRegistry),
    );
    store = ToolGroupStore(
      settings: SanadSettingsStore(homeDirectoryPath: homeDir.path),
    );
    mcpManager = _MutableMcpManager();
    registry = ToolsRegistry();
    final policyStore = MemoryWorkspacePolicyStore();
    catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: runtimeService,
      mcpRuntimeManager: mcpManager,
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

    test('the background group hides the background tool and its arguments', () async {
      await runTurn(workspaceA.path);
      expect(payloadNames(), contains('background_task'));
      expect(registry.backgroundToolsAllowed, isTrue);
      LocalToolSpec payloadSpec(String name) =>
          registry.payloadSpecs.firstWhere((spec) => spec.name == name);
      Set<Object?> propertiesOf(String name) =>
          ((payloadSpec(name).inputSchema['properties'] as Map).keys
                  as Iterable<Object?>)
              .toSet();
      expect(
        propertiesOf('shell_execute'),
        containsAll(<Object?>['background', 'background_after_ms', 'timeout_ms']),
      );
      expect(
        payloadSpec('shell_execute').description,
        contains('A long command moves to the background by itself.'),
      );

      await store.setGroup(
        workspaceA.path,
        groupId: 'background_tasks',
        enabled: false,
      );
      await runTurn(workspaceA.path);

      // The model loses background_task and the background arguments, while
      // timeout_ms stays and the other groups keep their tools.
      expect(payloadNames(), isNot(contains('background_task')));
      expect(registry.getTool('background_task'), isNull);
      expect(registry.blockedReason('background_task'), isNotNull);
      expect(registry.backgroundToolsAllowed, isFalse);
      for (final name in [
        'shell_execute',
        'system_ask_user',
        'system_secrets',
      ]) {
        expect(propertiesOf(name), isNot(contains('background')), reason: name);
        expect(
          propertiesOf(name),
          isNot(contains('background_after_ms')),
          reason: name,
        );
        expect(propertiesOf(name), contains('timeout_ms'), reason: name);
        expect(
          payloadSpec(name).description,
          isNot(contains('moves to the background')),
          reason: name,
        );
      }
      expect(payloadNames(), contains('system_ask_user'));
      expect(registry.blockedReason('system_ask_user'), isNull);

      // The switch is per workspace.
      await runTurn(workspaceB.path);
      expect(payloadNames(), contains('background_task'));
      expect(registry.backgroundToolsAllowed, isTrue);
      expect(propertiesOf('shell_execute'), contains('background'));
    });

    test('a background-capable start event carries background_move only when blocked', () async {
      final state = AgentStateDatabase.inMemory();
      getIt.registerSingleton<AgentStateDatabase>(state);
      getIt.registerSingleton<PersistedRuntimeStateRepository>(
        PersistedRuntimeStateRepository.fromState(state),
      );
      addTearDown(() {
        state.dispose();
        if (getIt.isRegistered<AgentStateDatabase>()) {
          getIt.unregister<AgentStateDatabase>();
        }
        if (getIt.isRegistered<PersistedRuntimeStateRepository>()) {
          getIt.unregister<PersistedRuntimeStateRepository>();
        }
      });
      state.db.execute('''
        INSERT INTO sessions (session_id, model, created_at, updated_at)
        VALUES ('thread-event-flag', 'model-test', '2026-12-01', '2026-12-01')
      ''');
      final tool = _SlowBackgroundTool(
        Future.value(ToolExecutionResult.text('ok')),
      );
      registry.registerTool(tool);

      Future<bool?> startFlagFor(String callId) async {
        bool? flag;
        final coordinator = ToolExecutionCoordinator(
          sessionId: 'thread-event-flag',
          registry: registry,
          sessionManager: SessionManager(),
          pluginManager: PluginManager(),
          checkpointCoordinator: ContinuationCheckpointCoordinator(
            sessionId: 'thread-event-flag',
          ),
          deferredToolResultResolver: DeferredToolResultResolver(
            environment: {'SANAD_HOME': homeDir.path},
          ),
        );
        await coordinator.executeToolCalls(
          [
            ToolCall(
              id: callId,
              name: 'slow_bg',
              arguments: const {'cmd': 'work'},
            ),
          ],
          parallel: false,
          callbacks: _RecordingCallbacks(),
          ctx: (currentTurnStartIndex: 0, currentModelStepId: 'model-step-1'),
          cancellationScope: RunCancellationScope(
            sessionId: 'thread-event-flag',
            runId: 'run-$callId',
            workItemId: null,
            generation: 1,
          ),
          onToolEvent:
              ({
                required String toolName,
                String? input,
                String? output,
                dynamic media,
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
                if (isStart) flag = backgroundMove;
              },
        );
        return flag;
      }

      await runTurn(workspaceA.path);
      expect(await startFlagFor('call-allowed'), isNull);

      await store.setGroup(
        workspaceA.path,
        groupId: 'background_tasks',
        enabled: false,
      );
      await runTurn(workspaceA.path);
      expect(await startFlagFor('call-blocked'), isFalse);
    });

    test('no call moves and a manual move is refused while the group is off', () async {
      final state = AgentStateDatabase.inMemory();
      final persisted = PersistedRuntimeStateRepository.fromState(state);
      getIt.registerSingleton<AgentStateDatabase>(state);
      getIt.registerSingleton<PersistedRuntimeStateRepository>(persisted);
      final background = ToolBackgroundRegistry(
        repository: persisted.backgroundTasks,
        moveAfter: const Duration(milliseconds: 30),
      );
      getIt.registerSingleton<ToolBackgroundRegistry>(background);
      addTearDown(() {
        state.dispose();
        if (getIt.isRegistered<ToolBackgroundRegistry>()) {
          getIt.unregister<ToolBackgroundRegistry>();
        }
        if (getIt.isRegistered<AgentStateDatabase>()) {
          getIt.unregister<AgentStateDatabase>();
        }
        if (getIt.isRegistered<PersistedRuntimeStateRepository>()) {
          getIt.unregister<PersistedRuntimeStateRepository>();
        }
      });
      state.db.execute('''
        INSERT INTO sessions (session_id, model, created_at, updated_at)
        VALUES ('thread-tool-groups', 'model-test', '2026-12-01', '2026-12-01')
      ''');
      await store.setGroup(
        workspaceA.path,
        groupId: 'background_tasks',
        enabled: false,
      );
      await runTurn(workspaceA.path);

      final gate = Completer<ToolExecutionResult>();
      final tool = _SlowBackgroundTool(gate.future);
      registry.registerTool(tool);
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
      final execution = coordinator.executeToolCalls(
        [
          ToolCall(
            id: 'call-bg',
            name: 'slow_bg',
            arguments: const {
              'cmd': 'work',
              'background': true,
              'background_after_ms': 1000,
            },
          ),
        ],
        parallel: false,
        callbacks: callbacks,
        ctx: (currentTurnStartIndex: 0, currentModelStepId: 'model-step-1'),
        cancellationScope: RunCancellationScope(
          sessionId: 'thread-tool-groups',
          runId: 'run-bg',
          workItemId: null,
          generation: 1,
        ),
      );

      // Past the move limit the call stays in the foreground, a manual move is
      // refused, and no durable task is written.
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(background.requestMove('thread-tool-groups', 'call-bg'), isFalse);
      expect(
        persisted.backgroundTasks.findTasksForSession('thread-tool-groups'),
        isEmpty,
      );
      expect(tool.lastArguments, {'cmd': 'work'});

      gate.complete(ToolExecutionResult.text('foreground done'));
      await execution;

      expect(
        callbacks.results['call-bg'],
        contains('background is not available in this turn; ignored.'),
      );
      expect(
        callbacks.results['call-bg'],
        contains('background_after_ms is not available in this turn; ignored.'),
      );
      expect(callbacks.results['call-bg'], endsWith('foreground done'));
      expect(
        persisted.backgroundTasks.findTasksForSession('thread-tool-groups'),
        isEmpty,
      );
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
              Map<String, dynamic>? background,
              bool? backgroundMove,
              String? displayError,
              bool? executionStarted,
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

    test('a per-tool key blocks one member while its group stays on', () async {
      await runTurn(workspaceA.path);
      await store.setControl(
        target: ToolControlTarget.tool,
        id: 'web_fetch',
        groupId: ToolGroups.webSearch,
        enabled: false,
        scope: ToolControlScope.workspace,
        workspacePath: workspaceA.path,
      );
      await runTurn(workspaceA.path);

      expect(registry.blockedReason('web_fetch'), contains(ToolGroups.webSearch));
      expect(registry.getTool('web_fetch'), isNull);
      expect(registry.blockedReason('web_search'), isNull);
      expect(registry.getTool('web_search'), isNotNull);
    });

    test('switching discovery off withholds the bridges and blocks deferred execution', () async {
      final plugin = _RecordingTool(
        name: 'plugin_tool',
        category: 'core',
        sourceType: 'plugin',
      );
      registry.registerTool(plugin);
      await runTurn(workspaceA.path);

      // The discovery group is on: the bridges are in the payload and a
      // deferred name is routable through the call bridge.
      expect(
        payloadNames(),
        containsAll(<String>['tool_search', 'tool_describe', 'tool_call']),
      );
      final bridge = registry.getTool('tool_call');
      expect(bridge, isNotNull);
      expect(registry.deferredSpecs.map((spec) => spec.name), contains('plugin_tool'));
      expect(registry.resolveExecution('plugin_tool', const {}), isNotNull);

      await store.setGroup(
        workspaceA.path,
        groupId: ToolGroups.discovery,
        enabled: false,
      );
      await runTurn(workspaceA.path);

      // The payload loses every bridge, and the deferred path cannot resurrect
      // the tool through one that is still registered.
      expect(payloadNames(), isNot(contains('tool_search')));
      expect(payloadNames(), isNot(contains('tool_describe')));
      expect(payloadNames(), isNot(contains('tool_call')));
      expect(registry.resolveExecution('plugin_tool', const {}), isNull);
      expect(registry.blockedReason('tool_call'), contains(ToolGroups.discovery));

      final refused = await bridge!.executeResult({
        'name': 'plugin_tool',
        'arguments': const <String, dynamic>{},
      });
      expect(refused.isError, isTrue);
      expect(refused.errorCode, ToolResultErrorCode.permissionDenied);
    });

    test('a disabled skill cannot be loaded by name', () async {
      final skillDir = Directory('${homeDir.path}/skills/graphify')
        ..createSync(recursive: true);
      File('${skillDir.path}/SKILL.md').writeAsStringSync(
        '---\nname: graphify\ndescription: Graph helper.\n---\n# Graphify\n',
      );

      // It loads while nothing is switched off.
      final loaded = await runtimeService.loadSkill(
        skill: 'graphify',
        workspacePath: workspaceA.path,
      );
      expect(loaded, contains('Graphify'));

      await store.setControl(
        target: ToolControlTarget.skill,
        id: 'graphify',
        enabled: false,
        scope: ToolControlScope.workspace,
        workspacePath: workspaceA.path,
      );
      await expectLater(
        runtimeService.loadSkill(
          skill: 'graphify',
          workspacePath: workspaceA.path,
        ),
        throwsA(anything),
      );
      // The inventory reports it unavailable and the scope explains why.
      await store.setGlobalGroup(ToolGroups.skills, enabled: true);
      final listed = await runtimeService.listSkills();
      final entry = (listed['skills'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((skill) => skill['name'] == 'graphify');
      expect(entry['available'], isTrue);
      expect(listed['tool_policy']['global_fail_closed'], isFalse);
    });

    test('a skill switched off globally is reported locked in listing', () async {
      final skillDir = Directory('${homeDir.path}/skills/graphify')
        ..createSync(recursive: true);
      File('${skillDir.path}/SKILL.md').writeAsStringSync('# Graphify\n');
      await store.setGlobalGroup(ToolGroups.skills, enabled: false);

      final listed = await runtimeService.listSkills();
      final entry = (listed['skills'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((skill) => skill['name'] == 'graphify');
      expect(entry['available'], isFalse);
      expect(entry['global_enabled'], isFalse);
      expect(entry['locked'], isTrue);
    });

    test('a locally disabled connector contributes no tools and keeps its config', () async {
      mcpManager.specs = [
        LocalToolSpec(
          name: 'mcp__demo__read',
          displayName: 'demo read',
          description: 'Read from demo.',
          inputSchema: const {'type': 'object'},
          source: const {'type': 'mcp_server', 'id': 'demo'},
          category: 'mcp',
          workspaceRequired: false,
          approval: const {'mode': 'default', 'sensitive': false},
          execution: const {'target': 'mcp'},
          serverName: 'demo',
        ),
      ];
      final settings = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      await settings.saveWorkspaceMcpConfigDocument(workspaceA.path, {
        'mcpServers': {
          'demo': {'command': 'demo-server', 'enabled': true},
        },
      });

      await runTurn(workspaceA.path);
      expect(registry.getSpec('mcp__demo__read'), isNotNull);

      await store.setControl(
        target: ToolControlTarget.connector,
        id: 'demo',
        enabled: false,
        scope: ToolControlScope.workspace,
        workspacePath: workspaceA.path,
      );
      await runTurn(workspaceA.path);

      expect(registry.getSpec('mcp__demo__read'), isNull);
      // Narrowing never rewrites connector configuration.
      final document = await settings.readWorkspaceMcpConfigDocument(
        workspaceA.path,
      );
      expect((document['mcpServers'] as Map)['demo']['enabled'], isTrue);
    });

    test('a narrowed connector tool is refused by name and permission', () async {
      mcpManager.specs = [
        LocalToolSpec(
          name: 'mcp__demo__read',
          displayName: 'demo read',
          description: 'Read from demo.',
          inputSchema: const {'type': 'object'},
          source: const {
            'type': 'mcp_server',
            'id': 'demo',
            'original_name': 'read',
          },
          category: 'mcp',
          workspaceRequired: false,
          approval: const {'mode': 'default', 'sensitive': false},
          execution: const {'target': 'mcp'},
          serverName: 'demo',
        ),
      ];
      await runTurn(workspaceA.path);
      expect(registry.getSpec('mcp__demo__read'), isNotNull);

      await store.setControl(
        target: ToolControlTarget.connectorTool,
        id: 'read',
        connectorId: 'demo',
        enabled: false,
        scope: ToolControlScope.workspace,
        workspacePath: workspaceA.path,
      );
      await runTurn(workspaceA.path);

      // The connector master is still on; only this tool is withdrawn.
      expect(
        registry.blockedReason('mcp__demo__read'),
        contains('read of the demo connector'),
      );
      expect(registry.getSpec('mcp__demo__read'), isNull);
      expect(registry.getTool('mcp__demo__read'), isNull);
      expect(payloadNames(), isNot(contains('mcp__demo__read')));
      final rejection = ToolRejection.forCall(registry, 'mcp__demo__read');
      expect(rejection.isError, isTrue);
      expect(rejection.errorCode, ToolResultErrorCode.permissionDenied);
    });

    test('connector enforcement honours a fail-closed document', () async {
      mcpManager.specs = [
        LocalToolSpec(
          name: 'mcp__demo__read',
          displayName: 'demo read',
          description: 'Read from demo.',
          inputSchema: const {'type': 'object'},
          source: const {'type': 'mcp_server', 'id': 'demo'},
          category: 'mcp',
          workspaceRequired: false,
          approval: const {'mode': 'default', 'sensitive': false},
          execution: const {'target': 'mcp'},
          serverName: 'demo',
        ),
      ];
      await runTurn(workspaceA.path);
      expect(registry.getSpec('mcp__demo__read'), isNotNull);
      // A document this build cannot read closes every group and connector:
      // the connector tool is withdrawn instead of staying offered.
      final settings = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      await settings.saveWorkspaceSettingsDocument(workspaceA.path, {
        ToolGroupPolicy.documentKey: {
          'version': ToolGroupPolicy.schemaVersion + 1,
          'disabled': <String>[],
        },
      });
      await runTurn(workspaceA.path);

      expect(registry.getSpec('mcp__demo__read'), isNull);
      expect(registry.resolveExecution('mcp__demo__read', const {}), isNull);
      expect(payloadNames(), isNot(contains('mcp__demo__read')));
    });
  });
}
