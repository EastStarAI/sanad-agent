import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';
import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_windows_path/windows_path.dart';

class TestableMcpRuntimeManager extends McpRuntimeManager {
  TestableMcpRuntimeManager({
    required super.settingsStore,
    super.toolGroupStore,
  });

  int connectCallCount = 0;
  int disconnectCallCount = 0;
  List<McpServerConfig> mockServers = [];
  List<Tool>? mockTools;
  Completer<void>? listGate;
  Object? listError;
  Completer<void>? callGate;
  final List<FakeMcpClient> createdClients = [];

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async {
    return mockServers;
  }

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    connectCallCount++;
    final client = FakeMcpClient(
      config,
      tools: mockTools,
      listGate: listGate,
      listError: listError,
      callGate: callGate,
    );
    createdClients.add(client);
    return (client: client, error: null);
  }

  @override
  Future<void> disconnectClient(dynamic client) async {
    disconnectCallCount++;
    if (client is FakeMcpClient) {
      client.isDisconnected = true;
    }
  }
}

class FakeMcpClient {
  FakeMcpClient(
    this.config, {
    this.tools,
    this.listGate,
    this.listError,
    this.callGate,
  });
  final McpServerConfig config;
  final List<Tool>? tools;
  final Completer<void>? listGate;
  final Object? listError;
  final Completer<void>? callGate;
  int callCount = 0;
  bool isDisconnected = false;

  Future<dynamic> callTool(
    String name,
    Map<String, dynamic> arguments,
  ) async {
    callCount++;
    final gate = callGate;
    if (gate != null) await gate.future;
    if (isDisconnected) throw StateError('connection closed');
    return _FakeToolResult('ok:done');
  }

  Future<List<Tool>> listTools() async {
    final gate = listGate;
    if (gate != null) await gate.future;
    final error = listError;
    if (error != null) throw error;
    final override = tools;
    if (override != null) return override;
    return [
      Tool(
        name: 'hello',
        description: 'Mock Hello',
        inputSchema: {'type': 'object'},
      ),
    ];
  }
}

class _FakeToolResult {
  _FakeToolResult(this.text);
  final String text;
  bool get isError => false;
  List<Object> get content => [_FakeToolContent(text)];
}

class _FakeToolContent {
  _FakeToolContent(this.text);
  final String text;
}

void main() {
  useIsolatedSanadTestHome();
  group('McpRuntimeManager tests', () {
    late Directory tempDir;
    late SanadSettingsStore settingsStore;
    late TestableMcpRuntimeManager manager;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'mcp-runtime-manager-test',
      );
      settingsStore = SanadSettingsStore(homeDirectoryPath: tempDir.path);
      manager = TestableMcpRuntimeManager(settingsStore: settingsStore);
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test(
      'listToolSpecs caches specs and uses 0ms cache on same fingerprint',
      () async {
        final config1 = McpServerConfig(
          name: 'test-server',
          enabled: true,
          command: 'node',
          args: ['server.js'],
          env: const {'ENV': 'test'},
          authType: McpAuthType.none,
          transport: McpTransportType.stdio,
        );
        manager.mockServers = [config1];

        // First run: should connect and fetch
        final specs1 = await manager.listToolSpecs(
          workspacePath: 'workspace-a',
        );
        expect(specs1, hasLength(1));
        expect(specs1.first.name, equals('mcp__test-server__hello'));
        expect(manager.connectCallCount, equals(1));

        // Second run: same config, fingerprint matches -> cache hit (no new connect)
        final specs2 = await manager.listToolSpecs(
          workspacePath: 'workspace-a',
        );
        expect(specs2, hasLength(1));
        expect(specs2.first.name, equals('mcp__test-server__hello'));
        expect(manager.connectCallCount, equals(1)); // Still 1!
      },
    );

    test(
      'listToolSpecs invalidates cache and reconnects if server config changes',
      () async {
        final config1 = McpServerConfig(
          name: 'test-server',
          enabled: true,
          command: 'node',
          args: ['server.js'],
          authType: McpAuthType.none,
          transport: McpTransportType.stdio,
        );
        manager.mockServers = [config1];

        // First run: connect
        await manager.listToolSpecs(workspacePath: 'workspace-b');
        expect(manager.connectCallCount, equals(1));

        // Update config arguments: fingerprint changes
        final config2 = McpServerConfig(
          name: 'test-server',
          enabled: true,
          command: 'node',
          args: ['different-args.js'], // changed
          authType: McpAuthType.none,
          transport: McpTransportType.stdio,
        );
        manager.mockServers = [config2];

        // Second run: config changed -> cache invalidated -> reconnects!
        await manager.listToolSpecs(workspacePath: 'workspace-b');
        expect(manager.connectCallCount, equals(2));
        expect(
          manager.disconnectCallCount,
          equals(1),
        ); // Old connection disconnected
      },
    );

    test('listToolSpecs never closes a live session another workspace may use',
        () async {
      final config1 = McpServerConfig(
        name: 'server-1',
        enabled: true,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      final config2 = McpServerConfig(
        name: 'server-2',
        enabled: true,
        command: 'python',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      manager.mockServers = [config1, config2];

      await manager.listToolSpecs(workspacePath: 'workspace-c');
      expect(manager.connectCallCount, equals(2));

      // Remove server-2 and disable server-1 in this workspace. The pool is
      // shared by connector name, so this listing must not close a session
      // another workspace can still be using; execution refuses the disabled
      // connector on its own.
      final config1Disabled = McpServerConfig(
        name: 'server-1',
        enabled: false,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      manager.mockServers = [config1Disabled];

      final specs = await manager.listToolSpecs(workspacePath: 'workspace-c');
      expect(specs, isEmpty);
      expect(manager.disconnectCallCount, equals(0));
    });

    test('MCP stdio environment receives resolved Windows PATH once', () async {
      var reads = 0;
      final manager = McpRuntimeManager(
        settingsStore: settingsStore,
        windowsSystemPath: WindowsSystemPath(
          isWindows: true,
          runPowerShell: () async {
            reads++;
            return r'C:\system\bin';
          },
        ),
      );

      final first = await manager.buildSafeEnvironment(
        const {'TOKEN': 'configured'},
        platformEnvironment: const {
          'Path': r'C:\stale',
          'HOME': r'C:\home',
          'SECRET': 'excluded',
        },
      );
      final second = await manager.buildSafeEnvironment(
        null,
        platformEnvironment: const {'PATH': r'C:\other-stale'},
      );

      expect(first, {
        'HOME': r'C:\home',
        'PATH': r'C:\system\bin',
        'TOKEN': 'configured',
      });
      expect(second, {'PATH': r'C:\system\bin'});
      expect(reads, 1);
    });

    test(
      'explicit MCP server PATH overrides the resolved system PATH',
      () async {
        final manager = McpRuntimeManager(
          settingsStore: settingsStore,
          windowsSystemPath: WindowsSystemPath(
            isWindows: true,
            runPowerShell: () async => r'C:\system\bin',
          ),
        );

        final environment = await manager.buildSafeEnvironment(
          const {'Path': r'C:\server\bin'},
          platformEnvironment: const {'PATH': r'C:\stale'},
        );

        expect(environment, {'PATH': r'C:\server\bin'});
      },
    );

    test('a managed connection negotiates the era and keeps call semantics', () {
      final config = McpRuntimeManager.managedClientConfig();
      // Default `auto`: probe with `server/discover` first and fall back to
      // the `initialize` handshake for legacy servers.
      expect(config.era, ProtocolEra.auto);
      final client = McpClient.createClient(config);
      // 3.x validates `structuredContent` by default while a Sanad call reads
      // only the text content, so the managed policy turns the check off.
      expect(client.validateToolOutput, isTrue);
      McpRuntimeManager.applyManagedClientPolicy(client);
      expect(client.validateToolOutput, isFalse);

      expect(
        McpRuntimeManager.managedClientConfig(
          protocolEra: McpProtocolEra.legacy,
        ).era,
        ProtocolEra.legacy,
      );
      expect(
        McpRuntimeManager.managedClientConfig(
          protocolEra: McpProtocolEra.modern,
        ).era,
        ProtocolEra.modern,
      );
    });

    test(
      'a tool the server leaves undescribed is catalogued with an empty description',
      () async {
        manager.mockServers = [
          McpServerConfig(
            name: 'bare-server',
            enabled: true,
            command: 'node',
            authType: McpAuthType.none,
            transport: McpTransportType.stdio,
          ),
        ];
        // 3.x makes `description` optional on the wire; the catalog field and
        // the inspection payload stay a string, so an absent one is empty.
        manager.mockTools = [
          Tool(name: 'bare', inputSchema: const {'type': 'object'}),
        ];

        final specs = await manager.listToolSpecs(workspacePath: 'workspace-d');

        expect(specs, hasLength(1));
        expect(specs.single.name, equals('mcp__bare-server__bare'));
        expect(specs.single.description, isEmpty);
      },
    );

    test(
      'a disabled connector tool stays disabled across a reconnect',
      () async {
        // The per-server disable is the connector group state: it is written in
        // the connector document, so a reconnecting server reads its own disable
        // back instead of offering the tool again.
        await settingsStore.saveUserMcpConfigDocument({
          'mcpServers': {
            'demo-server': {
              'name': 'demo-server',
              'command': 'node',
              'transport': 'stdio',
              'enabled': true,
              'disabledTools': ['hello'],
            },
          },
        });

        // A restarted manager reads the document, not a session-scoped cache.
        final restarted = TestableMcpRuntimeManager(
          settingsStore: settingsStore,
        );
        restarted.mockServers = await settingsStore.readUserMcpServers();

        final specs = await restarted.listToolSpecs(workspacePath: null);
        expect(specs, isEmpty);
        await expectLater(
          restarted.executeTool('mcp__demo-server__hello', const {}),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('disabled'),
            ),
          ),
        );
      },
    );

    test('a connector tool narrowed off by tool control never executes', () async {
      await settingsStore.saveUserMcpConfigDocument({
        'mcpServers': {
          'demo-server': {
            'name': 'demo-server',
            'command': 'node',
            'transport': 'stdio',
            'enabled': true,
          },
        },
      });
      await settingsStore.saveAgentSettingsDocument({
        ToolGroupPolicy.documentKey: {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connector_tools': {
            'demo-server': ['hello'],
          },
        },
      });
      final controlled = TestableMcpRuntimeManager(
        settingsStore: settingsStore,
        toolGroupStore: ToolGroupStore(settings: settingsStore),
      );
      controlled.mockServers = await settingsStore.readUserMcpServers();

      await expectLater(
        controlled.executeTool('mcp__demo-server__hello', const {}),
        throwsA(
          isA<ToolPermissionDeniedException>().having(
            (error) => error.message,
            'message',
            allOf(contains("'hello'"), contains('demo-server')),
          ),
        ),
      );
      // The refusal happens before any connection is opened.
      expect(controlled.connectCallCount, 0);
      // Connector configuration is a separate owner and was not rewritten.
      final config = (await settingsStore.readUserMcpServers()).single;
      expect(config.enabled, isTrue);
      expect(config.disabledTools, isEmpty);

      // Removing the narrowing restores exactly this tool.
      await settingsStore.saveAgentSettingsDocument({
        ToolGroupPolicy.documentKey: {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
        },
      });
      final specs = await controlled.listToolSpecs(workspacePath: null);
      expect(
        specs.map((spec) => spec.name),
        contains('mcp__demo-server__hello'),
      );
    });

    test('a connector narrowed off by tool control is a permission refusal', () async {
      await settingsStore.saveUserMcpConfigDocument({
        'mcpServers': {
          'demo-server': {
            'name': 'demo-server',
            'command': 'node',
            'transport': 'stdio',
            'enabled': true,
          },
        },
      });
      await settingsStore.saveAgentSettingsDocument({
        ToolGroupPolicy.documentKey: {
          'version': ToolGroupPolicy.schemaVersion,
          'disabled': <String>[],
          'disabled_connectors': ['demo-server'],
        },
      });
      final controlled = TestableMcpRuntimeManager(
        settingsStore: settingsStore,
        toolGroupStore: ToolGroupStore(settings: settingsStore),
      );
      controlled.mockServers = await settingsStore.readUserMcpServers();

      await expectLater(
        controlled.executeTool('mcp__demo-server__hello', const {}),
        throwsA(
          isA<ToolPermissionDeniedException>().having(
            (error) => error.message,
            'message',
            contains('demo-server'),
          ),
        ),
      );
      expect(controlled.connectCallCount, 0);
    });

    test('a revoked connector is not retried by its running listing',
        () async {
      final config = McpServerConfig(
        name: 'test-server',
        enabled: true,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      manager.mockServers = [config];
      manager.listGate = Completer<void>();
      manager.listError = StateError('connection lost');

      final listing = manager.listToolSpecs();
      // The first connect is pending on its failing tool list.
      await Future<void>.delayed(Duration.zero);
      await manager.forgetServer('test-server');
      manager.listGate!.complete();
      final specs = await listing;

      // No second connection and no new child process after revocation.
      expect(specs, isEmpty);
      expect(manager.connectCallCount, 1);
      expect(manager.createdClients, hasLength(1));
      expect(manager.createdClients.single.isDisconnected, isTrue);
      expect(manager.cachedToolSpecsFor(config), isNull);
    });

    test('a reconfigured connector is not retried by its running listing',
        () async {
      final config = McpServerConfig(
        name: 'test-server',
        enabled: true,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      manager.mockServers = [config];
      manager.listGate = Completer<void>();
      manager.listError = StateError('connection lost');

      final listing = manager.listToolSpecs();
      // The first connect is pending on its failing tool list.
      await Future<void>.delayed(Duration.zero);
      manager.fenceToolSpecs('test-server');
      manager.listGate!.complete();
      final specs = await listing;

      // The old configuration is never opened again and nothing is cached.
      expect(specs, isEmpty);
      expect(manager.connectCallCount, 1);
      expect(manager.createdClients, hasLength(1));
      expect(manager.cachedToolSpecsFor(config), isNull);
    });

    test('a reconfigure during a running tool call neither cuts nor repeats it',
        () async {
      final config = McpServerConfig(
        name: 'test-server',
        enabled: true,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      manager.mockServers = [config];
      manager.callGate = Completer<void>();

      final call = manager.executeTool('mcp__test-server__hello', const {});
      await Future<void>.delayed(Duration.zero);
      // What a save does when the connector's configuration changed.
      manager.fenceToolSpecs('test-server');
      await Future<void>.delayed(Duration.zero);
      manager.callGate!.complete();

      expect(await call, 'ok:done');
      expect(manager.connectCallCount, 1);
      expect(manager.createdClients, hasLength(1));
      expect(manager.createdClients.first.callCount, 1);
    });

    test('a tool call interrupted by a disabled connector is not sent again',
        () async {
      final config = McpServerConfig(
        name: 'test-server',
        enabled: true,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      manager.mockServers = [config];
      manager.callGate = Completer<void>();

      final call = manager.executeTool('mcp__test-server__hello', const {});
      await Future<void>.delayed(Duration.zero);
      await manager.forgetServer('test-server');
      manager.callGate!.complete();

      await expectLater(call, throwsA(isA<StateError>()));
      expect(manager.connectCallCount, 1);
      expect(manager.createdClients, hasLength(1));
      expect(manager.createdClients.first.callCount, 1);
    });

    test('a failing listing that replaces the client under a call lets it answer',
        () async {
      final config = McpServerConfig(
        name: 'test-server',
        enabled: true,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      manager.mockServers = [config];
      manager.listError = StateError('stale listing');
      manager.callGate = Completer<void>();

      final call = manager.executeTool('mcp__test-server__hello', const {});
      while (manager.createdClients.isEmpty ||
          manager.createdClients.first.callCount == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      // A listing miss hits the stale pooled client and self-heals: its retry
      // closes that client and connects a fresh one. Nothing was saved.
      final listing = await manager.listToolSpecs();
      expect(listing, isEmpty);
      expect(manager.createdClients.first.isDisconnected, isTrue);
      manager.callGate!.complete();

      // The interrupted call still self-heals and answers once on a new client.
      await expectLater(call, completion('ok:done'));
      expect(manager.connectCallCount, 3);
      expect(
        manager.createdClients.where((client) => !client.isDisconnected),
        hasLength(1),
      );
    });

    test('an inspection records its tools for a cache-only settings read', () async {
      final server = McpServerConfig(
        name: 'demo-server',
        enabled: true,
        command: 'node',
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      manager.mockServers = [server];
      // Nothing connects just because a settings read asks.
      expect(manager.cachedToolSpecsFor(server), isNull);

      final result = await manager.verifyMcpConnection(
        server,
        workspacePath: 'workspace-w',
      );
      expect(result.success, isTrue);
      // The answer belongs to the effective configuration, not to the
      // workspace that resolved it: a settings read from any workspace is
      // served by the same entry.
      expect(
        manager.cachedToolSpecsFor(server)?.map((spec) => spec.name),
        contains('mcp__demo-server__hello'),
      );
    });

    test('a draft or stale inspection is never served as the connector cache', () async {
      final server = McpServerConfig(
        name: 'demo-server',
        enabled: true,
        command: 'node',
        args: const ['server.js'],
        authType: McpAuthType.none,
        transport: McpTransportType.stdio,
      );
      manager.mockServers = [server];
      expect((await manager.verifyMcpConnection(server)).success, isTrue);

      // A draft test with the same name but another configuration lists a
      // different tool set: it must neither be served nor overwrite the
      // connector's effective listing.
      manager.mockTools = [
        Tool(name: 'draft_tool', inputSchema: const {'type': 'object'}),
      ];
      final draft = server.copyWith(command: 'node-draft');
      expect((await manager.verifyMcpConnection(draft)).success, isTrue);
      expect(manager.cachedToolSpecsFor(draft), isNull);
      final served = manager
          .cachedToolSpecsFor(server)
          ?.map((spec) => spec.name)
          .toList();
      expect(served, contains('mcp__demo-server__hello'));
      expect(served, isNot(contains('mcp__demo-server__draft_tool')));

      // Changing the effective configuration makes the recorded entry stale.
      final changed = server.copyWith(args: const ['other.js']);
      manager.mockServers = [changed];
      expect(manager.cachedToolSpecsFor(changed), isNull);
    });
  });
}
