import 'dart:io';

import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_agent/capabilities/skills/skill_load_service.dart';
import 'package:sanad_agent/capabilities/skills/skill_registry.dart';
import 'package:sanad_agent/core/auth/auth_manager.dart';
import 'package:sanad_agent/core/constants.dart';
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/handlers/tool_groups_command_handler.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

/// Task 546f/546 — the protocol surface of tool control: the two-scope
/// projection, scoped writes for groups, tools, skills, and connectors, and the
/// refusals that keep narrowing honest.
void main() {
  useIsolatedSanadTestHome();

  late Directory tempDir;
  late Directory homeDir;
  late LocalWorkspaceRuntimeService runtimeService;
  late _RecordingMcpManager mcpManager;
  late EffectiveWorkspacePolicy policyAnswer;
  late ToolGroupsCommandHandler handler;

  setUp(() async {
    homeDir = Directory(getSanadHome())..createSync(recursive: true);
    final raw = await Directory.systemTemp.createTemp('tool-groups-handler-');
    tempDir = Directory(raw.resolveSymbolicLinksSync());
    // The envelope builder stamps the device identity.
    getIt.registerSingleton<AuthManager>(AuthManager());
    final settings = SanadSettingsStore(homeDirectoryPath: homeDir.path);
    mcpManager = _RecordingMcpManager(settingsStore: settings);
    final skillRegistry = SkillRegistry(
      environment: {'SANAD_HOME': homeDir.path, 'HOME': homeDir.path},
    );
    runtimeService = LocalWorkspaceRuntimeService(
      sanadHomePath: homeDir.path,
      currentWorkingDirectory: tempDir.path,
      skillRegistry: skillRegistry,
      skillLoadService: SkillLoadService(registry: skillRegistry),
      mcpRuntimeManager: mcpManager,
    );
    // The catalog offers host discovery only when the workspace policy leaves
    // it present and no direct shell already reaches the host PATH.
    policyAnswer = const EffectiveWorkspacePolicy(
      key: 'test-workspace',
      policy: WorkspacePolicy(executionMode: ExecutionMode.protected),
    );
    handler = ToolGroupsCommandHandler(
      runtimeService: runtimeService,
      store: ToolGroupStore(settings: settings),
      resolveWorkspacePolicy: (_) async => policyAnswer,
    );
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  Map<String, dynamic> payloadOf(Map<String, dynamic> envelope) =>
      Map<String, dynamic>.from(envelope['payload'] as Map? ?? const {});

  Map<String, dynamic> groupOf(Map<String, dynamic> payload, String id) =>
      (payload['groups'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((group) => group['id'] == id);

  Set<String> groupIdsOf(Map<String, dynamic> payload) =>
      (payload['groups'] as List)
          .cast<Map<String, dynamic>>()
          .map((group) => group['id'] as String)
          .toSet();

  Future<Map<String, dynamic>> read({
    String? workspacePath,
    String? scope,
    bool owner = true,
  }) async => payloadOf(
    await handler.buildGroupsEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.toolsGroups,
        payload: {
          'request_id': 'req-read',
          'workspace_path': ?workspacePath,
          'scope': ?scope,
          CommandAuthority.payloadKey: owner
              ? CommandAuthority.owner.value
              : CommandAuthority.unverified.value,
        },
      ),
    ),
  );

  Future<Map<String, dynamic>> write({
    String? groupId,
    Object? enabled,
    bool owner = true,
    String? workspacePath,
    String? scope,
    String? toolId,
    String? skillId,
    String? connectorId,
  }) async => payloadOf(
    await handler.buildSetGroupEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.toolsSetGroup,
        payload: {
          'request_id': 'req-write',
          'group_id': ?groupId,
          'enabled': ?enabled,
          'workspace_path': ?workspacePath,
          'scope': ?scope,
          'tool_id': ?toolId,
          'skill_id': ?skillId,
          'connector_id': ?connectorId,
          CommandAuthority.payloadKey: owner
              ? CommandAuthority.owner.value
              : CommandAuthority.unverified.value,
        },
      ),
    ),
  );

  group('tools.groups', () {
    test('reports every agent-owned group with its metadata and kind', () async {
      final payload = await read();

      expect(payload['request_id'], 'req-read');
      expect(payload['version'], ToolGroupPolicy.schemaVersion);
      expect(payload['fail_closed'], isFalse);
      expect(payload['scope'], 'workspace');
      // No workspace was named, so there is nothing to write against.
      expect(payload['can_write'], isFalse);

      final groups = (payload['groups'] as List).cast<Map<String, dynamic>>();
      // A group with no members is omitted, so `host_platform` (host
      // discovery is workspace-only) and `other` (no unclassified live tool)
      // are absent from a read that names no workspace.
      expect(
        groupIdsOf(payload),
        containsAll(
          ToolGroups.groupIds.where(
            (id) => id != ToolGroups.hostPlatform && id != ToolGroups.other,
          ),
        ),
      );
      expect(groupIdsOf(payload), isNot(contains(ToolGroups.hostPlatform)));
      expect(groupIdsOf(payload), isNot(contains(ToolGroups.other)));
      for (final group in groups) {
        expect(group['copy_key'], isNotEmpty);
        expect(group['title'], isNotEmpty);
        expect(group['description'], isNotEmpty);
        expect(group['kind'], anyOf('per_tool', 'all_together'));
        expect(group['tools'], isNotEmpty);
      }
      expect(groupOf(payload, ToolGroups.discovery)['kind'], 'all_together');
      expect(groupOf(payload, ToolGroups.files)['kind'], 'per_tool');
      // The inventory covers every agent tool family, not four core groups.
      expect(
        groupOf(payload, ToolGroups.planningMemory)['tools']
            .map((tool) => tool['id']),
        containsAll(<String>['memory', 'schedule_task']),
      );
      expect(
        groupOf(payload, ToolGroups.interactionSecrets)['tools']
            .map((tool) => tool['id']),
        containsAll(<String>['system_ask_user', 'system_request_secret']),
      );
      // Host discovery is offered only on a workspace turn by a device
      // owner, so a read that names no workspace omits its empty group.
      expect(groupIdsOf(payload), isNot(contains(ToolGroups.hostPlatform)));
    });

    test('counts host discovery only where the catalog offers it', () async {
      final owned = await read(workspacePath: tempDir.path);
      expect(
        groupOf(owned, ToolGroups.hostPlatform)['tools']
            .map((tool) => tool['id']),
        contains('host_capability_discovery'),
      );

      // A direct shell already reaches the host PATH, so the catalog omits
      // discovery even for an owner turn.
      policyAnswer = const EffectiveWorkspacePolicy(
        key: 'test-workspace',
        policy: WorkspacePolicy(executionMode: ExecutionMode.direct),
      );
      final direct = await read(workspacePath: tempDir.path);
      expect(groupIdsOf(direct), isNot(contains(ToolGroups.hostPlatform)));

      // The owner policy can switch discovery off entirely.
      policyAnswer = const EffectiveWorkspacePolicy(
        key: 'test-workspace',
        policy: WorkspacePolicy(
          executionMode: ExecutionMode.protected,
          hostDiscoveryPolicy: HostDiscoveryPolicy.disabled,
        ),
      );
      final disabled = await read(workspacePath: tempDir.path);
      expect(groupIdsOf(disabled), isNot(contains(ToolGroups.hostPlatform)));

      final unverified = await read(
        workspacePath: tempDir.path,
        owner: false,
      );
      expect(groupIdsOf(unverified), isNot(contains(ToolGroups.hostPlatform)));
    });

    test('omits an empty group instead of drawing a zero-tool row', () async {
      final unowned = await read();
      expect(groupIdsOf(unowned), isNot(contains(ToolGroups.other)));
      expect(groupIdsOf(unowned), isNot(contains(ToolGroups.hostPlatform)));

      final owned = await read(workspacePath: tempDir.path);
      expect(groupIdsOf(owned), contains(ToolGroups.hostPlatform));
      // `other` has no unclassified live agent tool in this projection.
      expect(groupIdsOf(owned), isNot(contains(ToolGroups.other)));
    });

    test('reports connectors without connecting them', () async {
      mcpManager.servers = [
        McpServerConfig(name: 'demo', serverUrl: 'https://demo.test/mcp'),
      ];
      mcpManager.cachedTools = {
        'demo': [
          LocalToolSpec(
            name: 'mcp__demo__hello',
            displayName: 'hello',
            description: 'Say hello.',
            inputSchema: const {'type': 'object'},
            source: const {
              'type': 'mcp_server',
              'id': 'demo',
              'original_name': 'hello',
            },
            category: 'mcp',
            workspaceRequired: false,
            approval: const {'mode': 'default', 'sensitive': false},
            execution: const {'target': 'mcp'},
            serverName: 'demo',
          ),
        ],
      };

      final payload = await read(workspacePath: tempDir.path);

      // A settings read is side-effect free: the connector is reported from
      // its configuration and the tool-specs cache, and no MCP connection is
      // opened to list tools.
      expect(mcpManager.listToolSpecsCalls, 0);
      final connectors = (payload['connectors'] as List)
          .cast<Map<String, dynamic>>();
      expect(connectors.map((entry) => entry['name']), ['demo']);
      final connector = connectors.single;
      expect(connector['tools_known'], isTrue);
      expect(connector['tool_count'], 1);
      final tool = (connector['tools'] as List).cast<Map<String, dynamic>>().single;
      expect(tool['id'], 'hello');
      expect(tool['enabled'], isTrue);
      expect(tool['editable'], isTrue);
      // A connector tool belongs to its connector entry, never to an agent
      // group's member list.
      for (final group in (payload['groups'] as List)
          .cast<Map<String, dynamic>>()) {
        expect(
          (group['tools'] as List).map((tool) => (tool as Map)['id']),
          isNot(contains(startsWith('mcp__'))),
          reason: 'group ${group['id']}',
        );
      }
    });

    test('a connector-excluded tool is listed locked, never toggled', () async {
      mcpManager.servers = [
        McpServerConfig(
          name: 'demo',
          serverUrl: 'https://demo.test/mcp',
          disabledTools: const ['hello'],
        ),
      ];

      final payload = await read(workspacePath: tempDir.path);
      final connector = (payload['connectors'] as List)
          .cast<Map<String, dynamic>>()
          .single;
      // Nothing is cached, so the only name the Agent can state is the one the
      // connector configuration excludes.
      expect(connector['tools_known'], isFalse);
      final tool = (connector['tools'] as List).cast<Map<String, dynamic>>().single;
      expect(tool['id'], 'hello');
      expect(tool['enabled'], isFalse);
      expect(tool['locked'], isTrue);
      expect(tool['editable'], isFalse);
      expect(tool['config_enabled'], isFalse);
    });

    test('a connector snapshot failure degrades one section only', () async {
      mcpManager.failListServers = true;

      final payload = await read(workspacePath: tempDir.path);

      expect(payload['connectors'], isEmpty);
      expect(payload['groups'], isNotEmpty);
      expect(groupOf(payload, ToolGroups.files)['tools'], isNotEmpty);
    });

    test('a stored skill alias is reported off, matching enforcement', () async {
      final skillDir = Directory('${homeDir.path}/skills/graphify')
        ..createSync(recursive: true);
      File('${skillDir.path}/SKILL.md').writeAsStringSync('# Graphify\n');
      final workspaceDir = Directory('${tempDir.path}/ws-alias')
        ..createSync(recursive: true);
      final home = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      await home.saveWorkspaceSettingsDocument(workspaceDir.path, {
        ToolGroupPolicy.documentKey: {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_skills': ['graphify/'],
        },
      });

      final payload = await read(workspacePath: workspaceDir.path);
      final skill = (payload['skills'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((entry) => entry['id'] == 'graphify');
      expect(skill['workspace_enabled'], isFalse);
      expect(skill['enabled'], isFalse);

      // Enforcement resolves the same identity: the alias does not widen it.
      await expectLater(
        runtimeService.loadSkill(
          skill: 'graphify',
          workspacePath: workspaceDir.path,
        ),
        throwsA(anything),
      );
    });

    test('an unverified caller sees state it cannot widen', () async {
      expect((await read(owner: false))['can_write'], isFalse);
    });

    test('a global read needs no workspace and reports the baseline', () async {
      final payload = await read(scope: 'global');
      expect(payload['scope'], 'global');
      expect(payload['can_write'], isTrue);
      expect(groupOf(payload, ToolGroups.shell)['enabled'], isTrue);
    });
  });

  group('tools.set_group', () {
    test('requires a known group and a boolean value', () async {
      expect((await write(enabled: false))['code'], 'invalid_request');
      expect(
        (await write(groupId: 'files', enabled: 'off'))['code'],
        'invalid_request',
      );
      expect(
        (await write(
          groupId: 'retired_group',
          enabled: false,
          workspacePath: tempDir.path,
        ))['code'],
        'unsupported_group',
      );
    });

    test('a non-owner cannot change a group', () async {
      final payload = await write(
        groupId: ToolGroups.shell,
        enabled: false,
        owner: false,
      );
      expect(payload['code'], 'forbidden');
    });

    test('stores per workspace and reports the written state', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-a')
        ..createSync(recursive: true);
      final payload = await write(
        groupId: ToolGroups.shell,
        enabled: false,
        workspacePath: workspaceDir.path,
      );
      expect(payload['group_id'], ToolGroups.shell);
      expect(payload['enabled'], isFalse);
      expect(payload['target'], 'group');
      expect(groupOf(payload, ToolGroups.shell)['enabled'], isFalse);
      expect(groupOf(payload, ToolGroups.shell)['workspace_enabled'], isFalse);
      expect(groupOf(payload, ToolGroups.shell)['global_enabled'], isTrue);
      expect(payload['unresolved_groups'], isEmpty);

      final readBack = await read(workspacePath: workspaceDir.path);
      expect(groupOf(readBack, ToolGroups.shell)['enabled'], isFalse);
    });

    test('a global switch narrows every workspace and locks it', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-b')
        ..createSync(recursive: true);
      await write(
        groupId: ToolGroups.shell,
        enabled: false,
        scope: 'global',
      );

      final workspace = await read(workspacePath: workspaceDir.path);
      final shell = groupOf(workspace, ToolGroups.shell);
      expect(shell['enabled'], isFalse);
      expect(shell['global_enabled'], isFalse);
      expect(shell['workspace_enabled'], isTrue);
      expect(shell['locked'], isTrue);

      // The workspace cannot turn it back on: only the baseline can.
      final refused = await write(
        groupId: ToolGroups.shell,
        enabled: true,
        workspacePath: workspaceDir.path,
      );
      expect(refused['code'], 'locked_by_global');
    });

    test('a per-tool key writes inside its group', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-c')
        ..createSync(recursive: true);
      final payload = await write(
        groupId: ToolGroups.webSearch,
        toolId: 'web_fetch',
        enabled: false,
        workspacePath: workspaceDir.path,
      );
      expect(payload['target'], 'tool');
      expect(payload['target_id'], 'web_fetch');
      final tools = groupOf(payload, ToolGroups.webSearch)['tools']
          .cast<Map<String, dynamic>>();
      expect(
        tools.firstWhere((tool) => tool['id'] == 'web_fetch')['enabled'],
        isFalse,
      );
      expect(
        tools.firstWhere((tool) => tool['id'] == 'web_search')['enabled'],
        isTrue,
      );
    });

    test('an all-together group refuses a member write', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-d')
        ..createSync(recursive: true);
      final payload = await write(
        groupId: ToolGroups.discovery,
        toolId: 'tool_call',
        enabled: false,
        workspacePath: workspaceDir.path,
      );
      expect(payload['code'], 'group_not_splittable');
    });

    test('a skill key is stored and projected', () async {
      final skillDir = Directory('${homeDir.path}/skills/graphify')
        ..createSync(recursive: true);
      File('${skillDir.path}/SKILL.md').writeAsStringSync('# Graphify\n');
      final workspaceDir = Directory('${tempDir.path}/ws-e')
        ..createSync(recursive: true);

      final payload = await write(
        groupId: ToolGroups.skills,
        skillId: 'graphify',
        enabled: false,
        workspacePath: workspaceDir.path,
      );
      expect(payload['target'], 'skill');
      final skill = (payload['skills'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((entry) => entry['id'] == 'graphify');
      expect(skill['enabled'], isFalse);
      expect(skill['global_enabled'], isTrue);
      expect(skill['workspace_enabled'], isFalse);
      // A member of the skills group is either the skill-load tool or one
      // installed skill, and the client needs that distinction to write the
      // right key back.
      final members = (groupOf(payload, ToolGroups.skills)['tools'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        members.firstWhere((member) => member['id'] == 'graphify')['kind'],
        'skill',
      );
      expect(
        members.firstWhere((member) => member['id'] == 'skill_load')['kind'],
        'tool',
      );
    });

    test('a connector switch reads the scope it writes', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-j')
        ..createSync(recursive: true);
      final settings = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      await settings.saveWorkspaceMcpConfigDocument(workspaceDir.path, {
        'mcpServers': {
          'demo': {'command': 'demo-server', 'enabled': true},
        },
      });
      mcpManager.servers = [McpServerConfig(name: 'demo', enabled: true)];

      Map<String, dynamic> connectorOf(Map<String, dynamic> payload) =>
          (payload['connectors'] as List)
              .cast<Map<String, dynamic>>()
              .firstWhere((entry) => entry['name'] == 'demo');

      // A workspace switch reports the workspace's own state beside the
      // untouched baseline.
      final workspaceWrite = await write(
        groupId: 'connector:demo',
        connectorId: 'demo',
        enabled: false,
        workspacePath: workspaceDir.path,
      );
      expect(connectorOf(workspaceWrite)['global_enabled'], isTrue);
      expect(connectorOf(workspaceWrite)['workspace_enabled'], isFalse);

      // A global switch answers from the baseline, not from the workspace
      // narrowing it happens to be shown beside.
      final globalWrite = await write(
        groupId: 'connector:demo',
        connectorId: 'demo',
        enabled: false,
        scope: 'global',
        workspacePath: workspaceDir.path,
      );
      expect(connectorOf(globalWrite)['global_enabled'], isFalse);
      expect(connectorOf(globalWrite)['workspace_enabled'], isTrue);
    });

    test('a connector narrowing write never touches connector config', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-f')
        ..createSync(recursive: true);
      final settings = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      await settings.saveWorkspaceMcpConfigDocument(workspaceDir.path, {
        'mcpServers': {
          'demo': {'command': 'demo-server', 'enabled': true},
        },
      });

      final payload = await write(
        groupId: 'connector:demo',
        connectorId: 'demo',
        enabled: false,
        workspacePath: workspaceDir.path,
      );
      expect(payload['target'], 'connector');
      final document = await settings.readWorkspaceMcpConfigDocument(
        workspaceDir.path,
      );
      expect((document['mcpServers'] as Map)['demo']['enabled'], isTrue);
    });

    test('a connector tool write narrows one tool and keeps the master', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-ct')
        ..createSync(recursive: true);
      final settings = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      await settings.saveWorkspaceMcpConfigDocument(workspaceDir.path, {
        'mcpServers': {
          'demo': {'command': 'demo-server', 'enabled': true},
        },
      });
      mcpManager.servers = [McpServerConfig(name: 'demo', enabled: true)];

      Map<String, dynamic> connectorOf(Map<String, dynamic> payload) =>
          (payload['connectors'] as List)
              .cast<Map<String, dynamic>>()
              .firstWhere((entry) => entry['name'] == 'demo');
      Map<String, dynamic> toolOf(Map<String, dynamic> payload, String id) =>
          (connectorOf(payload)['tools'] as List)
              .cast<Map<String, dynamic>>()
              .firstWhere((entry) => entry['id'] == id);

      final narrowed = await write(
        groupId: 'connector:demo',
        connectorId: 'demo',
        toolId: 'hello',
        enabled: false,
        workspacePath: workspaceDir.path,
      );
      expect(narrowed['target'], 'connectorTool');
      expect(narrowed['connector_id'], 'demo');
      expect(narrowed['tool_id'], 'hello');
      expect(toolOf(narrowed, 'hello')['global_enabled'], isTrue);
      expect(toolOf(narrowed, 'hello')['workspace_enabled'], isFalse);
      expect(toolOf(narrowed, 'hello')['enabled'], isFalse);

      // The master switch is a separate control and does not rewrite the
      // member's remembered key.
      final masterOff = await write(
        groupId: 'connector:demo',
        connectorId: 'demo',
        enabled: false,
        scope: 'global',
        workspacePath: workspaceDir.path,
      );
      expect(connectorOf(masterOff)['global_enabled'], isFalse);
      final afterMaster = await read(workspacePath: workspaceDir.path);
      expect(toolOf(afterMaster, 'hello')['global_enabled'], isFalse);
      expect(toolOf(afterMaster, 'hello')['workspace_enabled'], isFalse);

      // A workspace cannot turn a tool on while the baseline has it off.
      final locked = await write(
        groupId: 'connector:demo',
        connectorId: 'demo',
        toolId: 'hello',
        enabled: true,
        workspacePath: workspaceDir.path,
      );
      expect(locked['code'], 'locked_by_global');

      // Connector configuration is a different owner and stays as it was.
      final document = await settings.readWorkspaceMcpConfigDocument(
        workspaceDir.path,
      );
      expect((document['mcpServers'] as Map)['demo']['enabled'], isTrue);
    });

    test('a connector tool write outside the connector is refused', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-cr')
        ..createSync(recursive: true);
      final settings = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      await settings.saveWorkspaceMcpConfigDocument(workspaceDir.path, {
        'mcpServers': {
          'demo': {
            'command': 'demo-server',
            'enabled': true,
            'disabledTools': ['blocked'],
          },
        },
      });
      mcpManager.servers = [
        McpServerConfig(
          name: 'demo',
          enabled: true,
          disabledTools: const ['blocked'],
        ),
      ];

      // A tool name is only unambiguous together with its connector.
      expect(
        (await write(
          groupId: 'connector:demo',
          toolId: 'hello',
          skillId: 'graphify',
          workspacePath: workspaceDir.path,
        ))['code'],
        'invalid_request',
      );
      // The group must be the connector's own.
      expect(
        (await write(
          groupId: 'connector:other',
          connectorId: 'demo',
          toolId: 'hello',
          workspacePath: workspaceDir.path,
        ))['code'],
        'invalid_request',
      );
      // The connector must be configured on this device.
      expect(
        (await write(
          groupId: 'connector:missing',
          connectorId: 'missing',
          toolId: 'hello',
          workspacePath: workspaceDir.path,
        ))['code'],
        'invalid_request',
      );
      // A tool the connector configuration excludes is never toggled here.
      expect(
        (await write(
          groupId: 'connector:demo',
          connectorId: 'demo',
          toolId: 'blocked',
          workspacePath: workspaceDir.path,
        ))['code'],
        'invalid_request',
      );
      // None of the refused writes touched the document.
      final document = await settings.readWorkspaceSettingsDocument(
        workspaceDir.path,
      );
      expect(document.containsKey(ToolGroupPolicy.documentKey), isFalse);
    });

    test('a connector group id is not an agent group', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-g')
        ..createSync(recursive: true);
      final payload = await write(
        groupId: 'connector:demo-server',
        enabled: false,
        workspacePath: workspaceDir.path,
      );
      expect(payload['code'], 'unsupported_group');
    });

    test('a document from a newer Agent is refused on read and write', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-h')
        ..createSync(recursive: true);
      final home = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      await home.saveAgentSettingsDocument({
        ToolGroupPolicy.documentKey: {
          'version': ToolGroupPolicy.schemaVersion + 1,
          'disabled': [ToolGroups.shell],
        },
      });

      final readBack = await read(workspacePath: workspaceDir.path);
      expect(readBack['fail_closed'], isFalse);
      expect(readBack['global_fail_closed'], isTrue);
      expect(readBack['can_write'], isFalse);
      expect(groupOf(readBack, ToolGroups.shell)['enabled'], isFalse);

      final refused = await write(
        groupId: ToolGroups.files,
        enabled: false,
        workspacePath: workspaceDir.path,
      );
      expect(refused['code'], 'unsupported_document');
    });

    test('an id this build cannot name survives a write', () async {
      final workspaceDir = Directory('${tempDir.path}/ws-i')
        ..createSync(recursive: true);
      final home = SanadSettingsStore(homeDirectoryPath: homeDir.path);
      await home.saveWorkspaceSettingsDocument(workspaceDir.path, {
        ToolGroupPolicy.documentKey: {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': ['retired_group'],
        },
      });

      final payload = await write(
        groupId: ToolGroups.files,
        enabled: false,
        workspacePath: workspaceDir.path,
      );
      expect(payload['unresolved_groups'], contains('retired_group'));
      final stored = await home.readWorkspaceSettingsDocument(
        workspaceDir.path,
      );
      final block = Map<String, dynamic>.from(
        stored[ToolGroupPolicy.documentKey] as Map,
      );
      expect((block['disabled'] as List).toSet(), {
        'retired_group',
        ToolGroups.files,
      });
    });
  });
}

/// A runtime manager that answers from memory and records a connection attempt.
class _RecordingMcpManager extends McpRuntimeManager {
  _RecordingMcpManager({required SanadSettingsStore settingsStore})
    : super(settingsStore: settingsStore);

  int listToolSpecsCalls = 0;
  bool failListServers = false;
  List<McpServerConfig> servers = const [];
  Map<String, List<LocalToolSpec>> cachedTools = const {};

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async {
    listToolSpecsCalls++;
    return const [];
  }

  @override
  List<LocalToolSpec>? cachedToolSpecsFor(
    McpServerConfig server, {
    String? workspacePath,
  }) => cachedTools[server.name];

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async {
    if (failListServers) throw StateError('connector snapshot unavailable');
    return servers;
  }
}
