import 'dart:async';
import 'dart:io';

import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_oauth_service.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_session_usage.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/interfaces/runtime/workspace_mcp_coordinator.dart';
import 'package:test/test.dart';

/// Records the session teardowns the coordinator decides and the connections
/// the manager opens, so one test can prove both "kept" and "reopened".
class _TrackingMcpRuntimeManager extends McpRuntimeManager {
  _TrackingMcpRuntimeManager({
    required super.settingsStore,
    super.toolGroupStore,
  });

  final List<String> forgotten = [];
  final Completer<_FakeMcpClient> connected = Completer<_FakeMcpClient>();
  int connectCount = 0;

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    connectCount += 1;
    final client = _FakeMcpClient();
    if (!connected.isCompleted) connected.complete(client);
    return (client: client, error: null);
  }

  @override
  Future<void> disconnectClient(dynamic client) async {
    if (client is _FakeMcpClient) await client.close();
  }

  @override
  Future<void> forgetServer(String serverName) async {
    forgotten.add(serverName);
    await super.forgetServer(serverName);
  }
}

/// A pooled session whose call stays running until the test answers it, and
/// whose close fails that call the way a closed transport does.
class _FakeMcpClient {
  final Completer<void> callStarted = Completer<void>();
  final Completer<_FakeCallResult> _callResult =
      Completer<_FakeCallResult>();
  bool _closed = false;

  Future<List<Tool>> listTools() async => [
    Tool(
      name: 'hello',
      description: 'Says hello.',
      inputSchema: {'type': 'object'},
    ),
  ];

  Future<_FakeCallResult> callTool(
    String name,
    Map<String, dynamic> arguments,
  ) {
    if (!callStarted.isCompleted) callStarted.complete();
    return _callResult.future;
  }

  Future<void> close() async {
    _closed = true;
    if (_callResult.isCompleted) return;
    _callResult.completeError(StateError('MCP connection closed'));
    // Still delivered to a call awaiting it; this only keeps a session closed
    // with no call running from reporting an unhandled error.
    _callResult.future.ignore();
  }

  void answer(String text) {
    if (!_closed) _callResult.complete(_FakeCallResult(text));
  }
}

class _FakeCallResult {
  _FakeCallResult(this.text);

  final String text;
  final bool isError = false;
  List<_FakeTextContent> get content => [_FakeTextContent(text)];
}

class _FakeTextContent {
  _FakeTextContent(this.text);

  final String text;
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
    manager = _TrackingMcpRuntimeManager(
      settingsStore: settings,
      toolGroupStore: ToolGroupStore(settings: settings),
    );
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

  Future<void> turnOffDevice() => coordinator.saveMcpServer(
    scope: 'global',
    config: {
      'name': 'demo',
      'command': 'node',
      'transport': 'stdio',
      'authType': 'none',
      'disabled': true,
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
    'turning it off everywhere closes the session',
    () async {
      await saveDevice(enabled: true);
      await saveWorkspace(workspaceA, enabled: true);
      await saveWorkspace(workspaceB, enabled: false);

      // A conversation without a workspace still resolves the device scope,
      // so only turning that off too can leave nobody able to use it.
      await turnOffDevice();
      expect(manager.forgotten, isEmpty);

      await turnOffInWorkspaceA();

      expect(manager.forgotten, ['demo']);
    },
  );

  test(
    'a call in a conversation without a workspace keeps the session when the last workspace turns it off',
    () async {
      await saveDevice(enabled: true);
      await saveWorkspace(workspaceB, enabled: false);
      final call = manager
          .executeTool('mcp__demo__hello', const {})
          .then<Object?>((value) => value, onError: (Object error) => error);
      final client = await manager.connected.future;
      await client.callStarted.future;

      await turnOffInWorkspaceA();

      expect(manager.forgotten, isEmpty);
      client.answer('hello');
      expect(await call, 'hello');
    },
  );

  test('a damaged device document keeps the session and does not crash', () async {
    await saveDevice(enabled: true);
    // Whether a conversation without a workspace can use the connector is now
    // unknown, so the session must not be cut.
    await File('${home.path}/mcp_config.json').writeAsString('{damaged');
    final usage = McpSessionUsage(
      runtimeManager: manager,
      getSanadHome: () => home.path,
      readStoredWorkspaces: () async => const [],
    );

    await usage.releaseIfUnused('demo');

    expect(manager.forgotten, isEmpty);
  });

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
    await saveWorkspace(workspaceA, enabled: true);
    await saveWorkspace(workspaceB, enabled: false);
    await manager.listToolSpecs(workspacePath: workspaceA.path);
    expect(manager.connectCount, 1);

    await turnOffDevice();
    await turnOffInWorkspaceA();
    expect(manager.forgotten, ['demo']);

    await turnOnInWorkspaceA();
    await manager.listToolSpecs(workspacePath: workspaceA.path);

    expect(manager.connectCount, 2);
  });
}
