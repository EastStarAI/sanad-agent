// Task 546h — a disconnected connector stops naming its tools.
//
// The registry only ever adds, so a connector that was removed or disabled kept
// naming its tools in the deferred listing while `tool_call` refused them. The
// turn's connector offering now comes from the runtime manager, and every
// deferred projection and lookup is narrowed to it — without unregistering a
// live tool.

import 'dart:convert';
import 'dart:io';

import 'package:mcp_client/mcp_client.dart';
import 'package:sanad_agent/capabilities/discovery/discovery_bridges.dart';
import 'package:sanad_agent/capabilities/discovery/tool_search_bridges.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_runtime_manager.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/mcp/mcp_tool_specs_listing.dart';
import 'package:sanad_agent/capabilities/mcp/tool_selection.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

import '../support/deferred_connector_fixture.dart';
import '../support/isolated_sanad_test_home.dart';

final LocalToolSpec _githubSpec = connectorToolSpec(
  server: 'github',
  name: 'create_issue',
  description: 'Create a GitHub issue with a title and a body.',
  inputSchema: const {
    'type': 'object',
    'properties': {
      'title': {'type': 'string'},
    },
  },
);

const LocalToolSpec _pluginSpec = LocalToolSpec(
  name: 'plugin_audit_page',
  displayName: 'Audit Page',
  description: 'Audit one web page for accessibility problems.',
  inputSchema: {
    'type': 'object',
    'properties': {
      'url': {'type': 'string'},
    },
  },
  source: {'type': 'plugin', 'id': 'page-audit'},
  category: 'web',
  workspaceRequired: false,
  approval: {'mode': 'default', 'sensitive': false},
  execution: {'target': 'local_runtime'},
);

class _SpecTool extends SpecBackedTool {
  _SpecTool(this.toolSpec);

  @override
  final LocalToolSpec toolSpec;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => ToolExecutionResult.text('${toolSpec.name} ran');

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

/// A connector or plugin tool that records whether it ran.
class _RecordingTool extends _SpecTool {
  _RecordingTool(super.toolSpec);

  int calls = 0;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    calls++;
    return ToolExecutionResult.text('${toolSpec.name} ran');
  }
}

/// One session's registry, advanced one turn at a time the way the catalog
/// advances it: the runtime manager's offering first, then this turn's tools,
/// then the bridges that read the deferred set.
class _Session {
  final ToolsRegistry registry = ToolsRegistry();

  void startTurn(Iterable<BaseTool> tools, {Set<String>? offered}) {
    if (offered != null) registry.applyConnectorOffering(offered);
    for (final tool in tools) {
      registry.registerTool(tool);
    }
    registry.registerTools(buildToolSearchBridges(registry: registry));
  }

  /// The listing the model receives before it searches.
  String get listing => registry.getSpec(ReservedToolNames.search)!.description;

  Future<ToolExecutionResult> search(String query) async => registry
      .getTool(ReservedToolNames.search)!
      .executeResult({'query': query});

  Future<ToolExecutionResult> describe(String name) async => registry
      .getTool(ReservedToolNames.describe)!
      .executeResult({'name': name});

  Future<ToolExecutionResult> call(String name) async =>
      registry.getTool(ReservedToolNames.call)!.executeResult({'name': name});
}

void main() {
  useIsolatedSanadStateRoot();

  group('connector offering', () {
    late _RecordingTool connector;
    late _RecordingTool plugin;

    setUp(() {
      connector = _RecordingTool(_githubSpec);
      plugin = _RecordingTool(_pluginSpec);
    });

    test('a withdrawn connector leaves the listing, search, describe, and call',
        () async {
      final session = _Session();
      session.startTurn(
        [connector, plugin],
        offered: {'mcp__github__create_issue'},
      );
      expect(session.listing, contains('mcp__github__create_issue'));

      // The connector is removed: the runtime manager offers nothing, and the
      // session keeps the same registry.
      session.startTurn([connector, plugin], offered: const {});

      expect(session.listing, isNot(contains('mcp__github__create_issue')));
      expect(
        session.registry.deferredSpecs.map((spec) => spec.name),
        isNot(contains('mcp__github__create_issue')),
      );
      // The no-removal invariant: the tool is still registered and still known.
      expect(
        session.registry.allSpecs.map((spec) => spec.name),
        contains('mcp__github__create_issue'),
      );

      final searched = jsonDecode(
        (await session.search('create_issue')).displayText,
      );
      // Only the plugin is still deferred, and the withdrawn connector's name
      // matches nothing.
      expect(searched['total_deferred'], 1);
      expect(searched['matched'], 0);
      expect(searched['results'], isEmpty);

      final described = await session.describe('mcp__github__create_issue');
      expect(described.isError, isTrue);
      expect(described.errorCode, ToolResultErrorCode.permissionDenied);
      expect(described.displayText, contains('no longer offered'));
      expect(described.displayText, contains('github'));
      expect(described.displayText, isNot(contains('input_schema')));

      final called = await session.call('mcp__github__create_issue');
      expect(called.isError, isTrue);
      expect(called.errorCode, ToolResultErrorCode.permissionDenied);
      expect(called.displayText, contains('no longer offered'));
      expect(called.displayText, contains('github'));
      expect(connector.calls, 0);

      // A name the registry does not serve is never wrapped for the bridge.
      expect(session.registry.getTool('mcp__github__create_issue'), isNull);
      expect(
        session.registry.resolveExecution('mcp__github__create_issue', const {}),
        isNull,
      );
    });

    test('a connector that still offers its tools keeps them', () async {
      final session = _Session();
      session.startTurn(
        [connector],
        offered: {'mcp__github__create_issue'},
      );

      expect(session.listing, contains('mcp__github__create_issue'));
      final described = await session.describe('mcp__github__create_issue');
      expect(described.isError, isFalse);
      expect(jsonDecode(described.displayText)['deferred'], isTrue);

      final called = await session.call('mcp__github__create_issue');
      expect(called.isError, isFalse);
      expect(connector.calls, 1);
    });

    test('never withdraws a plugin tool', () async {
      final session = _Session();
      session.startTurn([connector, plugin], offered: const {});

      expect(session.listing, isNot(contains('mcp__github__create_issue')));
      expect(session.listing, contains('plugin_audit_page'));
      final called = await session.call('plugin_audit_page');
      expect(called.isError, isFalse);
      expect(plugin.calls, 1);
    });

    test('a registry without an offering serves every registration', () async {
      final session = _Session();
      session.startTurn([connector]);

      expect(session.registry.connectorOffering, isNull);
      expect(session.listing, contains('mcp__github__create_issue'));
      expect(
        (await session.call('mcp__github__create_issue')).isError,
        isFalse,
      );
      expect(connector.calls, 1);
    });

    test('a resumed copy keeps the offering', () {
      final session = _Session();
      session.startTurn([connector], offered: const {});

      final clone = session.registry.copy();

      expect(clone.connectorOffering, isEmpty);
      expect(clone.deferredSpecs, isEmpty);
      expect(clone.getTool('mcp__github__create_issue'), isNull);
    });

    test(
      'a connector tool excluded by configuration refuses as permission_denied',
      () async {
        Future<List<LocalToolSpec>> listingSpecs(McpServerConfig config) {
          final listing = McpToolSpecsListing(
            listServers: (_) async => [config],
            listTools: (_) async => [
              Tool(
                name: 'create_issue',
                description: 'Create a GitHub issue.',
                inputSchema: const {'type': 'object'},
              ),
            ],
            closeConnection: (_) async {},
            activeServerNames: () => const [],
          );
          return listing.list(workspacePath: null);
        }

        final allowedConfig = McpServerConfig(
          name: 'github',
          enabled: true,
          serverUrl: 'https://example.test/mcp',
          transport: McpTransportType.streamableHttp,
        );
        final allowedSpecs = await listingSpecs(allowedConfig);
        expect(
          allowedSpecs.map((spec) => spec.name),
          contains('mcp__github__create_issue'),
        );

        for (final config in [
          allowedConfig.copyWith(disabledTools: const ['create_issue']),
          allowedConfig.copyWith(
            toolSelection: const McpToolSelection(exclude: ['create_issue']),
          ),
        ]) {
          // The connector configuration excludes the tool from this turn's
          // offering, though the session registered and offered it before.
          final excludedSpecs = await listingSpecs(config);
          expect(excludedSpecs, isEmpty);

          final connector = _RecordingTool(_githubSpec);
          final session = _Session();
          session.startTurn(
            [connector],
            offered: {for (final spec in allowedSpecs) spec.name},
          );
          session.startTurn(
            [connector],
            offered: {for (final spec in excludedSpecs) spec.name},
          );

          for (final result in [
            await session.describe('mcp__github__create_issue'),
            await session.call('mcp__github__create_issue'),
          ]) {
            expect(result.isError, isTrue);
            expect(result.errorCode, ToolResultErrorCode.permissionDenied);
            expect(result.displayText, contains('no longer offered'));
            expect(result.displayText, contains('github'));
            expect(result.displayText, isNot(contains('is not registered')));
          }
          expect(connector.calls, 0);
        }
      },
    );
  });

  group('a connector removed between turns', () {
    late Directory root;
    late Directory workspace;
    late _MutableOfferingManager manager;
    late LocalRuntimeCatalog catalog;
    late ToolsRegistry registry;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('connector-prune');
      workspace = Directory('${root.path}/workspace')
        ..createSync(recursive: true);
      manager = _MutableOfferingManager(specs: [_githubSpec]);
      catalog = LocalRuntimeCatalog(
        workspaceRuntimeService: LocalWorkspaceRuntimeService(
          sanadHomePath: root.path,
          currentWorkingDirectory: workspace.path,
        ),
        mcpRuntimeManager: manager,
      );
      registry = ToolsRegistry();
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    Future<void> startTurn() async {
      registry.registerTools(
        await catalog.buildTools(
          registry: registry,
          request: AgentTurnRequest(
            sessionId: 'prune',
            message: 'prune',
            workspaceId: workspace.path,
          ),
        ),
      );
    }

    test('stops naming its tools on the next turn', () async {
      await startTurn();
      expect(manager.specs, hasLength(1));
      expect(
        registry.getSpec(ReservedToolNames.search)!.description,
        contains('mcp__github__create_issue'),
      );

      // The user disabled or removed the connector: the runtime manager now
      // offers nothing, and the session keeps the same registry.
      manager.specs = const [];
      await startTurn();

      final listing = registry.getSpec(ReservedToolNames.search)!.description;
      expect(listing, isNot(contains('mcp__github__create_issue')));
      expect(registry.deferredSpecs, isEmpty);
      // Registered for the session, then withdrawn by its connector.
      expect(
        registry.allSpecs.map((spec) => spec.name),
        contains('mcp__github__create_issue'),
      );

      final called = await registry
          .getTool(ReservedToolNames.call)!
          .executeResult({'name': 'mcp__github__create_issue'});
      expect(called.isError, isTrue);
      expect(called.errorCode, ToolResultErrorCode.permissionDenied);
      expect(called.displayText, contains('no longer offered'));
      expect(called.displayText, contains('github'));
    });

    test('keeps naming them while the connector is offered', () async {
      await startTurn();
      await startTurn();

      expect(registry.connectorOffering, {'mcp__github__create_issue'});
      expect(
        registry.getSpec(ReservedToolNames.search)!.description,
        contains('mcp__github__create_issue'),
      );
      final described = await registry
          .getTool(ReservedToolNames.describe)!
          .executeResult({'name': 'mcp__github__create_issue'});
      expect(described.isError, isFalse);
    });
  });
}

/// A runtime manager whose per-turn offering the test can change.
class _MutableOfferingManager extends McpRuntimeManager {
  _MutableOfferingManager({required this.specs});

  List<LocalToolSpec> specs;

  @override
  Future<List<LocalToolSpec>> listToolSpecs({String? workspacePath}) async =>
      specs;
}
