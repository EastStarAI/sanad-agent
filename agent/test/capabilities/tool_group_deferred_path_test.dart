import 'dart:convert';

import 'package:sanad_agent/capabilities/discovery/discovery_bridges.dart';
import 'package:sanad_agent/capabilities/discovery/tool_search_bridges.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';
import 'package:sanad_agent/engine/runtime/tool_rejection.dart';
import 'package:test/test.dart';

/// A plugin tool that declares a category a core group owns.
///
/// Plugins are deferred by source, so this tool is both deferred and subject to
/// the `web_search` group: the one combination that proves the two rules
/// compose instead of cancelling each other out.
const LocalToolSpec _auditPluginSpec = LocalToolSpec(
  name: 'plugin_audit_page',
  displayName: 'Audit Page',
  description: 'Audit one web page for accessibility problems.',
  inputSchema: {
    'type': 'object',
    'properties': {
      'url': {'type': 'string'},
    },
    'required': ['url'],
    'additionalProperties': false,
  },
  source: {'type': 'plugin', 'id': 'page-audit'},
  category: 'web',
  workspaceRequired: false,
  approval: {'mode': 'default', 'sensitive': false},
  execution: {'target': 'local_runtime'},
);

/// A connector tool: deferred, and never classified into a core group.
const LocalToolSpec _connectorSpec = LocalToolSpec(
  name: 'mcp__github__create_issue',
  displayName: 'Create Issue',
  description: 'Create a GitHub issue with a title and body.',
  inputSchema: {
    'type': 'object',
    'properties': {
      'title': {'type': 'string'},
    },
    'required': ['title'],
    'additionalProperties': false,
  },
  source: {'type': 'mcp_server', 'id': 'github', 'original_name': 'create_issue'},
  category: 'mcp',
  workspaceRequired: false,
  approval: {'mode': 'default', 'sensitive': false},
  execution: {'target': 'local_runtime', 'timeout_ms': 60000},
  serverName: 'github',
);

class _RecordingTool extends SpecBackedTool {
  _RecordingTool(this.toolSpec);

  @override
  final LocalToolSpec toolSpec;

  int calls = 0;
  Map<String, dynamic>? lastArguments;

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    calls++;
    lastArguments = args;
    return ToolExecutionResult.text('${toolSpec.name} ran');
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

class _Fixture {
  _Fixture({
    ToolGroupPolicy policy = ToolGroupPolicy.empty,
    bool registerConnector = true,
  }) {
    startTurn(policy, registerConnector: registerConnector);
  }

  final ToolsRegistry registry = ToolsRegistry();
  final _RecordingTool plugin = _RecordingTool(_auditPluginSpec);
  final _RecordingTool connector = _RecordingTool(_connectorSpec);

  /// One turn, assembled in runtime order: the workspace policy the settings
  /// document produced, then the tools, then the bridges that read the deferred
  /// set this turn withheld.
  ///
  /// [registerConnector] is false for a fresh turn whose connector tool the
  /// catalog withheld before registration.
  void startTurn(ToolGroupPolicy policy, {bool registerConnector = true}) {
    registry.applyToolGroupPolicy(policy);
    registry.registerTool(plugin);
    if (registerConnector) registry.registerTool(connector);
    registry.registerTools(buildToolSearchBridges(registry: registry));
  }

  Future<ToolExecutionResult> search(String query) => registry
      .getTool(ReservedToolNames.search)!
      .executeResult({'query': query});

  Future<ToolExecutionResult> describe(String name) => registry
      .getTool(ReservedToolNames.describe)!
      .executeResult({'name': name});

  Future<ToolExecutionResult> call(
    String name,
    Map<String, dynamic> arguments,
  ) => registry
      .getTool(ReservedToolNames.call)!
      .executeResult({'name': name, 'arguments': arguments});

  /// The model-facing search description, which carries the deferred listing.
  String get searchDescription =>
      registry.getSpec(ReservedToolNames.search)!.description;

  Set<String> searchResultNames(String json) => {
    for (final entry in (jsonDecode(json) as Map)['results'] as List)
      (entry as Map)['name'] as String,
  };
}

void main() {
  group('deferred tool path and tool group policy compose', () {
    test('a plugin tool is deferred, not in the payload, and routable', () async {
      final fixture = _Fixture();

      expect(fixture.registry.deferredSpecs.map((spec) => spec.name), {
        _auditPluginSpec.name,
        _connectorSpec.name,
      });
      expect(
        fixture.registry.payloadSpecs.map((spec) => spec.name),
        isNot(contains(_auditPluginSpec.name)),
      );

      final resolution = fixture.registry.resolveCall(
        ToolCall(
          id: 'call-plugin',
          name: 'plugin_audit_page',
          arguments: {'url': 'https://example.test'},
        ),
      );
      expect(resolution, isNotNull);
      expect(resolution!.isRouted, isTrue);
      expect(resolution.tool.schema.name, ReservedToolNames.call);

      final result = await resolution.tool.executeResult(
        resolution.arguments,
      );
      expect(result.isError, isFalse);
      expect(fixture.plugin.calls, 1);
      expect(fixture.plugin.lastArguments, {'url': 'https://example.test'});
    });

    test(
      'a switched-off group removes a deferred tool from search, describe, '
      'call, and routing',
      () async {
        final fixture = _Fixture(
          policy: ToolGroupPolicy.empty.withGroup(
            ToolGroups.webSearch,
            enabled: false,
          ),
        );

        // The deferred set no longer contains it, and the connector is still
        // there, so this is a policy removal and not an empty catalog.
        expect(
          fixture.registry.deferredSpecs.map((spec) => spec.name),
          isNot(contains(_auditPluginSpec.name)),
        );
        expect(
          fixture.registry.deferredSpecs.map((spec) => spec.name),
          contains(_connectorSpec.name),
        );

        // Search: neither the results nor the listing the description carries.
        final search = await fixture.search('audit page');
        expect(
          fixture.searchResultNames(search.displayText),
          isNot(contains(_auditPluginSpec.name)),
        );
        expect(fixture.searchDescription, isNot(contains('plugin_audit_page')));

        // Describe: refused with the group that removed it.
        final describe = await fixture.describe(_auditPluginSpec.name);
        expect(describe.isError, isTrue);
        expect(describe.errorCode, ToolResultErrorCode.permissionDenied);
        expect(describe.displayText, contains(ToolGroups.webSearch));
        expect(describe.displayText, isNot(contains('input_schema')));

        // Call: refused the same way, and the target never ran.
        final call = await fixture.call(_auditPluginSpec.name, {
          'url': 'https://example.test',
        });
        expect(call.isError, isTrue);
        expect(call.errorCode, ToolResultErrorCode.permissionDenied);
        expect(call.displayText, contains(ToolGroups.webSearch));
        expect(fixture.plugin.calls, 0);

        // A call by the tool's own name is not wrapped for the bridge, so the
        // deferred path cannot resurrect it: the executor sees no resolution
        // and reports the same named policy denial.
        expect(
          fixture.registry.resolveCall(
            ToolCall(
              id: 'call-plugin',
              name: 'plugin_audit_page',
              arguments: {'url': 'https://example.test'},
            ),
          ),
          isNull,
        );
        final rejection = ToolRejection.forCall(
          fixture.registry,
          _auditPluginSpec.name,
        );
        expect(rejection.isError, isTrue);
        expect(rejection.errorCode, ToolResultErrorCode.permissionDenied);
        expect(rejection.displayText, contains(ToolGroups.webSearch));

        // The rest of the deferred path still works in the same turn.
        final connectorCall = await fixture.call(_connectorSpec.name, {
          'title': 'Still reachable',
        });
        expect(connectorCall.isError, isFalse);
        expect(fixture.connector.calls, 1);
        expect(
          fixture.searchResultNames((await fixture.search('issue')).displayText),
          contains(_connectorSpec.name),
        );
      },
    );

    test(
      'a narrowed connector tool leaves search, describe, call, and routing',
      () async {
        final fixture = _Fixture(
          policy: ToolGroupPolicy.empty.withConnectorTool(
            'github',
            'create_issue',
            enabled: false,
          ),
        );

        expect(
          fixture.registry.deferredSpecs.map((spec) => spec.name),
          isNot(contains(_connectorSpec.name)),
        );
        // The plugin is untouched: one connector tool is not a connector-wide
        // switch.
        expect(
          fixture.registry.deferredSpecs.map((spec) => spec.name),
          contains(_auditPluginSpec.name),
        );

        final search = await fixture.search('issue');
        expect(
          fixture.searchResultNames(search.displayText),
          isNot(contains(_connectorSpec.name)),
        );
        expect(fixture.searchDescription, isNot(contains('create_issue')));

        final describe = await fixture.describe(_connectorSpec.name);
        expect(describe.isError, isTrue);
        expect(describe.errorCode, ToolResultErrorCode.permissionDenied);
        expect(describe.displayText, contains('create_issue'));

        final call = await fixture.call(_connectorSpec.name, {
          'title': 'Never created',
        });
        expect(call.isError, isTrue);
        expect(call.errorCode, ToolResultErrorCode.permissionDenied);
        expect(fixture.connector.calls, 0);
        expect(
          fixture.registry.resolveCall(
            ToolCall(
              id: 'call-connector',
              name: _connectorSpec.name,
              arguments: {'title': 'Never created'},
            ),
          ),
          isNull,
        );

        // The next turn: the narrowing is gone and the path is restored.
        fixture.startTurn(ToolGroupPolicy.empty);
        expect(
          fixture.registry.deferredSpecs.map((spec) => spec.name),
          contains(_connectorSpec.name),
        );
        final restored = await fixture.call(_connectorSpec.name, {
          'title': 'Created',
        });
        expect(restored.isError, isFalse);
        expect(fixture.connector.calls, 1);
      },
    );

    test('switching the group back on restores the deferred path', () async {
      final fixture = _Fixture(
        policy: ToolGroupPolicy.empty.withGroup(
          ToolGroups.webSearch,
          enabled: false,
        ),
      );
      expect(fixture.registry.getTool(_auditPluginSpec.name), isNull);
      expect(fixture.searchDescription, isNot(contains('plugin_audit_page')));

      // The next turn: the workspace switched the group back on.
      fixture.startTurn(
        ToolGroupPolicy.empty.withGroup(
          ToolGroups.webSearch,
          enabled: true,
        ),
      );

      expect(
        fixture.registry.deferredSpecs.map((spec) => spec.name),
        contains(_auditPluginSpec.name),
      );
      expect(fixture.searchDescription, contains('plugin_audit_page'));
      final resolution = fixture.registry.resolveCall(
        ToolCall(
          id: 'call-plugin',
          name: 'plugin_audit_page',
          arguments: {'url': 'https://example.test'},
        ),
      );
      expect(resolution?.isRouted, isTrue);
      expect((await fixture.search('audit page')).isError, isFalse);
    });

    test(
      'a globally narrowed connector tool withheld before registration still '
      'refuses with named permission_denied',
      () async {
        final fixture = _Fixture(
          policy: ToolGroupPolicy.empty.withConnectorTool(
            'github',
            'create_issue',
            enabled: false,
          ),
          registerConnector: false,
        );

        expect(
          fixture.registry.deferredSpecs.map((spec) => spec.name),
          isNot(contains(_connectorSpec.name)),
        );
        expect(fixture.searchDescription, isNot(contains('create_issue')));
        final search = await fixture.search('issue');
        expect(
          fixture.searchResultNames(search.displayText),
          isNot(contains(_connectorSpec.name)),
        );

        for (final result in [
          await fixture.describe(_connectorSpec.name),
          await fixture.call(_connectorSpec.name, {'title': 'Never created'}),
          ToolRejection.forCall(fixture.registry, _connectorSpec.name),
        ]) {
          expect(result.isError, isTrue);
          expect(result.errorCode, ToolResultErrorCode.permissionDenied);
          expect(result.displayText, contains('create_issue'));
          expect(result.displayText, contains('github'));
          expect(result.errorCode, isNot(ToolResultErrorCode.notFound));
          expect(result.displayText, isNot(contains('is not registered')));
        }
        expect(
          fixture.registry.getSpec(_connectorSpec.name),
          isNull,
        );
        expect(
          fixture.registry.resolveExecution(_connectorSpec.name, const {}),
          isNull,
        );
        expect(fixture.connector.calls, 0);
      },
    );

    test(
      'a workspace-narrowed connector tool withheld before registration still '
      'refuses with named permission_denied',
      () async {
        final effective = ToolGroupPolicy.empty.narrowedBy(
          ToolGroupPolicy.empty.withConnectorTool(
            'github',
            'create_issue',
            enabled: false,
          ),
        );
        final fixture = _Fixture(
          policy: effective,
          registerConnector: false,
        );

        final describe = await fixture.describe(_connectorSpec.name);
        expect(describe.errorCode, ToolResultErrorCode.permissionDenied);
        expect(describe.displayText, contains('create_issue'));
        expect(describe.displayText, contains('github'));

        final call = await fixture.call(_connectorSpec.name, {
          'title': 'Never created',
        });
        expect(call.errorCode, ToolResultErrorCode.permissionDenied);
        expect(call.displayText, contains('github'));
        expect(fixture.connector.calls, 0);
      },
    );

    test(
      'a connector master switched off refuses its withheld tools with '
      'permission_denied',
      () async {
        final fixture = _Fixture(
          policy: ToolGroupPolicy.empty.withConnector('github', enabled: false),
          registerConnector: false,
        );

        expect(fixture.searchDescription, isNot(contains('create_issue')));
        final describe = await fixture.describe(_connectorSpec.name);
        expect(describe.errorCode, ToolResultErrorCode.permissionDenied);
        expect(describe.displayText, contains('github connector'));

        final call = await fixture.call(_connectorSpec.name, {
          'title': 'Never created',
        });
        expect(call.errorCode, ToolResultErrorCode.permissionDenied);
        expect(call.displayText, contains('github connector'));
        expect(
          ToolRejection.forCall(fixture.registry, _connectorSpec.name).errorCode,
          ToolResultErrorCode.permissionDenied,
        );
        expect(fixture.connector.calls, 0);
      },
    );

    test('unknown names stay not_found beside a connector narrowing', () async {
      final fixture = _Fixture(
        policy: ToolGroupPolicy.empty.withConnectorTool(
          'github',
          'create_issue',
          enabled: false,
        ),
        registerConnector: false,
      );

      for (final name in ['mcp__github__other_tool', 'totally_unknown']) {
        final describe = await fixture.describe(name);
        expect(describe.isError, isTrue);
        expect(describe.errorCode, ToolResultErrorCode.notFound);
        expect(describe.displayText, contains('is not registered in this turn'));

        final call = await fixture.call(name, const {});
        expect(call.isError, isTrue);
        expect(call.errorCode, ToolResultErrorCode.notFound);

        final rejection = ToolRejection.forCall(fixture.registry, name);
        expect(rejection.isError, isTrue);
        expect(rejection.errorCode, ToolResultErrorCode.notFound);
      }
      expect(fixture.connector.calls, 0);
    });
  });
}
