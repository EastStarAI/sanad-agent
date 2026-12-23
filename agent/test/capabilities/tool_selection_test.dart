import 'dart:io';

import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/sanad_settings_store.dart';
import 'package:sanad_agent/capabilities/mcp/tool_selection.dart';
import 'package:test/test.dart';

import '../support/isolated_sanad_test_home.dart';

/// A runtime manager whose connections return a fixed tool list.
class _TestRuntimeManager extends McpRuntimeManager {
  _TestRuntimeManager({
    required SanadSettingsStore settingsStore,
    required this.toolNames,
  }) : super(settingsStore: settingsStore);

  final List<String> toolNames;
  List<McpServerConfig> servers = const [];
  int connectCalls = 0;

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async =>
      servers;

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async {
    connectCalls += 1;
    return (client: _FakeClient(toolNames), error: null);
  }

  @override
  Future<void> disconnectClient(dynamic client) async {}
}

class _FakeClient {
  _FakeClient(this.toolNames);

  final List<String> toolNames;

  Future<List<Tool>> listTools() async => [
    for (final name in toolNames)
      Tool(name: name, description: name, inputSchema: const {'type': 'object'}),
  ];

  Future<Map<String, dynamic>> callTool(
    String name,
    Map<String, dynamic> arguments,
  ) async => {
    'content': [
      {'type': 'text', 'text': 'called $name'},
    ],
  };
}

void main() {
  useIsolatedSanadTestHome();
  group('selection matching', () {
    test('include and exclude accept glob patterns', () {
      const selection = McpToolSelection(
        include: ['read_*', 'list_issues'],
        exclude: ['*_secret'],
      );

      expect(selection.includes('read_file'), isTrue);
      expect(selection.includes('list_issues'), isTrue);
      expect(selection.includes('write_file'), isFalse);
      expect(selection.includes('read_secret'), isFalse);
    });

    test('an exclude pattern always wins over an include pattern', () {
      const selection = McpToolSelection(
        include: ['*'],
        exclude: ['delete_*'],
      );

      expect(selection.includes('update_issue'), isTrue);
      expect(selection.includes('delete_issue'), isFalse);
    });

    test('question marks match one character and patterns are not regexps', () {
      expect(
        const McpToolSelection(include: ['read_?']).includes('read_1'),
        isTrue,
      );
      expect(
        const McpToolSelection(include: ['read_?']).includes('read_12'),
        isFalse,
      );
      // A "." is literal, never "any character".
      expect(
        const McpToolSelection(include: ['issue.get']).includes('issueXget'),
        isFalse,
      );
      expect(
        const McpToolSelection(include: ['issue.get']).includes('issue.get'),
        isTrue,
      );
    });

    test('matching is case-insensitive and trims patterns', () {
      expect(
        const McpToolSelection(include: [' Read_* ']).includes('read_file'),
        isTrue,
      );
    });

    test('an absent selection means every tool and an empty one means none', () {
      expect(McpToolSelection.all.isAll, isTrue);
      expect(McpToolSelection.all.includes('anything'), isTrue);
      expect(McpToolSelection.none.isNone, isTrue);
      expect(McpToolSelection.none.includes('anything'), isFalse);

      // An explicit empty selection survives a JSON round trip as "no tool".
      expect(McpToolSelection.parse(McpToolSelection.none.toJson()).isNone, isTrue);
      expect(McpToolSelection.parse(McpToolSelection.none.toJson()).includes('x'), isFalse);
    });

    test('apply keeps the server order and drops unselected tools', () {
      const selection = McpToolSelection(include: ['b*', 'a*']);
      expect(selection.apply(['a1', 'c1', 'b2']), ['a1', 'b2']);
    });
  });

  group('documented precedence', () {
    test('user selection wins over the catalog default', () {
      expect(
        resolveConnectorToolSelection(
          userSelection: const McpToolSelection(include: ['mine']),
          catalogDefault: const McpToolSelection(include: ['theirs']),
        ),
        const McpToolSelection(include: ['mine']),
      );
    });

    test('the catalog default applies when the user chose nothing', () {
      expect(
        resolveConnectorToolSelection(
          userSelection: null,
          catalogDefault: const McpToolSelection(include: ['theirs']),
        ),
        const McpToolSelection(include: ['theirs']),
      );
    });

    test('every tool applies when neither selection exists', () {
      expect(
        resolveConnectorToolSelection(
          userSelection: null,
          catalogDefault: null,
        ).isAll,
        isTrue,
      );
    });

    test('an explicit empty user selection never widens to a default', () {
      final resolved = resolveConnectorToolSelection(
        userSelection: McpToolSelection.none,
        catalogDefault: const McpToolSelection(include: ['theirs']),
      );

      expect(resolved.isNone, isTrue);
      expect(resolved.includes('theirs'), isFalse);
    });
  });

  group('stored selection', () {
    test('round-trips through the connector configuration document', () {
      const selection = McpToolSelection(
        include: ['read_*'],
        exclude: ['read_secret'],
      );
      final config = McpServerConfig(
        name: 'example',
        serverUrl: 'https://mcp.example.com/mcp',
        authType: McpAuthType.none,
        toolSelection: selection,
      );

      final restored = McpServerConfig.fromJson(config.toConfigJson());

      expect(restored.toolSelection, selection);
      expect(
        (config.toSnapshotJson()['toolSelection'] as Map)['include'],
        ['read_*'],
      );
    });

    test('a malformed stored selection fails closed to no tool', () {
      final restored = McpServerConfig.fromJson({
        'name': 'example',
        'url': 'https://mcp.example.com/mcp',
        'toolSelection': {'include': 'not-a-list'},
      });

      expect(restored.toolSelection, McpToolSelection.none);
      expect(restored.isToolSelected('read_file'), isFalse);
    });

    test('the exact-name disabled list still wins', () {
      final config = McpServerConfig(
        name: 'example',
        serverUrl: 'https://mcp.example.com/mcp',
        disabledTools: const ['read_file'],
        toolSelection: const McpToolSelection(include: ['read_*']),
      );

      expect(config.isToolSelected('read_file'), isFalse);
      expect(config.isToolSelected('read_issue'), isTrue);
    });
  });

  group('runtime tool exposure', () {
    late Directory tempDir;
    late _TestRuntimeManager manager;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('connector-selection');
      manager = _TestRuntimeManager(
        settingsStore: SanadSettingsStore(homeDirectoryPath: tempDir.path),
        toolNames: const ['read_file', 'write_file', 'delete_file'],
      );
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    McpServerConfig server({McpToolSelection? selection}) => McpServerConfig(
      name: 'example',
      serverUrl: 'https://mcp.example.com/mcp',
      authType: McpAuthType.none,
      toolSelection: selection,
    );

    test('an unselected tool is absent from the model-facing catalog', () async {
      manager.servers = [
        server(
          selection: const McpToolSelection(include: ['read_*', 'write_*']),
        ),
      ];

      final specs = await manager.listToolSpecs();

      expect(
        specs.map((spec) => spec.displayName),
        ['read_file', 'write_file'],
      );
    });

    test('an unselected tool is rejected by the executor', () async {
      manager.servers = [
        server(selection: const McpToolSelection(exclude: ['delete_*'])),
      ];

      await expectLater(
        manager.executeTool('mcp__example__delete_file', const {}),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('not selected'),
          ),
        ),
      );
      expect(manager.connectCalls, 0);
    });

    test('a failed probe leaves the previous selection in place', () async {
      const previous = McpToolSelection(include: ['read_*']);
      final probe = _FailingRuntimeManager(
        settingsStore: SanadSettingsStore(homeDirectoryPath: tempDir.path),
        server: server(selection: previous),
      );

      final specs = await probe.listToolSpecs();

      // The server was unreachable, so nothing was enumerated and nothing was
      // rewritten: the stored selection is exactly what it was.
      expect(specs, isEmpty);
      expect(probe.servers.single.toolSelection, previous);
    });
  });
}

/// A manager whose connection attempt always fails.
class _FailingRuntimeManager extends McpRuntimeManager {
  _FailingRuntimeManager({
    required SanadSettingsStore settingsStore,
    required this.server,
  }) : super(settingsStore: settingsStore);

  final McpServerConfig server;
  List<McpServerConfig> get servers => [server];

  @override
  Future<List<McpServerConfig>> listServers({String? workspacePath}) async =>
      servers;

  @override
  Future<({dynamic client, String? error})> connectToClient(
    McpServerConfig config, {
    Map<String, String>? resolvedHeaders,
    Map<String, String>? resolvedEnvironment,
  }) async => (client: null, error: 'unreachable');
}
