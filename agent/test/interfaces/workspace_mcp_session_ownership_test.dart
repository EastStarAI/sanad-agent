import 'dart:io';

import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/interfaces/runtime/workspace_mcp_coordinator.dart';
import 'package:test/test.dart';

/// Records the session teardowns the coordinator decides and the connections
/// the manager opens, so one test can prove both "kept" and "reopened".
class _TrackingMcpRuntimeManager extends McpRuntimeManager {
  _TrackingMcpRuntimeManager({required super.settingsStore});

  final List<String> forgotten = [];
  int connectCount = 0;

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    connectCount += 1;
    return (client: _FakeMcpClient(), error: null);
  }

  @override
  Future<void> disconnectClient(dynamic client) async {}

  @override
  Future<void> forgetServer(String serverName) async {
    forgotten.add(serverName);
    await super.forgetServer(serverName);
  }
}

class _FakeMcpClient {
  Future<List<Tool>> listTools() async => [
    Tool(
      name: 'hello',
      description: 'Says hello.',
      inputSchema: {'type': 'object'},
    ),
  ];
}

void main() {
  late Directory home;
  late Directory workspaceA;
  late Directory workspaceB;
  late SanadSettingsStore settings;
  late _TrackingMcpRuntimeManager manager;
  late McpOAuthService oauthService;
  late WorkspaceMcpCoordinator coordinator;

  setUp(() async {
    home = await Directory.systemTemp.createTemp('connector-session-home-');
    workspaceA = await Directory.systemTemp.createTemp('connector-session-a-');
    workspaceB = await Directory.systemTemp.createTemp('connector-session-b-');
    settings = SanadSettingsStore(homeDirectoryPath: home.path);
    manager = _TrackingMcpRuntimeManager(settingsStore: settings);
    oauthService = McpOAuthService();
    coordinator = WorkspaceMcpCoordinator(
      getSanadHome: () => home.path,
      getCurrentWorkspacePath: () => workspaceA.path,
      getWorkspaceRecordById: (workspaceId) => {
        'id': workspaceId,
        'path': workspaceId == 'workspace-a'
            ? workspaceA.path
            : workspaceB.path,
      },
      resolveWorkspacePathById: (workspaceId) async =>
          workspaceId == 'workspace-a' ? workspaceA.path : workspaceB.path,
      resolveWorkspacePath: (_) async => workspaceA.path,
      readStoredWorkspaces: () async => [
        {'id': 'workspace-a', 'path': workspaceA.path},
        {'id': 'workspace-b', 'path': workspaceB.path},
      ],
      mcpRuntimeManager: manager,
      mcpOAuthService: oauthService,
    );
  });

  tearDown(() async {
    await oauthService.dispose();
    await manager.dispose();
    for (final directory in [home, workspaceA, workspaceB]) {
      if (await directory.exists()) await directory.delete(recursive: true);
    }
  });

  McpServerConfig connector({required bool enabled}) => McpServerConfig(
    name: 'demo',
    enabled: enabled,
    command: 'node',
    authType: McpAuthType.none,
    transport: McpTransportType.stdio,
  );

  Future<void> saveDevice({required bool enabled}) =>
      settings.saveUserMcpConfigDocument(
        settings.encodeMcpServersDocument([connector(enabled: enabled)]),
      );

  Future<void> saveWorkspace(Directory workspace, {required bool enabled}) =>
      settings.saveWorkspaceMcpConfigDocument(
        workspace.path,
        settings.encodeMcpServersDocument([connector(enabled: enabled)]),
      );

  Future<void> turnOffInWorkspaceA() => coordinator.saveMcpServer(
    scope: 'workspace',
    workspaceId: 'workspace-a',
    config: {
      'name': 'demo',
      'command': 'node',
      'transport': 'stdio',
      'authType': 'none',
      'disabled': true,
    },
  );

  Future<void> turnOnInWorkspaceA() => coordinator.saveMcpServer(
    scope: 'workspace',
    workspaceId: 'workspace-a',
    config: {
      'name': 'demo',
      'command': 'node',
      'transport': 'stdio',
      'authType': 'none',
    },
  );

  test('turning it off here keeps the session another workspace resolves', () async {
    await saveDevice(enabled: true);
    await saveWorkspace(workspaceA, enabled: true);
    // Workspace B has no entry and inherits the enabled device configuration.

    await turnOffInWorkspaceA();

    expect(manager.forgotten, isEmpty);
  });

  test(
    'turning it off here closes the session when it was the last workspace user',
    () async {
      await saveDevice(enabled: true);
      await saveWorkspace(workspaceB, enabled: false);
      // Workspace A has no entry yet and inherits the enabled device
      // configuration, so it is the last workspace resolving the connector.

      await turnOffInWorkspaceA();

      expect(manager.forgotten, ['demo']);
    },
  );

  test(
    'an old workspace entry edited to off keeps the session another workspace resolves',
    () async {
      await saveDevice(enabled: true);
      await saveWorkspace(workspaceA, enabled: true);
      await saveWorkspace(workspaceB, enabled: true);

      await turnOffInWorkspaceA();

      expect(manager.forgotten, isEmpty);
    },
  );

  test('turning it on again opens a new session', () async {
    await saveDevice(enabled: true);
    await saveWorkspace(workspaceB, enabled: false);
    await manager.listToolSpecs(workspacePath: workspaceA.path);
    expect(manager.connectCount, 1);

    await turnOffInWorkspaceA();
    expect(manager.forgotten, ['demo']);

    await turnOnInWorkspaceA();
    await manager.listToolSpecs(workspacePath: workspaceA.path);

    expect(manager.connectCount, 2);
  });
}
