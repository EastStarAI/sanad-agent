import 'package:sanad_agent/capabilities/discovery/discovery_bridges.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/tool_call.dart';

import 'tool_groups.dart';

/// One model-emitted tool call resolved to the tool instance that runs it.
///
/// The runtime resolves every call here before execution so a deferred tool
/// name the model emitted on its own crosses the same call bridge an explicit
/// `tool_call` does.
final class ToolResolution {
  const ToolResolution({
    required this.tool,
    required this.arguments,
    this.routedName,
  });

  /// The tool that executes the call.
  final BaseTool tool;

  /// The arguments to execute [tool] with.
  final Map<String, dynamic> arguments;

  /// The deferred tool [tool] wraps, when the call was routed through the
  /// bridge; `null` for an ordinary direct call.
  final String? routedName;

  /// Whether this call was routed through the deferred call bridge.
  bool get isRouted => routedName != null;
}

class ToolsRegistry {
  /// Sources whose tools are deferrable.
  ///
  /// A connector (MCP server) and a plugin contribute tools the turn does not
  /// need up front, so they are withheld from the model-facing payload and
  /// reached through `tool_search`, `tool_describe`, and `tool_call`. Everything
  /// else is core and always present: the model must never have to search for a
  /// workspace, shell, web, image, secret, schedule, or discovery tool.
  static const Set<String> deferrableSourceTypes = {'mcp_server', 'plugin'};

  /// Whether [spec] belongs to the deferrable set.
  static bool isDeferrableSpec(LocalToolSpec spec) =>
      deferrableSourceTypes.contains(spec.source['type']?.toString() ?? '');

  final Map<String, BaseTool> _tools = {};
  final Map<String, LocalToolSpec> _specs = {};
  ToolGroupPolicy _toolGroupPolicy = ToolGroupPolicy.empty;

  /// Lookup-only aliases mapping legacy or alternative tool names to their canonical registered names.
  ///
  /// Aliases are lookup-only: they are honored by [getTool], [isRestartReplaySafe], [getSpec], and [resolveCall],
  /// but they never add a second entry to [allTools] or [allSpecs], and never appear in the model-facing catalog.
  /// This is required because [ToolExecutionCoordinator] resolves tools through [resolveCall]
  /// and persisted/replayed tool-call identity (e.g. legacy `list_scheduled_tasks`) must keep working.
  final Map<String, String> _aliases = {
    'list_scheduled_tasks': 'schedule_task',
  };

  void registerAlias(String aliasName, String targetToolName) {
    _aliases[aliasName] = targetToolName;
  }

  /// Registers [tool] under its own name.
  ///
  /// Returns false, without registering anything, when [tool] claims a reserved
  /// discovery-bridge name it does not own. A connector, plugin, or skill tool
  /// can therefore never take `tool_search`, `tool_describe`, or `tool_call`,
  /// and a bridge can only occupy the one reserved name it declares.
  bool registerTool(BaseTool tool) {
    final name = tool.schema.name;
    if (!_mayOccupy(name, tool)) return false;
    _tools[name] = tool;
    _specs[name] = _resolveSpec(tool);
    return true;
  }

  void registerTools(List<BaseTool> tools) {
    for (var tool in tools) {
      registerTool(tool);
    }
  }

  static bool _mayOccupy(String name, BaseTool tool) {
    if (!ReservedToolNames.isReserved(name)) return true;
    final candidate = tool;
    return candidate is DiscoveryBridge && candidate.reservedName == name;
  }

  /// The workspace tool-group decision this registry enforces.
  ///
  /// Applied by the catalog at the start of every turn, so a group switched off
  /// in one workspace is absent from the model-facing payload of the next turn
  /// and cannot be executed even if a name reaches the executor anyway.
  ToolGroupPolicy get toolGroupPolicy => _toolGroupPolicy;

  void applyToolGroupPolicy(ToolGroupPolicy policy) {
    if (identical(policy, _toolGroupPolicy)) return;
    _toolGroupPolicy = policy;
  }

  /// True when the registered tool [name] belongs to a group that is off.
  bool isToolBlocked(String name) => blockedReason(name) != null;

  /// Why [name] may not run, or `null` when it may.
  ///
  /// This is the executor's fail-closed gate: a tool the registry no longer
  /// offers is rejected by name with the group that removed it, instead of
  /// running because its handler was still reachable.
  String? blockedReason(String name) {
    final canonicalName = _aliases[name] ?? name;
    final spec = _specs[canonicalName];
    if (spec == null) return null;
    if (_toolGroupPolicy.allows(spec)) return null;
    final group =
        ToolGroups.coreGroupForCategory(spec.category) ?? 'unknown';
    return 'Tool $canonicalName belongs to the $group tool group, which is '
        'turned off for this workspace.';
  }

  BaseTool? getTool(String name) {
    final canonicalName = _aliases[name] ?? name;
    if (isToolBlocked(canonicalName)) return null;
    return _tools[canonicalName];
  }

  bool isRestartReplaySafe(String name) {
    final canonicalName = _aliases[name] ?? name;
    return _tools[canonicalName]?.restartReplaySafe == true;
  }

  List<BaseTool> get allTools => _tools.entries
      .where((entry) => !isToolBlocked(entry.key))
      .map((entry) => entry.value)
      .toList();

  List<LocalToolSpec> get allSpecs => _specs.entries
      .where((entry) => !isToolBlocked(entry.key))
      .map((entry) => entry.value)
      .toList(growable: false);

  /// The tools this turn transmits to the model.
  ///
  /// This is the only model-facing tool payload. A deferrable connector or
  /// plugin tool stays out of it and is reachable through the discovery
  /// bridges, which is what keeps the per-turn payload bounded as connectors
  /// are added; a tool whose group is switched off is absent from it whether it
  /// is deferred or not, so the two rules compose instead of cancelling.
  List<BaseTool> get payloadTools => _tools.entries
      .where((entry) => _isPayloadEntry(entry.key))
      .map((entry) => entry.value)
      .toList(growable: false);

  /// The model-facing specifications, one per [payloadTools] entry.
  List<LocalToolSpec> get payloadSpecs => _specs.entries
      .where((entry) => _isPayloadEntry(entry.key))
      .map((entry) => entry.value)
      .toList(growable: false);

  /// The specifications withheld from the payload and served by the bridges.
  ///
  /// A tool a switched-off group removed is not in this set: the deferred path
  /// searches what the workspace may run, so `tool_search` can never offer, and
  /// `tool_call` can never reach, a tool group policy already refused.
  List<LocalToolSpec> get deferredSpecs => _specs.entries
      .where(
        (entry) =>
            !isToolBlocked(entry.key) && isDeferrableSpec(entry.value),
      )
      .map((entry) => entry.value)
      .toList(growable: false);

  /// Whether the registered entry [name] belongs in the payload: present in the
  /// workspace's enabled set and not deferred to the discovery bridges.
  bool _isPayloadEntry(String name) {
    if (isToolBlocked(name)) return false;
    final spec = _specs[name];
    return spec != null && !isDeferrableSpec(spec);
  }

  LocalToolSpec? getSpec(String name) {
    final canonicalName = _aliases[name] ?? name;
    if (isToolBlocked(canonicalName)) return null;
    return _specs[canonicalName];
  }

  /// The spec a registered [tool] carries, resolved the same way registration
  /// resolves it, so a caller can classify a tool before it is registered.
  LocalToolSpec specFor(BaseTool tool) => _resolveSpec(tool);

  List<Map<String, dynamic>> toRegisterAllToolsPayload() {
    return allSpecs
        .map((tool) => tool.toRegisterPayload())
        .toList(growable: false);
  }

  /// Resolves one model-emitted tool call to the tool that executes it.
  ///
  /// The runtime resolves every call through this projection of
  /// [resolveExecution], so a deferred tool name the model emitted on its own
  /// crosses the call bridge instead of failing lookup.
  ToolResolution? resolveCall(ToolCall toolCall) =>
      resolveExecution(toolCall.name, toolCall.arguments);

  /// Resolves one model-emitted call to the tool that executes it.
  ///
  /// A deferrable name is routed through the call bridge with the target
  /// rewritten into the bridge arguments. Returns `null` when nothing is
  /// registered under [name], and also when the tool's group is switched off:
  /// a blocked name is refused by policy at the executor and is not wrapped for
  /// the bridge, so the deferred path cannot resurrect a tool the group removed.
  ToolResolution? resolveExecution(
    String name,
    Map<String, dynamic> arguments,
  ) {
    final canonicalName = _aliases[name] ?? name;
    if (isToolBlocked(canonicalName)) return null;
    final tool = _tools[canonicalName];
    if (tool == null) return null;
    final spec = _specs[canonicalName];
    if (spec != null && isDeferrableSpec(spec)) {
      final candidate = _tools[ReservedToolNames.call];
      if (candidate is DeferredCallBridge) {
        return ToolResolution(
          tool: candidate,
          arguments: candidate.routeArguments(canonicalName, arguments),
          routedName: canonicalName,
        );
      }
    }
    return ToolResolution(tool: tool, arguments: arguments);
  }

  ToolsRegistry copy() {
    final clone = ToolsRegistry();
    clone.registerTools(allTools);
    for (final entry in _aliases.entries) {
      clone.registerAlias(entry.key, entry.value);
    }
    clone.applyToolGroupPolicy(_toolGroupPolicy);
    return clone;
  }

  LocalToolSpec _resolveSpec(BaseTool tool) {
    if (tool is ToolSpecProvider) {
      return (tool as ToolSpecProvider).toolSpec;
    }

    return LocalToolSpec(
      name: tool.schema.name,
      displayName: tool.schema.name,
      description: tool.schema.description,
      inputSchema: tool.schema.parameters,
      source: const {'type': 'builtin_local', 'id': 'sanad-agent'},
      category: 'core',
      workspaceRequired: false,
      approval: const {'mode': 'default', 'sensitive': false},
      execution: const {'target': 'local_runtime'},
    );
  }
}
