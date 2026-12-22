import 'dart:convert';

import 'package:sanad_agent/capabilities/discovery/deferred_tool_catalog.dart';
import 'package:sanad_agent/capabilities/discovery/discovery_bridges.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';

/// Builds the three deferred-tool discovery bridges for one turn.
///
/// The bridges are bound to the registry that holds them for that turn: the
/// search listing is projected from the registry's current deferred set, and
/// every lookup and call re-reads the current registration, so the listing
/// names what the turn withholds regardless of registration order and a tool
/// removed between turns fails closed instead of running from a stale spec.
List<BaseTool> buildToolSearchBridges({required ToolsRegistry registry}) => [
  ToolSearchTool(registry: registry),
  ToolDescribeTool(registry: registry),
  ToolCallTool(registry: registry),
];

const Map<String, dynamic> _discoverySource = {
  'type': 'builtin_local',
  'id': 'sanad-agent.discovery',
};

/// The refusal a discovery bridge reports when its own group is switched off.
///
/// The executor already rejects the bridge by name; this makes a replay or an
/// internal caller that reaches the bridge directly fail closed too, instead of
/// serving deferred tools through a group the workspace disabled.
ToolExecutionResult? _discoveryDisabled(ToolsRegistry registry) {
  if (registry.isDiscoveryEnabled) return null;
  return ToolExecutionResult.text(
    'Error: the discovery tool group is turned off for this workspace.',
    isError: true,
    errorCode: ToolResultErrorCode.permissionDenied,
  );
}

/// The bridge result for a [name] the registry does not serve this turn.
///
/// A name a tool group or connector policy switched off, or a registered
/// connector tool its runtime no longer offers, is refused with the named
/// permission denial so the model can tell a policy refusal from a mistyped or
/// vanished tool; every other unserved name stays an ordinary not-found. The
/// registry filters a blocked name out of its lookups, so this classification
/// has to happen from the stored reason before the lookup, not from the
/// lookup's absence.
ToolExecutionResult _unavailable(String name, ToolsRegistry registry) {
  final refusalReason = registry.refusalReason(name);
  if (refusalReason != null) {
    return ToolExecutionResult.text(
      'Error: $refusalReason',
      isError: true,
      errorCode: ToolResultErrorCode.permissionDenied,
    );
  }
  return ToolExecutionResult.text(
    "Error: Tool '$name' is not registered in this turn.",
    isError: true,
    errorCode: ToolResultErrorCode.notFound,
  );
}

/// Finds deferred tools by keyword.
final class ToolSearchTool extends SpecBackedTool implements DiscoveryBridge {
  ToolSearchTool({required this.registry});

  /// The per-turn registry whose deferred specs this bridge searches.
  final ToolsRegistry registry;

  @override
  String get reservedName => ReservedToolNames.search;

  @override
  LocalToolSpec get toolSpec => _buildSpec();

  LocalToolSpec _buildSpec() {
    final listing = DeferredToolCatalog(registry.deferredSpecs).listing;
    return LocalToolSpec(
      name: ReservedToolNames.search,
      displayName: 'Tool Search',
      description: listing.isEmpty
          ? _baseDescription
          : '$_baseDescription Deferred now: $listing.',
      inputSchema: const {
        'type': 'object',
        'properties': {
          'query': {
            'type': 'string',
            'minLength': 2,
            'description':
                'Keywords, or a full tool name, describing the capability you need.',
          },
          'limit': {
            'type': 'integer',
            'minimum': 1,
            'maximum': DeferredToolCatalog.maxResultCap,
            'description': 'Optional maximum number of results.',
          },
        },
        'required': ['query'],
        'additionalProperties': false,
      },
      source: _discoverySource,
      category: 'tool_discovery',
      workspaceRequired: false,
      approval: const {'mode': 'default', 'sensitive': false},
      execution: const {'target': 'local_runtime', 'timeout_ms': 15000},
      serverName: 'discovery',
    );
  }

  static const String _baseDescription =
      'Search the deferred connector and plugin tools that are not in your '
      'tool payload. Returns matching names with their owner and purpose; '
      'call tool_describe for a JSON schema and tool_call to execute one.';

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    final refused = _discoveryDisabled(registry);
    if (refused != null) return refused;
    final query = args['query']?.toString().trim() ?? '';
    if (query.isEmpty) {
      return ToolExecutionResult.text(
        'Error: query must not be empty.',
        isError: true,
        errorCode: ToolResultErrorCode.invalidInput,
      );
    }
    final rawLimit = args['limit'];
    final limit = rawLimit is int
        ? rawLimit
        : int.tryParse(rawLimit?.toString() ?? '');
    final search = DeferredToolCatalog(
      registry.deferredSpecs,
    ).search(query, limit: limit ?? DeferredToolCatalog.defaultResultCap);
    return ToolExecutionResult.text(jsonEncode(search.toJson()));
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

/// Returns the JSON schema of one tool.
final class ToolDescribeTool extends SpecBackedTool
    implements DiscoveryBridge {
  ToolDescribeTool({required this.registry});

  /// The per-turn registry this bridge describes tools from.
  final ToolsRegistry registry;

  @override
  String get reservedName => ReservedToolNames.describe;

  @override
  LocalToolSpec get toolSpec => const LocalToolSpec(
    name: ReservedToolNames.describe,
    displayName: 'Tool Describe',
    description:
        'Return the JSON schema and purpose of one tool by exact name, '
        'including a deferred tool that is not in your tool payload. Call '
        'tool_call with the returned schema-shaped arguments to execute it.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'name': {'type': 'string', 'description': 'Exact registered tool name.'},
      },
      'required': ['name'],
      'additionalProperties': false,
    },
    source: _discoverySource,
    category: 'tool_discovery',
    workspaceRequired: false,
    approval: {'mode': 'default', 'sensitive': false},
    execution: {'target': 'local_runtime', 'timeout_ms': 15000},
    serverName: 'discovery',
  );

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    final refused = _discoveryDisabled(registry);
    if (refused != null) return refused;
    final rawName = args['name'];
    if (rawName is! String || rawName.trim().isEmpty) {
      return ToolExecutionResult.text(
        'Error: name must be a non-empty tool name.',
        isError: true,
        errorCode: ToolResultErrorCode.invalidInput,
      );
    }
    final name = rawName.trim();
    final spec = registry.getSpec(name);
    if (spec == null) {
      return _unavailable(name, registry);
    }
    return ToolExecutionResult.text(
      jsonEncode(
        describeToolSpec(spec, deferred: ToolsRegistry.isDeferrableSpec(spec)),
      ),
    );
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}

/// Executes one deferred tool through the ordinary execution path.
final class ToolCallTool extends SpecBackedTool implements DeferredCallBridge {
  ToolCallTool({required this.registry});

  /// The per-turn registry that resolves the deferred target.
  final ToolsRegistry registry;

  @override
  String get reservedName => ReservedToolNames.call;

  @override
  LocalToolSpec get toolSpec => const LocalToolSpec(
    name: ReservedToolNames.call,
    displayName: 'Tool Call',
    description:
        'Execute one deferred connector or plugin tool that is not in your '
        'tool payload. Pass the exact tool name and an arguments object that '
        'matches the schema returned by tool_describe. The call passes the '
        'same permission, approval, and validation path as a direct call.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'name': {'type': 'string', 'description': 'Exact registered tool name.'},
        'arguments': {
          'type': 'object',
          'additionalProperties': true,
          'description':
              'Arguments object for the target tool, shaped by its JSON schema.',
        },
      },
      'required': ['name'],
      'additionalProperties': false,
    },
    source: _discoverySource,
    category: 'tool_discovery',
    workspaceRequired: false,
    approval: {'mode': 'default', 'sensitive': false},
    execution: {'target': 'local_runtime', 'timeout_ms': 60000},
    serverName: 'discovery',
  );

  @override
  Map<String, dynamic> routeArguments(
    String name,
    Map<String, dynamic> arguments,
  ) => {'name': name, 'arguments': arguments};

  @override
  Future<ToolExecutionResult> executeResult(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async {
    final refused = _discoveryDisabled(registry);
    if (refused != null) return refused;
    final rawName = args['name'];
    if (rawName is! String || rawName.trim().isEmpty) {
      return ToolExecutionResult.text(
        'Error: name must be a non-empty tool name.',
        isError: true,
        errorCode: ToolResultErrorCode.invalidInput,
      );
    }
    final rawArguments = args['arguments'];
    if (rawArguments != null && rawArguments is! Map) {
      return ToolExecutionResult.text(
        'Error: arguments must be a JSON object.',
        isError: true,
        errorCode: ToolResultErrorCode.invalidInput,
      );
    }
    return executeDeferred(
      rawName.trim(),
      rawArguments is Map
          ? Map<String, dynamic>.from(rawArguments)
          : const <String, dynamic>{},
      context: context,
    );
  }

  @override
  Future<ToolExecutionResult> executeDeferred(
    String name,
    Map<String, dynamic> arguments, {
    ToolContext? context,
  }) async {
    final refused = _discoveryDisabled(registry);
    if (refused != null) return refused;
    if (ReservedToolNames.isReserved(name)) {
      return ToolExecutionResult.text(
        "Error: Tool '$name' is a discovery bridge and cannot be wrapped.",
        isError: true,
        errorCode: ToolResultErrorCode.invalidInput,
      );
    }
    final spec = registry.getSpec(name);
    final target = registry.getTool(name);
    if (spec == null || target == null) {
      return _unavailable(name, registry);
    }
    if (!ToolsRegistry.isDeferrableSpec(spec)) {
      return ToolExecutionResult.text(
        "Error: Tool '$name' is always available in your tool payload; call "
        'it directly.',
        isError: true,
        errorCode: ToolResultErrorCode.invalidInput,
      );
    }
    final status = spec.availability['status']?.toString() ?? 'available';
    if (status != 'available') {
      return ToolExecutionResult.text(
        "Error: Tool '$name' is unavailable ($status).",
        isError: true,
        errorCode: ToolResultErrorCode.notFound,
      );
    }
    // The target runs exactly as a direct call runs: its own schema checks,
    // its own PermissionManager approval, and its own typed result. Nothing is
    // caught here, so a refusal or a vanished connector fails the same way it
    // does when the model calls the tool directly.
    return target.executeResult(arguments, context: context);
  }

  @override
  Future<String> execute(
    Map<String, dynamic> args, {
    ToolContext? context,
  }) async => (await executeResult(args, context: context)).displayText;
}
