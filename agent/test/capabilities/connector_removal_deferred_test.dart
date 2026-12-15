// Task 546 — removing one connector must leave every other connected
// connector's deferred tools served on the next turn without a daemon restart.
//
// The regression covers the live Asana removal path: the removed connector and
// another connected connector were cached together, the rebuild after removal
// hit a stale pooled connection on the surviving connector, and the partial
// offering was cached so every fresh session reported only the fixture tools.

import 'dart:convert';
import 'dart:io';

import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/discovery/discovery_bridges.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

McpServerConfig _server(String name) => McpServerConfig(
  name: name,
  enabled: true,
  command: 'node',
  authType: McpAuthType.none,
  transport: McpTransportType.stdio,
);

Tool _tool(String name) => Tool(
  name: name,
  description: 'Tool $name on its connector.',
  inputSchema: const {
    'type': 'object',
    'properties': <String, dynamic>{},
  },
);

class _FakeMcpClient {
  _FakeMcpClient(this.tools);

  final List<Tool> tools;
  int listToolsCalls = 0;
  bool failNextListTools = false;
  bool disconnected = false;

  Future<List<Tool>> listTools() async {
    listToolsCalls++;
    if (failNextListTools) {
      failNextListTools = false;
      throw StateError('MCP request failed with HTTP 401 Unauthorized.');
    }
    return tools;
  }

  Future<void> disconnect() async {
    disconnected = true;
  }
}

/// A managed runtime with simulated servers whose configurations and pooled
/// connections the test can change without a real MCP process or socket.
class _SimulatedConnectorManager extends McpRuntimeManager {
  _SimulatedConnectorManager({
    required this.servers,
    required Map<String, List<Tool>> toolsByServer,
  }) : _toolsByServer = toolsByServer;

  List<McpServerConfig> servers;
  final Map<String, List<Tool>> _toolsByServer;
  final Map<String, _FakeMcpClient> clients = {};

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async =>
      servers;

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    final client = _FakeMcpClient(_toolsByServer[config.name] ?? const []);
    clients[config.name] = client;
    return (client: client, error: null);
  }

  @override
  Future<void> disconnectClient(dynamic client) async {
    if (client is _FakeMcpClient) {
      await client.disconnect();
    }
  }
}

Future<ToolsRegistry> _startSession({
  required LocalRuntimeCatalog catalog,
  required String workspacePath,
  required String sessionId,
}) async {
  final registry = ToolsRegistry();
  registry.registerTools(
    await catalog.buildTools(
      registry: registry,
      request: AgentTurnRequest(
        sessionId: sessionId,
        message: 'find connector tools',
        workspaceId: workspacePath,
      ),
    ),
  );
  return registry;
}

Future<Map<String, dynamic>> _search(ToolsRegistry registry, String query) async {
  final result = await registry
      .getTool(ReservedToolNames.search)!
      .executeResult({'query': query});
  return jsonDecode(result.displayText) as Map<String, dynamic>;
}

void main() {
  useIsolatedSanadStateRoot();

  late Directory root;
  late Directory workspace;
  late _SimulatedConnectorManager manager;
  late LocalRuntimeCatalog catalog;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('connector-removal-deferred');
    workspace = Directory('${root.path}/workspace')
      ..createSync(recursive: true);
    manager = _SimulatedConnectorManager(
      servers: [_server('linear'), _server('asana'), _server('fixture')],
      toolsByServer: {
        'linear': [_tool('list_issues'), _tool('create_issue')],
        'asana': [_tool('search_tasks'), _tool('create_task')],
        'fixture': [_tool('ping')],
      },
    );
    catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: LocalWorkspaceRuntimeService(
        sanadHomePath: root.path,
        currentWorkingDirectory: workspace.path,
      ),
      mcpRuntimeManager: manager,
      permissionManager: PermissionManager(),
    );
  });

  tearDown(() async {
    await manager.dispose();
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<ToolsRegistry> startSession(String sessionId) => _startSession(
    catalog: catalog,
    workspacePath: workspace.path,
    sessionId: sessionId,
  );

  test(
    'removing one connector keeps the surviving connector searchable for a new session',
    () async {
      final before = await startSession('before-removal');
      expect(
        before.deferredSpecs.map((spec) => spec.name),
        unorderedEquals([
          'mcp__linear__list_issues',
          'mcp__linear__create_issue',
          'mcp__asana__search_tasks',
          'mcp__asana__create_task',
          'mcp__fixture__ping',
        ]),
      );
      final beforeLinear = await _search(before, 'linear');
      expect(beforeLinear['total_deferred'], 5);
      expect(beforeLinear['matched'], 2);

      // The user signs out and removes Asana. The surviving Linear connection
      // is pooled from the previous turn and answers the rebuild once with an
      // expired authorization, exactly as after a long-lived OAuth token ages
      // out while its connection stays open.
      manager.servers = manager.servers
          .where((server) => server.name != 'asana')
          .toList(growable: false);
      manager.clients['linear']!.failNextListTools = true;

      // A fresh conversation is a new session with a new registry.
      final after = await startSession('after-removal');
      final deferredNames = after.deferredSpecs
          .map((spec) => spec.name)
          .toList(growable: false);
      expect(
        deferredNames,
        unorderedEquals([
          'mcp__linear__list_issues',
          'mcp__linear__create_issue',
          'mcp__fixture__ping',
        ]),
      );
      expect(
        deferredNames.where((name) => name.startsWith('mcp__asana__')),
        isEmpty,
      );

      final linear = await _search(after, 'linear');
      expect(linear['total_deferred'], 3);
      expect(linear['matched'], 2);
      expect(linear['results'], hasLength(2));
      final asana = await _search(after, 'asana');
      expect(asana['matched'], 0);
      expect(asana['results'], isEmpty);
    },
  );

  test(
    'a stale pooled connection is reconnected once instead of withdrawing the connector',
    () async {
      await startSession('initial');
      // A per-connector selection change invalidates only Linear's cached
      // offering while its pooled connection stays open and fails once with
      // an expired authorization.
      manager.servers = [
        manager.servers[0].copyWith(disabledTools: const ['create_issue']),
        manager.servers[1],
        manager.servers[2],
      ];
      manager.clients['linear']!.failNextListTools = true;

      final after = await startSession('after-stale-connection');
      expect(
        after.deferredSpecs.map((spec) => spec.name),
        unorderedEquals([
          'mcp__linear__list_issues',
          'mcp__asana__search_tasks',
          'mcp__asana__create_task',
          'mcp__fixture__ping',
        ]),
      );
      final linear = await _search(after, 'linear');
      expect(linear['matched'], 1);
    },
  );

  test(
    'forgetting a removed connector leaves other connectors cached without re-listing',
    () async {
      await startSession('initial');
      final linearClient = manager.clients['linear']!;
      final fixtureClient = manager.clients['fixture']!;
      final linearCalls = linearClient.listToolsCalls;
      final fixtureCalls = fixtureClient.listToolsCalls;

      manager.servers = manager.servers
          .where((server) => server.name != 'asana')
          .toList(growable: false);
      await manager.forgetServer('asana');

      final after = await startSession('after-forget');
      expect(
        after.deferredSpecs.map((spec) => spec.name),
        unorderedEquals([
          'mcp__linear__list_issues',
          'mcp__linear__create_issue',
          'mcp__fixture__ping',
        ]),
      );
      expect(linearClient.listToolsCalls, linearCalls);
      expect(fixtureClient.listToolsCalls, fixtureCalls);
      expect(linearClient.disconnected, isFalse);
      expect(fixtureClient.disconnected, isFalse);
    },
  );
}
