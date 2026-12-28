import 'package:sanad_agent/capabilities/discovery/discovery_bridges.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/models/tool_schema.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_agent/capabilities/tools/background_call_arguments.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/runtime/spec_backed_tool.dart';
import 'package:sanad_agent/core/models/tool_call.dart';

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
  /// The source type of an MCP connector.
  ///
  /// It is the only deferrable source a runtime manager owns, so it is the only
  /// one whose tools a turn can withdraw: see [applyConnectorOffering].
  static const String connectorSourceType = 'mcp_server';

  /// Sources whose tools are deferrable.
  ///
  /// A connector (MCP server) and a plugin contribute tools the turn does not
  /// need up front, so they are withheld from the model-facing payload and
  /// reached through `tool_search`, `tool_describe`, and `tool_call`. Everything
  /// else is core and always present: the model must never have to search for a
  /// workspace, shell, web, image, secret, schedule, or discovery tool.
  static const Set<String> deferrableSourceTypes = {
    connectorSourceType,
    'plugin',
  };

  /// Whether [spec] belongs to the deferrable set.
  static bool isDeferrableSpec(LocalToolSpec spec) =>
      deferrableSourceTypes.contains(spec.source['type']?.toString() ?? '');

  final Map<String, BaseTool> _tools = {};
  final Map<String, LocalToolSpec> _specs = {};
  ToolGroupPolicy _toolGroupPolicy = ToolGroupPolicy.empty;
  bool _backgroundToolsAllowed = true;

  /// The connector tool names the runtime manager offered this turn, or `null`
  /// when no turn has recorded an offering.
  ///
  /// A connector tool is registered once and stays registered: the registry has
  /// no removal path for a live tool. A connector the user removed, disabled,
  /// or deselected therefore cannot take its registrations back, but it does
  /// stop contributing on the next turn. Recording that per-turn answer here —
  /// the runtime manager owns it, this registry only mirrors it — lets every
  /// projection and lookup stop serving a tool whose connector is no longer
  /// behind it, without unregistering anything and without a second catalog.
  Set<String>? _offeredConnectorTools;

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

  /// Whether this turn may move background-capable tool calls to the background.
  bool get backgroundToolsAllowed => _backgroundToolsAllowed;

  /// Records whether this turn may move calls to the background or offer
  /// background controls and the companion tool.
  void applyBackgroundToolsAllowed(bool allowed) {
    _backgroundToolsAllowed = allowed;
  }

  /// Records, for this turn, the connector tools the runtime manager offers.
  ///
  /// Applied by the catalog at the start of every turn from the same answer it
  /// registers connector tools from, so what the bridges name and what they can
  /// execute are the same set by construction. Nothing is unregistered: a
  /// withdrawn tool keeps its registration and its handler, and only stops
  /// being projected and resolved, exactly as a group-blocked tool does.
  void applyConnectorOffering(Set<String> connectorToolNames) {
    _offeredConnectorTools = Set.unmodifiable(connectorToolNames);
  }

  /// The connector tools the runtime manager offered in the last applied turn,
  /// or `null` when no offering was applied.
  Set<String>? get connectorOffering => _offeredConnectorTools;

  /// Whether the runtime source of [name] still offers it this turn.
  ///
  /// True when no offering has been applied, and true for a deferrable source
  /// no runtime manager owns — a plugin. Only a connector has a per-turn
  /// authority that can withdraw it, so only a connector can be stale.
  bool _isOfferedThisTurn(String name) {
    final offered = _offeredConnectorTools;
    if (offered == null) return true;
    final spec = _specs[name];
    if (spec == null) return true;
    if (spec.source['type']?.toString() != connectorSourceType) return true;
    return offered.contains(name);
  }

  /// True when the registered tool [name] belongs to a group that is off.
  bool isToolBlocked(String name) => blockedReason(name) != null;

  /// Why [name] may not run, or `null` when it may.
  ///
  /// This is the executor's fail-closed gate: a tool the registry no longer
  /// offers is rejected by name with the group that removed it, instead of
  /// running because its handler was still reachable.
  String? blockedReason(String name) {
    if (!_backgroundToolsAllowed &&
        name == BackgroundCallArguments.companionToolName) {
      return 'Tool $name is not available in this turn.';
    }
    final spec = _specs[name];
    if (spec == null) return null;
    if (_toolGroupPolicy.allowsSpec(spec)) return null;
    final connector = ToolGroups.connectorName(spec);
    if (connector != null) {
      if (!_toolGroupPolicy.isConnectorEnabled(connector)) {
        return 'Tool $name belongs to the $connector connector, which is '
            'turned off for this workspace.';
      }
      return 'Tool ${ToolGroups.connectorToolName(spec) ?? name} of the '
          '$connector connector is turned off for this workspace.';
    }
    final group =
        ToolGroups.groupForSpec(spec)?.id ?? ToolGroups.other;
    return 'Tool $name belongs to the $group tool group, which is turned off '
        'for this workspace.';
  }

  /// Why [name] is refused in this turn, or `null` when it is an unknown name.
  ///
  /// [blockedReason] answers for a registered tool. This owner also classifies
  /// two connector-tool exclusions the deferred path must report as a named
  /// policy refusal rather than an ordinary miss: a connector tool the
  /// tool-control document narrowed off, classified from its namespaced name
  /// before the turn ever registered it; and a registered connector tool the
  /// turn's connector offering no longer includes. Ordinary unknown names still
  /// answer `null`, which the caller reports as not-found.
  String? refusalReason(String name) {
    final canonicalName = _aliases[name] ?? name;
    final blocked = blockedReason(canonicalName);
    if (blocked != null) return blocked;
    final spec = _specs[canonicalName];
    if (spec == null) return _connectorPolicyRefusal(canonicalName);
    if (_isOfferedThisTurn(canonicalName)) return null;
    if (spec.source['type']?.toString() != connectorSourceType) return null;
    final connector = ToolGroups.connectorName(spec) ?? 'connector';
    return 'Tool ${ToolGroups.connectorToolName(spec) ?? canonicalName} of the '
        '$connector connector is no longer offered in this turn.';
  }

  String? _connectorPolicyRefusal(String name) {
    final ref = ToolGroups.parseConnectorToolName(name);
    if (ref == null) return null;
    final connector = ref.connector;
    final tool = ref.tool;
    if (!_toolGroupPolicy.isConnectorEnabled(connector)) {
      return 'Tool $name belongs to the $connector connector, which is '
          'turned off for this workspace.';
    }
    if (!_toolGroupPolicy.isConnectorToolKeyEnabled(connector, tool)) {
      return 'Tool $tool of the $connector connector is turned off for this '
          'workspace.';
    }
    return null;
  }

  /// Whether the deferred-tool discovery bridges are enabled.
  ///
  /// The bridges are ordinary members of the discovery group, so switching it
  /// off withholds them from the payload and blocks deferred execution.
  bool get isDiscoveryEnabled =>
      _toolGroupPolicy.isGroupEnabled(ToolGroups.discovery);

  BaseTool? getTool(String name) {
    final canonicalName = _aliases[name] ?? name;
    if (isToolBlocked(canonicalName)) return null;
    if (!_isOfferedThisTurn(canonicalName)) return null;
    return _tools[canonicalName];
  }

  bool isRestartReplaySafe(
    String name, [
    Map<String, dynamic> arguments = const {},
  ]) {
    final canonicalName = _aliases[name] ?? name;
    return _tools[canonicalName]?.restartReplaySafeFor(arguments) == true;
  }

  List<BaseTool> get allTools => _tools.entries
      .where((entry) => !isToolBlocked(entry.key))
      .map((entry) => entry.value)
      .toList();

  List<LocalToolSpec> get allSpecs => _specs.entries
      .where((entry) => !isToolBlocked(entry.key))
      .map((entry) => entry.value)
      .toList(growable: false);

  /// The tools this turn transmits to the model, in the payload's own order.
  ///
  /// This is the only model-facing tool payload: deferrable connector and
  /// plugin tools stay out of it and are reachable through the discovery
  /// bridges, which is what keeps the per-turn payload bounded as connectors
  /// are added; a tool whose group is switched off is absent from it whether it
  /// is deferred or not, so the two rules compose instead of cancelling.
  ///
  /// **Order is a contract of this projection, not of registration.** A
  /// provider caches the request prefix, so the same turn must transmit the
  /// same bytes: an array built from map insertion order is stable only while
  /// registration order happens to be, and a restart or a connector added after
  /// the session began is enough to move it. Every payload projection therefore
  /// returns one total order — name ascending, with the discovery bridges
  /// closing the array — computed here, at the single point the model-facing
  /// array comes from. No caller sorts, and no caller can depend on
  /// registration timing.
  List<BaseTool> get payloadTools {
    final entries = _payloadEntries(_tools)
      ..sort((left, right) => _comparePayloadOrder(left.key, right.key));
    return List<BaseTool>.unmodifiable([
      for (final entry in entries) entry.value,
    ]);
  }

  /// The model-facing specifications, one per [payloadTools] entry, in the same
  /// order [payloadTools] returns.
  ///
  /// Each spec is resolved from its tool at projection time rather than read
  /// from a registration snapshot, so a tool whose spec derives from registry
  /// state — the deferred listing in `tool_search` — stays byte-consistent with
  /// the tool projection no matter when its bridges registered.
  List<LocalToolSpec> get payloadSpecs {
    final entries = _payloadEntries(_tools)
      ..sort((left, right) => _comparePayloadOrder(left.key, right.key));
    return List<LocalToolSpec>.unmodifiable([
      for (final entry in entries) _resolveSpec(entry.value),
    ]);
  }

  /// The model-facing schemas, one per [payloadSpecs] entry, in the same order
  /// [payloadTools] returns.
  List<ToolSchema> get payloadSchemas => List<ToolSchema>.unmodifiable([
    for (final spec in payloadSpecs)
      ToolSchema(
        name: spec.name,
        description: spec.description,
        parameters: spec.inputSchema,
      ),
  ]);

  /// The registered entries [source] contributes to the payload.
  List<MapEntry<String, V>> _payloadEntries<V>(Map<String, V> source) => [
    for (final entry in source.entries)
      if (_isPayloadEntry(entry.key)) entry,
  ];

  /// The payload order: every non-bridge name first, then the bridge names.
  ///
  /// The names are the registry's own keys, so no two payload entries can tie
  /// and the comparison is a function of the tool set alone. Bridges keep their
  /// place at the end because callers rely on the three bridge names closing
  /// the array, and that guarantee lives here instead of depending on the
  /// catalog registering them last.
  int _comparePayloadOrder(String left, String right) {
    final leftIsBridge = _tools[left] is DiscoveryBridge;
    final rightIsBridge = _tools[right] is DiscoveryBridge;
    if (leftIsBridge != rightIsBridge) return leftIsBridge ? 1 : -1;
    return left.compareTo(right);
  }

  /// The specifications withheld from the payload and served by the bridges.
  ///
  /// Two gates narrow this set, and it is the only place the bridges read it:
  /// a tool a switched-off group removed is not in it, so `tool_search` can
  /// never offer, and `tool_call` can never reach, a tool group policy already
  /// refused; and a connector tool this turn's runtime manager no longer offers
  /// is not in it either, so a connector that was removed or disabled stops
  /// being named on the next turn even though its registration remains.
  List<LocalToolSpec> get deferredSpecs => _specs.entries
      .where(
        (entry) =>
            !isToolBlocked(entry.key) &&
            _isOfferedThisTurn(entry.key) &&
            isDeferrableSpec(entry.value),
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

  /// The spec of [name], or `null` when the registry does not serve it.
  ///
  /// A group-blocked name and a connector tool its runtime no longer offers
  /// are both absent, so `tool_describe`, `tool_call`, and every other reader
  /// answer from one truth instead of from raw registration. The spec is
  /// resolved from the current tool so a state-derived spec (the `tool_search`
  /// deferred listing) always names the set the registry currently withholds.
  LocalToolSpec? getSpec(String name) {
    final canonicalName = _aliases[name] ?? name;
    if (isToolBlocked(canonicalName)) return null;
    if (!_isOfferedThisTurn(canonicalName)) return null;
    final tool = _tools[canonicalName];
    if (tool == null) return null;
    return _resolveSpec(tool);
  }

  /// Resolves one model-emitted tool call to the tool that executes it.
  ///
  /// The runtime resolves every call through this projection of
  /// [resolveExecution], so a deferred tool name the model emitted on its own
  /// crosses the call bridge instead of failing lookup.
  ToolResolution? resolveCall(ToolCall toolCall) =>
      toolCall.argumentParseError != null
      ? null
      : resolveExecution(toolCall.name, toolCall.arguments);

  /// The spec a registered [tool] carries, resolved the same way registration
  /// resolves it, so a caller can classify a tool before it is registered.
  LocalToolSpec specFor(BaseTool tool) => _resolveSpec(tool);

  List<Map<String, dynamic>> toRegisterAllToolsPayload() {
    return allSpecs
        .map((tool) => tool.toRegisterPayload())
        .toList(growable: false);
  }

  /// Resolves one model-emitted call to the tool that executes it.
  ///
  /// A deferrable name is routed through the call bridge with the target
  /// rewritten into the bridge arguments. Returns `null` when nothing is
  /// registered under [name], when the tool's group is switched off, and when
  /// the connector behind it no longer offers it this turn: a name the registry
  /// does not serve is not wrapped for the bridge either, so the deferred path
  /// cannot resurrect a tool the workspace disabled or a connector withdrew.
  ToolResolution? resolveExecution(
    String name,
    Map<String, dynamic> arguments,
  ) {
    final canonicalName = _aliases[name] ?? name;
    if (isToolBlocked(canonicalName)) return null;
    if (!_isOfferedThisTurn(canonicalName)) return null;
    final tool = _tools[canonicalName];
    if (tool == null) return null;
    final spec = _specs[canonicalName];
    if (spec != null && isDeferrableSpec(spec)) {
      // A deferred name is only routable while the discovery group that owns
      // the call bridge is on. Otherwise the bridge itself is blocked and the
      // name must fail closed like any other switched-off tool.
      if (isToolBlocked(ReservedToolNames.call)) return null;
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
    clone.applyBackgroundToolsAllowed(_backgroundToolsAllowed);
    final offered = _offeredConnectorTools;
    if (offered != null) clone.applyConnectorOffering(offered);
    return clone;
  }

  LocalToolSpec _resolveSpec(BaseTool tool) {
    final spec = _baseSpec(tool);
    // One shared wrapper advertises the reserved background arguments, so a
    // capable tool declares only its own parameters and supplies its wording
    // for the same three keys the model sees on every one of them.
    return tool.backgroundCapable
        ? BackgroundCallArguments.advertised(
            spec,
            backgroundAllowed: _backgroundToolsAllowed,
            wording: tool.backgroundWording,
          )
        : spec;
  }

  static LocalToolSpec _baseSpec(BaseTool tool) {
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
