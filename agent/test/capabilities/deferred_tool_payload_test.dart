// Task 546b — the model-facing tool payload stays bounded once connectors are
// deferred, and nothing becomes unfindable.
//
// Historical G0 measurements (before Plan 252 added background schemas):
//   24 connectors  before 36 tools / 15,125 chars  ->  after 15 tools / 10,422 chars (-31%)
//   48 connectors  before 60 tools / 18,733 chars  ->  after 15 tools / 10,818 chars (-42%)
// The pre-deferral numbers are the G0 baseline: every registered tool, without
// the three bridges that did not exist then.

import 'dart:convert';
import 'dart:io';

import 'package:sanad_agent/capabilities/discovery/deferred_tool_catalog.dart';
import 'package:sanad_agent/capabilities/discovery/discovery_bridges.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/registry/toolsets.dart';
import 'package:sanad_agent/capabilities/runtime/local_runtime_catalog.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';
import 'package:test/test.dart';

import '../support/deferred_connector_fixture.dart';
import '../support/isolated_sanad_test_home.dart';

String _payloadJson(Iterable<ToolSchema> schemas) =>
    jsonEncode([for (final schema in schemas) schema.toJson()]);

// Compare deferral against the same turn with every connector exposed directly
// and no discovery bridges. Both sides include Plan 252's resolved schemas.
String _withoutDeferral(ToolsRegistry registry) => _payloadJson([
  for (final tool in registry.allTools)
    if (!ReservedToolNames.isReserved(tool.schema.name))
      _schemaFor(registry.specFor(tool)),
]);

ToolSchema _schemaFor(LocalToolSpec spec) => ToolSchema(
  name: spec.name,
  description: spec.description,
  parameters: spec.inputSchema,
);

void main() {
  useIsolatedSanadTestHome();

  late Directory root;
  late Directory workspace;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('deferred-payload');
    workspace = Directory('${root.path}/workspace')
      ..createSync(recursive: true);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  /// Builds one turn's registry for [extraSpecs] connectors on top of the
  /// representative set.
  Future<ToolsRegistry> registryFor({
    List<LocalToolSpec> extraSpecs = const [],
  }) async {
    final catalog = LocalRuntimeCatalog(
      workspaceRuntimeService: LocalWorkspaceRuntimeService(
        sanadHomePath: root.path,
        currentWorkingDirectory: workspace.path,
      ),
      mcpRuntimeManager: FixtureMcpRuntimeManager(
        specs: [...representativeConnectorSpecs(), ...extraSpecs],
      ),
      permissionManager: PermissionManager(),
    );
    final registry = ToolsRegistry();
    registry.registerTools(Toolsets.coreTools);
    registry.registerTools(
      await catalog.buildTools(
        registry: registry,
        request: AgentTurnRequest(
          sessionId: 'payload',
          message: 'payload',
          workspaceId: workspace.path,
        ),
      ),
    );
    return registry;
  }

  test('withholds the connector set and keeps it discoverable', () async {
    final registry = await registryFor();
    final before = _withoutDeferral(registry);
    final after = _payloadJson(registry.payloadSchemas);
    // ignore: avoid_print
    print(
      'payload without deferral=${before.length} chars '
      'after=${registry.payloadTools.length} tools/${after.length} chars',
    );

    expect(registry.deferredSpecs, hasLength(24));
    for (final spec in registry.deferredSpecs) {
      expect(before, contains(spec.name));
      // Absent as a schema, present in the bounded deferred listing.
      expect(after, contains(spec.name));
      expect(
        registry.payloadSpecs.map((payloadSpec) => payloadSpec.name),
        isNot(contains(spec.name)),
      );
    }

    // The cut is a real reduction, not a reshuffle.
    expect(before.length, 17479);
    expect(after.length, lessThan(before.length));
    expect(after.length, lessThan((before.length * 0.75).round()));
  });

  test('the payload is byte-identical when the same turn is rebuilt', () async {
    final first = _payloadJson((await registryFor()).payloadSchemas);
    final second = _payloadJson((await registryFor()).payloadSchemas);

    expect(first, equals(second));
  });

  test(
    'adding connectors past the listing budget cannot grow the payload',
    () async {
      final extra = [
        for (var server = 0; server < 2; server++)
          for (var index = 0; index < 12; index++)
            connectorToolSpec(
              server: 'bulk$server',
              name: 'operation_$index',
              description: 'Bulk operation $index on server $server.',
              inputSchema: const {
                'type': 'object',
                'properties': {
                  'id': {'type': 'string'},
                },
              },
            ),
      ];
      final baseline = await registryFor();
      final grown = await registryFor(extraSpecs: extra);

      expect(grown.deferredSpecs, hasLength(48));
      expect(grown.payloadTools.length, baseline.payloadTools.length);

      final baselinePayload = _payloadJson(baseline.payloadSchemas);
      final grownPayload = _payloadJson(grown.payloadSchemas);
      final before = _withoutDeferral(grown);
      // ignore: avoid_print
      print(
        'payload at 48 connectors without deferral=${before.length} chars '
        'after=${grown.payloadTools.length} tools/${grownPayload.length} chars',
      );

      expect(before.length, greaterThan(18000));
      expect(grownPayload, isNot(equals(baselinePayload)));
      // Plan 252 adds 1,766 characters of background argument and tool copy
      // to the former 11,000-character allowance outside the connector listing.
      expect(
        grownPayload.length,
        lessThan(DeferredToolCatalog.maxListingCharacters + 12766),
      );
      // Doubling the connector set costs a few hundred characters of listing, not
      // another connector's worth of schemas.
      expect(
        grownPayload.length - baselinePayload.length,
        lessThanOrEqualTo(600),
      );
      // The listing hit its documented budget instead of growing with the set.
      expect(grownPayload, contains('+8 more'));
    },
  );
}
