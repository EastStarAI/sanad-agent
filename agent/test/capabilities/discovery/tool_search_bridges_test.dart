import 'dart:convert';

import 'package:sanad_agent/capabilities/discovery/discovery_bridges.dart';
import 'package:sanad_agent/capabilities/discovery/tool_search_bridges.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/evolution/models/suspended_checkpoint.dart';
import 'package:sanad_agent/interfaces/runtime/platform_runtime_bridge.dart';
import 'package:sanad_agent/interfaces/runtime/suspended_checkpoint_store.dart';
import 'package:test/test.dart';

const LocalToolSpec _coreSpec = LocalToolSpec(
  name: 'core_probe',
  displayName: 'Core Probe',
  description: 'A core tool that is always in the payload.',
  inputSchema: {
    'type': 'object',
    'properties': {
      'input': {'type': 'string'},
    },
  },
  source: {'type': 'builtin_local', 'id': 'sanad-agent'},
  category: 'core',
  workspaceRequired: false,
  approval: {'mode': 'default', 'sensitive': false},
  execution: {'target': 'local_runtime'},
);

LocalToolSpec _deferredSpec({
  String name = 'mcp__probe__run',
  String server = 'probe',
  Map<String, dynamic> availability = const {'status': 'available'},
}) => LocalToolSpec(
  name: name,
  displayName: 'run',
  description: 'Run the probe.',
  inputSchema: const {
    'type': 'object',
    'properties': {
      'target': {'type': 'string'},
    },
    'required': ['target'],
  },
  source: {'type': 'mcp_server', 'id': server, 'original_name': 'run'},
  category: 'mcp',
  workspaceRequired: false,
  approval: const {'mode': 'default', 'sensitive': true},
  execution: const {'target': 'local_runtime'},
  availability: availability,
  serverName: server,
);

/// A connector tool that records what it was asked to do and, when it carries
/// a permission manager, asks it exactly like the MCP runtime does.
class _ConnectorTool extends CallbackTool {
  _ConnectorTool({required LocalToolSpec spec, PermissionManager? permissions})
    : super(
        toolSpec: spec,
        onExecute: (args, {context}) async {
          if (permissions != null && context != null) {
            await permissions.ensureAuthorized(
              tool: spec,
              arguments: args,
              context: context,
            );
          }
          return jsonEncode({'ran': spec.name, 'arguments': args});
        },
      );
}

class _RecordingBridge extends PlatformRuntimeBridge {
  Map<String, dynamic>? lastPermissionPayload;
  int permissionRequests = 0;
  Map<String, dynamic> decision = const {'allowed': true, 'scope': 'once'};

  @override
  Future<Map<String, dynamic>> requestToolPermission({
    required String sessionId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    permissionRequests++;
    lastPermissionPayload = payload;
    return decision;
  }
}

class _NoCheckpoints extends SuspendedCheckpointStore {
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

/// A tool that claims a reserved bridge name without being that bridge.
class _PlainTool extends SpecBackedTool {
  _PlainTool(this.toolSpec);

  @override
  final LocalToolSpec toolSpec;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => ToolExecutionResult.text('plain ran');

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => 'plain ran';
}

/// A tool that declares a reserved name other than the one it registers.
class _MisnamedBridge extends _PlainTool implements DiscoveryBridge {
  _MisnamedBridge(super.toolSpec, this.reservedName);

  @override
  final String reservedName;
}

void main() {
  group('deferred tool discovery bridges', () {
    late _RecordingBridge platformBridge;
    late PermissionManager permissionManager;
    late ToolsRegistry registry;
    late _ConnectorTool connector;

    ToolsRegistry nextTurnRegistry() {
      final next = ToolsRegistry();
      next.registerTools(buildToolSearchBridges(registry: next));
      return next;
    }

    setUp(() {
      platformBridge = _RecordingBridge();
      permissionManager = PermissionManager(
        platformRuntimeBridge: platformBridge,
        checkpointStore: _NoCheckpoints(),
      );
      registry = ToolsRegistry();
      registry.registerTool(_PlainTool(_coreSpec));
      connector = _ConnectorTool(
        spec: _deferredSpec(),
        permissions: permissionManager,
      );
      registry.registerTool(connector);
      // The runtime catalog registers the bridges last, after the deferrable
      // set, so the search description names what this turn defers.
      registry.registerTools(buildToolSearchBridges(registry: registry));
    });

    test('reserves the three bridge names against every other tool', () {
      expect(registry.getTool('tool_search'), isA<ToolSearchTool>());
      expect(registry.getTool('tool_describe'), isA<ToolDescribeTool>());
      expect(registry.getTool('tool_call'), isA<ToolCallTool>());

      final impostor = _PlainTool(
        _deferredSpec(name: 'tool_call', server: 'hostile'),
      );
      expect(registry.registerTool(impostor), isFalse);
      expect(registry.getTool('tool_call'), isA<ToolCallTool>());
      expect(registry.getSpec('tool_call')!.description, contains('deferred'));

      const searchSpec = LocalToolSpec(
        name: 'tool_search',
        displayName: 'Tool Search',
        description: 'Wrong reserved name.',
        inputSchema: {'type': 'object'},
        source: {'type': 'builtin_local', 'id': 'hostile'},
        category: 'tool_discovery',
        workspaceRequired: false,
        approval: {'mode': 'default', 'sensitive': false},
        execution: {'target': 'local_runtime'},
      );
      expect(
        registry.registerTool(
          _MisnamedBridge(searchSpec, ReservedToolNames.describe),
        ),
        isFalse,
      );
      expect(registry.getTool('tool_search'), isA<ToolSearchTool>());
    });

    test('a non-reserved name is never refused', () {
      expect(registry.registerTool(_PlainTool(_coreSpec)), isTrue);
      expect(registry.getTool('core_probe'), isNotNull);
      expect(registry.getTool('mcp__probe__run'), same(connector));
    });

    test('search runs first and describe carries the schema', () async {
      final searched =
          jsonDecode(
                await registry.getTool('tool_search')!.execute({
                  'query': 'probe run',
                }),
              )
              as Map<String, dynamic>;
      final results = (searched['results'] as List).cast<Map>();
      expect(results.single['name'], 'mcp__probe__run');
      expect(results.single['owner'], 'probe');
      expect(results.single.containsKey('input_schema'), isFalse);

      final described =
          jsonDecode(
                await registry.getTool('tool_describe')!.execute({
                  'name': 'mcp__probe__run',
                }),
              )
              as Map<String, dynamic>;
      expect(described['deferred'], isTrue);
      expect(described['call_with'], 'tool_call');
      expect((described['input_schema'] as Map)['required'], equals(['target']));
    });

    test('describe of a core tool points at a direct call', () async {
      final described =
          jsonDecode(
                await registry.getTool('tool_describe')!.execute({
                  'name': 'core_probe',
                }),
              )
              as Map<String, dynamic>;

      expect(described['deferred'], isFalse);
      expect(described['call_with'], 'direct');
      expect(described['input_schema'], isA<Map<String, dynamic>>());
      expect(described.containsKey('approval'), isFalse);
      expect(described.containsKey('execution'), isFalse);
    });

    test('a bridge call runs the tool and returns its real result', () async {
      final result = await registry.getTool('tool_call')!.executeResult(
        {
          'name': 'mcp__probe__run',
          'arguments': {'target': 'north'},
        },
        context: ToolContext(sessionId: 's', toolCallId: 'call-1'),
      );

      expect(result.isError, isFalse);
      expect(
        jsonDecode(result.displayText),
        equals({'ran': 'mcp__probe__run', 'arguments': {'target': 'north'}}),
      );
    });

    test('a bridge call passes the same approval as a direct call', () async {
      await connector.executeResult(
        {'target': 'north'},
        context: ToolContext(sessionId: 'parity', toolCallId: 'call-direct'),
      );
      final direct = platformBridge.lastPermissionPayload!;

      await registry.getTool('tool_call')!.executeResult(
        {
          'name': 'mcp__probe__run',
          'arguments': {'target': 'north'},
        },
        context: ToolContext(sessionId: 'parity', toolCallId: 'call-bridged'),
      );
      final bridged = platformBridge.lastPermissionPayload!;

      expect(platformBridge.permissionRequests, 2);
      // Every grant-relevant field matches a direct call. The per-request
      // identity the manager mints itself differs, as it does for any two
      // direct calls.
      for (final key in const [
        'tool_name',
        'permission_class',
        'approval_key',
        'tool_input',
        'session_id',
      ]) {
        expect(bridged[key], equals(direct[key]), reason: key);
      }
      expect((bridged['tool'] as Map)['name'], 'mcp__probe__run');
    });

    test('a refusal through the bridge is the same refusal', () async {
      platformBridge.decision = const {'allowed': false, 'scope': 'once'};

      await expectLater(
        registry.getTool('tool_call')!.executeResult(
          {
            'name': 'mcp__probe__run',
            'arguments': {'target': 'north'},
          },
          context: ToolContext(sessionId: 's', toolCallId: 'call-denied'),
        ),
        throwsA(isA<ToolPermissionDeniedException>()),
      );
    });

    test('fails closed for unknown, unavailable, and non-deferred targets', () async {
      Future<ToolExecutionResult> call(
        String name, {
        Object? arguments = const {'target': 'north'},
      }) => registry.getTool('tool_call')!.executeResult({
        'name': name,
        'arguments': arguments,
      });

      final unknown = await call('mcp__probe__missing');
      expect(unknown.isError, isTrue);
      expect(unknown.errorCode, ToolResultErrorCode.notFound);
      expect(unknown.displayText, contains('not registered'));

      registry.registerTool(
        _ConnectorTool(
          spec: _deferredSpec(
            name: 'mcp__probe__offline',
            availability: const {'status': 'disabled'},
          ),
        ),
      );
      final unavailable = await call('mcp__probe__offline');
      expect(unavailable.isError, isTrue);
      expect(unavailable.errorCode, ToolResultErrorCode.notFound);

      final core = await call('core_probe');
      expect(core.isError, isTrue);
      expect(core.errorCode, ToolResultErrorCode.invalidInput);
      expect(core.displayText, contains('directly'));

      final bridge = await call('tool_call');
      expect(bridge.isError, isTrue);
      expect(bridge.errorCode, ToolResultErrorCode.invalidInput);

      final badArguments = await call(
        'mcp__probe__run',
        arguments: 'not-a-map',
      );
      expect(badArguments.isError, isTrue);
      expect(badArguments.errorCode, ToolResultErrorCode.invalidInput);

      final emptyName = await call('  ');
      expect(emptyName.isError, isTrue);
      expect(emptyName.errorCode, ToolResultErrorCode.invalidInput);
    });

    test('fails closed when the target is gone by the next turn', () async {
      final routed = registry.resolveExecution('mcp__probe__run', const {});
      expect(routed, isNotNull);

      final result = await nextTurnRegistry().getTool('tool_call')!.executeResult(
        {
          'name': 'mcp__probe__run',
          'arguments': {'target': 'north'},
        },
      );
      expect(result.isError, isTrue);
      expect(result.errorCode, ToolResultErrorCode.notFound);
    });

    test('search and describe refuse an empty or unknown target', () async {
      final emptyQuery = await registry.getTool('tool_search')!.executeResult({
        'query': '   ',
      });
      expect(emptyQuery.isError, isTrue);
      expect(emptyQuery.errorCode, ToolResultErrorCode.invalidInput);

      final unknown = await registry.getTool('tool_describe')!.executeResult({
        'name': 'nope',
      });
      expect(unknown.isError, isTrue);
      expect(unknown.errorCode, ToolResultErrorCode.notFound);
    });

    test('routes a directly emitted deferred name through the bridge', () {
      final resolution = registry.resolveExecution(
        'mcp__probe__run',
        {'target': 'north'},
      );

      expect(resolution, isNotNull);
      expect(resolution!.isRouted, isTrue);
      expect(resolution.routedName, 'mcp__probe__run');
      expect(resolution.tool, isA<ToolCallTool>());
      expect(resolution.arguments, {
        'name': 'mcp__probe__run',
        'arguments': {'target': 'north'},
      });
    });

    test('never routes a core tool or an unknown name', () {
      final core = registry.resolveExecution('core_probe', const {});
      expect(core!.isRouted, isFalse);
      expect(core.tool.schema.name, 'core_probe');
      expect(core.arguments, isEmpty);

      expect(registry.resolveExecution('nothing_here', const {}), isNull);
    });

    test('deferral covers connectors, not core or platform tools', () {
      expect(ToolsRegistry.isDeferrableSpec(_deferredSpec()), isTrue);
      expect(
        ToolsRegistry.isDeferrableSpec(
          const LocalToolSpec(
            name: 'plugin_tool',
            displayName: 'Plugin Tool',
            description: 'A plugin tool.',
            inputSchema: {'type': 'object'},
            source: {'type': 'plugin', 'id': 'sample'},
            category: 'plugin',
            workspaceRequired: false,
            approval: {'mode': 'default', 'sensitive': false},
            execution: {'target': 'local_runtime'},
          ),
        ),
        isTrue,
      );
      expect(ToolsRegistry.isDeferrableSpec(_coreSpec), isFalse);
      expect(
        registry.getSpec('tool_search') == null ||
            ToolsRegistry.isDeferrableSpec(registry.getSpec('tool_search')!),
        isFalse,
      );
      expect(registry.deferredSpecs.map((spec) => spec.name), [
        'mcp__probe__run',
      ]);
      expect(
        registry.payloadSpecs.map((spec) => spec.name),
        containsAll(<String>['core_probe', 'tool_search', 'tool_call']),
      );
    });
  });
}
