// Task 546h — the model-facing tools array is byte-stable by construction.
//
// The provider caches the request prefix, so the tools array it receives must
// be a function of the tool set alone. These tests prove the projection owns
// that order instead of inheriting registration order: the same set registered
// in a different sequence, and a tool registered after the turn began, both
// produce one sorted array with the discovery bridges closing it.

import 'package:sanad_agent/capabilities/discovery/discovery_bridges.dart';
import 'package:sanad_agent/capabilities/discovery/tool_search_bridges.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:test/test.dart';

import '../support/deferred_connector_fixture.dart';

/// A tool whose whole identity is its name and source, which is all the
/// projection reads.
class _StubTool extends SpecBackedTool {
  _StubTool(this.toolSpec);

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
  }) async => '${toolSpec.name} ran';
}

LocalToolSpec _spec(String name, {String sourceType = 'builtin_local'}) =>
    LocalToolSpec(
      name: name,
      displayName: name,
      description: 'The $name tool.',
      inputSchema: const {'type': 'object'},
      source: {'type': sourceType, 'id': 'fixture'},
      category: sourceType == ToolsRegistry.connectorSourceType
          ? 'mcp'
          : 'core',
      workspaceRequired: false,
      approval: const {'mode': 'default', 'sensitive': false},
      execution: const {'target': 'local_runtime'},
    );

/// The core payload of a realistic turn, in the order the catalog happens to
/// register it: workspace tools, then web, shell, and the bridges last.
List<BaseTool> _coreTools() => [
  _StubTool(_spec('web_search')),
  _StubTool(_spec('web_fetch')),
  _StubTool(_spec('shell_execute')),
  _StubTool(_spec('file_read')),
  _StubTool(_spec('file_write')),
  _StubTool(_spec('view_image')),
];

ToolsRegistry _registryOf(
  Iterable<BaseTool> tools, {
  bool bridgesFirst = false,
}) {
  final registry = ToolsRegistry();
  final bridges = buildToolSearchBridges(registry: registry);
  if (bridgesFirst) {
    registry.registerTools(bridges);
    registry.registerTools(tools.toList());
  } else {
    registry.registerTools(tools.toList());
    registry.registerTools(bridges);
  }
  return registry;
}

List<String> _names(Iterable<BaseTool> tools) => [
  for (final tool in tools) tool.schema.name,
];

void main() {
  group('model-facing payload order', () {
    test('is byte-identical when the same tools register in another order', () {
      final tools = _coreTools();
      final forward = _registryOf(tools);
      final reversed = _registryOf(tools.reversed);
      final shuffled = _registryOf([
        tools[3],
        tools[0],
        tools[5],
        tools[2],
        tools[4],
        tools[1],
      ]);

      expect(_names(forward.payloadTools), isNot(_names(_coreTools())));
      expect(_names(reversed.payloadTools), _names(forward.payloadTools));
      expect(
        modelToolPayloadJson(shuffled.payloadTools),
        modelToolPayloadJson(forward.payloadTools),
      );
      expect(
        forward.payloadTools.map((tool) => tool.schema.name).toList(),
        orderedEquals(<String>[
          'file_read',
          'file_write',
          'shell_execute',
          'view_image',
          'web_fetch',
          'web_search',
          'tool_call',
          'tool_describe',
          'tool_search',
        ]),
      );
    });

    test('pays no attention to when a tool joined the turn', () {
      final registry = _registryOf(_coreTools());
      final before = _names(registry.payloadTools);

      // A tool that arrives after the session began — a restart completed, a
      // later turn assembled a family the first turn did not have.
      registry.registerTool(_StubTool(_spec('archive_store')));
      final after = _names(registry.payloadTools);

      expect(after, isNot(before));
      // Sorted position, not the tail the append produced.
      expect(after.indexOf('archive_store'), 0);
      expect(after, orderedEquals(<String>[
        'archive_store',
        ...before,
      ]));
    });

    test('keeps the bridges last even when they register first', () {
      final registry = _registryOf(
        _coreTools(),
        bridgesFirst: true,
      )..registerTool(_StubTool(_spec('zulu_tool')));

      final names = _names(registry.payloadTools);
      expect(names.sublist(names.length - 3), <String>[
        'tool_call',
        'tool_describe',
        'tool_search',
      ]);
      // The bridge guarantee is positional; the rest keeps name order.
      expect(names.first, 'file_read');
      expect(names[names.length - 4], 'zulu_tool');
    });

    test('the specification projection repeats the tool projection order', () {
      final registry = _registryOf(
        _coreTools(),
        bridgesFirst: true,
      )..registerTool(_StubTool(_spec('toolkit_probe')));

      expect(
        registry.payloadSpecs.map((spec) => spec.name).toList(),
        _names(registry.payloadTools),
      );
    });

    test('a deferred connector never enters the order at all', () {
      final registry = _registryOf(_coreTools());
      final before = modelToolPayloadJson(registry.payloadTools);

      registry.registerTool(
        _StubTool(_spec('mcp__late__tool', sourceType: 'mcp_server')),
      );

      expect(modelToolPayloadJson(registry.payloadTools), before);
      expect(
        registry.deferredSpecs.map((spec) => spec.name),
        contains('mcp__late__tool'),
      );
    });

    test('the non-bridge names are sorted and the reserved names follow', () {
      final registry = _registryOf(_coreTools(), bridgesFirst: true);
      final names = _names(registry.payloadTools);
      final core = [
        for (final name in names)
          if (!ReservedToolNames.isReserved(name)) name,
      ];

      expect(core, orderedEquals(core.toList()..sort()));
      expect(names.length - core.length, ReservedToolNames.bridges.length);
    });
  });
}
